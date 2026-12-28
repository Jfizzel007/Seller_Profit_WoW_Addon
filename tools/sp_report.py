"""SellerProfit-Auswertung: rechnet aus der Datenbank den Haendler-Gewinn jedes Rezepts, fuer den letzten
Scan und im Vergleich ueber alle Scans.

Aufruf aus dem Projektordner SellerProfit:
    python tools\\sp_report.py

Die Rechnung entspricht Calc.lua im Addon: Erloes = Mindestausbeute x Haendlerpreis; Kosten einmal mit
gekauften Zutaten, einmal ueber den guenstigsten Weg (kaufen oder selbst herstellen, nur ganze Herstellungen).
Fehlt ein Preis, gibt es kein Ergebnis - es wird nichts geschaetzt.
"""
import argparse
import os
import sqlite3
import sys
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sp_import import open_db  # noqa: E402

PROJECT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DB = os.path.join(PROJECT_DIR, "data", "sellerprofit.db")
MAX_DEPTH = 6


def money(copper):
    if copper is None:
        return "?"
    neg, copper = copper < 0, abs(int(round(copper)))
    g, s, c = copper // 10000, copper % 10000 // 100, copper % 100
    text = f"{g}g {s}s {c}c" if g else (f"{s}s {c}c" if s else f"{c}c")
    return "-" + text if neg else text


class Model:
    """Rezepte und Stammdaten aus der Datenbank."""

    def __init__(self, con):
        self.names, self.sell = {}, {}
        for item, name, sell in con.execute("SELECT item_id, name, vendor_sell FROM item"):
            self.names[item] = name
            self.sell[item] = sell
        self.vendor_buy = dict(con.execute("SELECT item_id, unit_price FROM vendor_buy"))
        self.recipes = {}
        for rid, name, prof, prof_id, out, ymin, odd, source in con.execute(
                "SELECT recipe_id, name, profession, profession_id, output_item_id, yield_min, odd, source "
                "FROM recipe"):
            self.recipes[rid] = {"id": rid, "name": name, "prof": prof, "prof_id": prof_id, "out": out,
                                 "yield": ymin or 1, "odd": bool(odd), "reagents": [], "crafters": [],
                                 "learners": [], "source": source}
        slots = {}
        for rid, slot, item, qty in con.execute(
                "SELECT recipe_id, slot, item_id, quantity FROM recipe_reagent ORDER BY recipe_id, slot, alt"):
            slots.setdefault((rid, slot), {"ids": [], "qty": qty})["ids"].append(item)
        for (rid, _slot), rg in sorted(slots.items()):
            if rid in self.recipes:
                self.recipes[rid]["reagents"].append(rg)
        # crafters: wer das Rezept gelernt hat; learners: wer den Beruf hat, es aber noch nicht kann
        for rid, name, learned in con.execute(
                "SELECT recipe_id, name, learned FROM character_recipe JOIN character USING (char_guid) "
                "ORDER BY name"):
            if rid in self.recipes:
                self.recipes[rid]["crafters" if learned else "learners"].append(name or "?")
        # herstellen laesst sich nur, was jemand gelernt hat: nur diese Rezepte zaehlen fuer Zwischenprodukte
        self.makers = {}
        for r in self.recipes.values():
            r["unlearned"] = not r["crafters"]
            if r["out"] and not r["unlearned"]:
                self.makers.setdefault(r["out"], []).append(r)

    def name(self, item):
        return self.names.get(item) or f"Gegenstand {item}"


BATCH_CAP = 2000
BATCH_PATIENCE = 5
STOCK_CAP = 500   # so viele Herstellungen aus dem Bestand werden höchstens durchgerechnet
AH_CUT = 0.95     # was nach der Auktionshaus-Gebühr von 5 % bleibt
COOKING = 185     # Berufs-ID der Kochkunst
CHEF_MAX = 5      # höchster Rang des Vermächtnis-Bonus "Meisterkoch"


def revenue(unit, yield_, pct=0):
    """Erloes einer Herstellung: unit Kupfer je Stueck, yield_ sichere Stueck, dazu mit pct Prozent Chance ein
    weiteres Stueck (Vermaechtnis-Bonus "Meisterkoch"). Mit Bonus ein Durchschnittswert, kein sicherer Erloes.
    Annahme (vorsichtige Lesart): der Bonus bringt EIN Stueck mehr, auch wenn das Rezept mehrere herstellt.
    Entspricht Calc.Revenue im Addon."""
    return unit * yield_ + unit * pct // 100


def chef_bonus(rank):
    """-> Funktion Rezept -> Chance in Prozent auf ein zusaetzliches Stueck (nur Kochrezepte)"""
    rank = max(0, min(CHEF_MAX, int(rank)))
    return lambda recipe: rank * 10 if recipe.get("prof_id") == COOKING else 0


def tier_cost(tiers, qty):
    """Kosten fuer qty Stueck ueber die Preisstufen, guenstigste zuerst. -> (Kosten, reicht)

    Reicht die gelistete Menge nicht, zaehlt der Rest zum teuersten bekannten Preis (Untergrenze)."""
    left, cost, last = qty, 0, None
    for price, amount in tiers:
        if left <= 0:
            break
        take = min(left, amount)
        cost += take * price
        left -= take
        last = price
    if last is None:
        return None, False
    if left > 0:
        return cost + left * last, False
    return cost, True


def tier_top(tiers, qty):
    """Der Preis der teuersten Stufe, die man fuer qty Stueck noch kaufen muss ("kaufen bis")."""
    left, last = qty, None
    for price, amount in tiers:
        if left <= 0:
            break
        left -= min(left, amount)
        last = price
    return last


class Pricing:
    """Einkaufspreise eines Scans: prices = { itemID: (Mindestpreis, Menge) },
    tiers = { itemID: [(Preis, Menge), ...] } (nur fuer abgefragte Materialien)
    bonus = Funktion Rezept -> Chance in Prozent auf ein zusaetzliches Stueck (siehe chef_bonus) oder None"""

    def __init__(self, model, prices, tiers=None, owned=None, bonus=None):
        self.m, self.prices, self.tiers = model, prices, tiers or {}
        self.owned = owned or {}  # { itemID: Stueck im Besitz (alle Charaktere dieses Markts) }
        self.bonus = bonus

    def _take(self, item, qty, used, visiting, depth):
        """qty Stueck aus dem Bestand decken: erst direkt, den Rest durch Herstellen aus Bestand.

        used = { itemID: verbraucht } wird fortgeschrieben (negativ: Ueberschuss einer Herstellung).
        Bei False ist used unbrauchbar - der Aufrufer arbeitet deshalb immer auf einer Kopie."""
        have = self.owned.get(item, 0) - used.get(item, 0)
        direct = min(have, qty) if have > 0 else 0
        if direct:
            used[item] = used.get(item, 0) + direct
        rest = qty - direct
        if rest == 0:
            return True
        if item not in self.m.makers or depth >= MAX_DEPTH or item in visiting:
            return False
        visiting.add(item)
        try:
            for rec in self.m.makers[item]:
                if rec["odd"] or not rec["reagents"]:
                    continue
                crafts = (rest + rec["yield"] - 1) // rec["yield"]
                trial = dict(used)
                for rg in rec["reagents"]:
                    trial = self._take_any(rg["ids"], rg["qty"] * crafts, trial, visiting, depth + 1)
                    if trial is None:
                        break
                if trial is not None:
                    surplus = crafts * rec["yield"] - rest
                    if surplus:
                        trial[item] = trial.get(item, 0) - surplus
                    used.clear()
                    used.update(trial)
                    return True
            return False
        finally:
            visiting.discard(item)

    def _take_any(self, ids, qty, used, visiting, depth):
        """Die erste Alternative, die sich aus dem Bestand decken laesst. -> neues used oder None"""
        for item in ids:
            trial = dict(used)
            if self._take(item, qty, trial, visiting, depth):
                return trial
        return None

    def from_stock(self, recipe, cap=STOCK_CAP):
        """Wie oft laesst sich das Rezept ganz ohne Zukauf herstellen, und was wird dabei verbraucht?

        -> dict(crafts, used = { itemID: Stueck }, ah_value, unpriced) oder None.
        ah_value: was das verbrauchte Material zum niedrigsten AH-Preis wert waere (vor Gebuehr);
        unpriced: verbrauchte Materialien ohne AH-Preis (dann ist ah_value nur eine Untergrenze).
        Jedes Rezept wird fuer sich gerechnet."""
        if not self.owned or recipe["odd"] or not recipe["reagents"]:
            return None
        best = None
        for n in range(1, cap + 1):
            used = {}
            for rg in recipe["reagents"]:
                visiting = {recipe["out"]} if recipe["out"] else set()
                used = self._take_any(rg["ids"], rg["qty"] * n, used, visiting, 1)
                if used is None:
                    break
            if used is None:
                break
            best = (n, used)
        if best is None:
            return None
        crafts, used = best
        consumed = {item: q for item, q in used.items() if q > 0}
        value, unpriced = 0, []
        for item, q in sorted(consumed.items()):
            p = self.prices.get(item)
            if p and p[0] > 0:
                value += p[0] * q
            else:
                unpriced.append(item)
        return {"crafts": crafts, "used": consumed, "ah_value": value, "unpriced": unpriced}

    def buy(self, item):
        """-> (Stueckpreis, gelistete Menge, Quelle, Preisstufen oder None)"""
        offer = None
        p = self.prices.get(item)
        if p and p[0] > 0:
            steps = self.tiers.get(item)
            offer = (steps[0][0] if steps else p[0], p[1], "ah", steps or None)
        v = self.m.vendor_buy.get(item)
        if v and (offer is None or v <= offer[0]):
            offer = (v, None, "vendor", None)
        return offer

    def buy_cost(self, offer, qty):
        """-> (Kosten, zu wenig gelistet, genau)"""
        if offer[3]:
            cost, enough = tier_cost(offer[3], qty)
            return cost, not enough, True
        return offer[0] * qty, offer[1] is not None and offer[1] < qty, offer[2] == "vendor"

    def acquire(self, item, qty, allow_craft, visiting, depth):
        offer = self.buy(item)
        buy_cost = short = exact = None
        if offer:
            buy_cost, short, exact = self.buy_cost(offer, qty)
        craft = None
        if allow_craft and item in self.m.makers and depth < MAX_DEPTH and item not in visiting:
            visiting.add(item)
            for rec in self.m.makers[item]:
                if rec["odd"] or not rec["reagents"]:
                    continue
                crafts = (qty + rec["yield"] - 1) // rec["yield"]
                total, parts = 0, []
                for rg in rec["reagents"]:
                    part = self.best_alt(rg["ids"], rg["qty"] * crafts, True, visiting, depth + 1)
                    if part is None or part["cost"] is None:
                        total = None
                        break
                    total += part["cost"]
                    parts.append(part)
                if total is not None and (craft is None or total < craft["cost"]):
                    craft = {"item": item, "qty": qty, "how": "craft", "cost": total, "recipe": rec,
                             "crafts": crafts, "parts": parts}
            visiting.discard(item)
        if craft and (buy_cost is None or craft["cost"] < buy_cost):
            craft["buy_cost"] = buy_cost
            return craft
        if buy_cost is not None:
            return {"item": item, "qty": qty, "how": "buy", "cost": buy_cost, "unit": offer[0], "src": offer[2],
                    "avail": offer[1], "short": short, "exact": exact}
        return {"item": item, "qty": qty, "cost": None}

    def best_alt(self, ids, qty, allow_craft, visiting, depth):
        best = None
        for item in ids:
            node = self.acquire(item, qty, allow_craft, visiting, depth)
            if best is None or (node["cost"] is not None and (best["cost"] is None or node["cost"] < best["cost"])):
                best = node
        return best

    def plan(self, recipe, allow_craft, times=1):
        cost, parts, missing = 0, [], []
        for rg in recipe["reagents"]:
            visiting = {recipe["out"]} if recipe["out"] else set()
            part = self.best_alt(rg["ids"], rg["qty"] * times, allow_craft, visiting, 1)
            parts.append(part)
            if part is None or part["cost"] is None:
                cost = None
                missing.append(rg["ids"][0])
            elif cost is not None:
                cost += part["cost"]
        if recipe["odd"]:
            cost = None
        return {"cost": cost, "parts": parts, "missing": missing}

    def shopping(self, recipe, crafts, revenue_each=None):
        """Einkaufszettel fuer `crafts` Herstellungen ueber den guenstigsten Weg. -> dict oder None.

        items: je zu kaufendem Material qty, cost, up_to (bis zu diesem Stueckpreis kaufen), short, exact, src und
               limit (hoechster Durchschnittspreis, bei dem die ganze Menge noch keinen Verlust bringt);
        steps: was dafuer herzustellen ist, Zwischenprodukte zuerst;
        cost, revenue, profit fuer die ganze Menge.
        Dasselbe Material aus mehreren Zweigen wird zusammengezaehlt und als eine Menge ueber die Preisstufen
        gerechnet - die Kosten koennen deshalb etwas ueber der Summe der Einzelrechnungen liegen."""
        plan = self.plan(recipe, True, crafts)
        if plan["cost"] is None:
            return None
        buys, steps = {}, {}

        def walk(parts):
            for p in parts:
                if p["how"] == "buy":
                    b = buys.setdefault(p["item"], {"item": p["item"], "qty": 0})
                    b["qty"] += p["qty"]
                else:
                    walk(p["parts"])  # erst die Zutaten, dann der Schritt selbst
                    s = steps.setdefault(p["recipe"]["id"], {"recipe": p["recipe"], "crafts": 0})
                    s["crafts"] += p["crafts"]

        walk(plan["parts"])
        total = 0
        for b in buys.values():
            offer = self.buy(b["item"])
            b["cost"], b["short"], b["exact"] = self.buy_cost(offer, b["qty"])
            b["src"] = offer[2]
            b["up_to"] = tier_top(offer[3], b["qty"]) if offer[3] else offer[0]
            total += b["cost"]
        revenue = revenue_each * crafts if revenue_each is not None else None
        for b in buys.values():
            b["limit"] = (revenue - (total - b["cost"])) // b["qty"] if revenue is not None else None
        steps[recipe["id"]] = {"recipe": recipe, "crafts": crafts}
        return {"crafts": crafts, "cost": total, "revenue": revenue,
                "profit": revenue - total if revenue is not None else None,
                "items": sorted(buys.values(), key=lambda b: (-b["cost"], b["item"])),
                "steps": list(steps.values())}

    def batch(self, recipe, revenue, cap=BATCH_CAP):
        """Fuer wie viele Herstellungen lohnt es sich? -> dict(crafts, profit, cost, limit) oder None.

        Gesucht ist die Anzahl mit dem hoechsten Gesamtgewinn; jede weitere Herstellung muss teurere
        Preisstufen kaufen. None, wenn es keinen Gewinn gibt oder ein Preis nicht aus Preisstufen stammt."""
        best, misses, limit = None, 0, "cap"
        for n in range(1, cap + 1):
            plan = self.plan(recipe, True, n)
            if plan["cost"] is None or any_inexact(plan["parts"]):
                return None
            if any_short(plan["parts"]):
                limit = "stock"
                break
            profit = revenue * n - plan["cost"]
            if best is None or profit > best["profit"]:
                best, misses = {"crafts": n, "profit": profit, "cost": plan["cost"]}, 0
            else:
                misses += 1
                if misses >= BATCH_PATIENCE:
                    limit = "price"
                    break
        if best is None or best["profit"] <= 0:
            return None
        if limit == "cap" and best["crafts"] < cap:
            limit = "price"
        best["limit"] = limit
        return best

    def evaluate(self, recipe):
        # pct > 0: revenue und ah_revenue sind Durchschnittswerte (siehe revenue). Als Zwischenprodukt zaehlt
        # weiter nur die sichere Ausbeute.
        pct = self.bonus(recipe) if self.bonus else 0
        res = {"recipe": recipe, "state": None, "revenue": None, "profit_buy": None, "profit_best": None,
               "batch": None, "ah_unit": None, "ah_listed": None, "ah_revenue": None, "ah_profit_best": None,
               "bonus_pct": pct,
               # (ein Rezept, das noch niemand gelernt hat, laesst sich auch aus dem Bestand nicht herstellen)
               "stock": None if recipe.get("unlearned") else self.from_stock(recipe)}
        sell = self.m.sell.get(recipe["out"]) if recipe["out"] else None
        if not recipe["out"]:
            res["state"] = "kein Gegenstand"
        elif sell is None:
            res["state"] = "Händlerpreis unbekannt"
        elif sell <= 0:
            res["state"] = "nicht verkaufbar"
        else:
            res["revenue"] = revenue(sell, recipe["yield"], pct)
        res["buy"], res["best"] = self.plan(recipe, False), self.plan(recipe, True)
        if res["revenue"] is not None:
            if res["buy"]["cost"] is not None:
                res["profit_buy"] = res["revenue"] - res["buy"]["cost"]
            if res["best"]["cost"] is not None:
                res["profit_best"] = res["revenue"] - res["best"]["cost"]
                parts = res["best"]["parts"]
                if res["profit_best"] > 0 and not any_inexact(parts) and not any_short(parts):
                    res["batch"] = self.batch(recipe, res["revenue"])
            else:
                res["state"] = "Preis fehlt"
        # zweiter Verkaufsweg: das Produkt im AH verkaufen (niedrigster gelisteter Preis nach Gebuehr)
        listed = self.prices.get(recipe["out"]) if recipe["out"] else None
        if listed and listed[0] > 0:
            res["ah_unit"], res["ah_listed"] = listed
            res["ah_revenue"] = revenue(int(listed[0] * AH_CUT), recipe["yield"], pct)
            if res["best"]["cost"] is not None:
                res["ah_profit_best"] = res["ah_revenue"] - res["best"]["cost"]
        return res


def crafted_items(parts, out=None):
    out = [] if out is None else out
    for p in parts or []:
        if p and p.get("how") == "craft":
            out.append(p["item"])
            crafted_items(p["parts"], out)
    return out


def any_short(parts):
    for p in parts or []:
        if p and (p.get("short") or any_short(p.get("parts"))):
            return True
    return False


def any_inexact(parts):
    """True, wenn ein gekauftes Material nur mit dem niedrigsten Preis gerechnet ist (keine Preisstufen)."""
    for p in parts or []:
        if not p:
            continue
        if p.get("how") == "buy" and not p.get("exact"):
            return True
        if any_inexact(p.get("parts")):
            return True
    return False


def describe(model, parts, indent="      "):
    lines = []
    for p in parts:
        if p is None or p["cost"] is None:
            lines.append(f"{indent}{p['qty'] if p else '?'} x {model.name(p['item']) if p else '?'}: kein Preis")
        elif p["how"] == "buy":
            where = "Händler" if p["src"] == "vendor" else f"AH, {p['avail']} gelistet"
            if not p.get("exact"):
                where += ", ohne Preisstufen"
            each = f"je {money(p['unit'])}"
            if p["cost"] != p["unit"] * p["qty"]:
                each = f"im Schnitt {money(p['cost'] / p['qty'])}"
            lines.append(f"{indent}{p['qty']} x {model.name(p['item'])} kaufen {each} "
                         f"= {money(p['cost'])} ({where})")
        else:
            alt = f", statt kaufen für {money(p['buy_cost'])}" if p.get("buy_cost") is not None else ""
            lines.append(f"{indent}{p['qty']} x {model.name(p['item'])} herstellen "
                         f"({p['crafts']} x {p['recipe']['name']}) = {money(p['cost'])}{alt}")
            lines += describe(model, p["parts"], indent + "   ")
    return lines


def load_scans(con):
    return con.execute(
        "SELECT scan_id, scanned_at, realm, faction FROM scan JOIN market USING (market_id) "
        "WHERE complete = 1 ORDER BY scanned_at").fetchall()


def load_prices(con, scan_id):
    return {item: (price, qty) for item, price, qty in
            con.execute("SELECT item_id, min_price, quantity FROM scan_price WHERE scan_id = ?", (scan_id,))}


def load_tiers(con, scan_id):
    tiers = {}
    for item, price, qty in con.execute(
            "SELECT item_id, unit_price, quantity FROM scan_tier WHERE scan_id = ? ORDER BY item_id, unit_price",
            (scan_id,)):
        tiers.setdefault(item, []).append((price, qty))
    return tiers


def load_owned(con, realm, faction):
    """Bestand aller Charaktere dieses Markts: { itemID: Stueck } (Taschen und Bank zusammen)"""
    try:
        rows = con.execute(
            "SELECT item_id, SUM(quantity) FROM inventory JOIN character USING (char_guid) "
            "WHERE realm = ? AND faction = ? GROUP BY item_id", (realm, faction)).fetchall()
    except sqlite3.OperationalError:  # Datenbank ohne Bestandstabelle
        return {}
    return {item: qty for item, qty in rows if qty and qty > 0}


def stock_advantage(res):
    """Was bringt Herstellen aus dem Bestand mehr (oder weniger), als das Material im AH zu verkaufen?

    -> (Haendlererloes, Materialwert nach Gebuehr, Unterschied) oder None ohne Haendlerpreis"""
    stock = res.get("stock")
    if not stock or res["revenue"] is None:
        return None
    revenue = res["revenue"] * stock["crafts"]
    material = int(stock["ah_value"] * AH_CUT)
    return revenue, material, revenue - material


LIMIT_TEXT = {
    "price": "danach ist das günstige Material aufgekauft",
    "stock": "für mehr ist nicht genug gelistet",
    "cap": "mindestens - weiter wurde nicht gerechnet",
}


def trade_totals(con, since=None):
    """Summen der eigenen, vom Spiel bestaetigten Kaeufe und Verkaeufe (seit `since`, sonst alle).

    -> dict(entries, bought, sold_ah (nach Gebuehr), fees, sold_vendor, net)"""
    where, args = "evidence = 'confirmed'", []
    if since is not None:
        where += " AND happened_at >= ?"
        args.append(since)
    out = {"entries": 0, "bought": 0, "sold_ah": 0, "fees": 0, "sold_vendor": 0}
    for kind, total, fee, n in con.execute(
            f"SELECT kind, COALESCE(SUM(total), 0), COALESCE(SUM(fee), 0), COUNT(*) FROM trade WHERE {where} "
            "GROUP BY kind", args):
        out["entries"] += n
        if kind == "buy":
            out["bought"] += total
        elif kind == "sale":
            out["sold_ah"] += total - fee
            out["fees"] += fee
        elif kind == "vendor_sale":
            out["sold_vendor"] += total
    out["net"] = out["sold_ah"] + out["sold_vendor"] - out["bought"]
    return out


def trade_items(con, model, limit=12):
    """Je Gegenstand: gekaufte und verkaufte Menge mit Betrag, groesster Umsatz zuerst."""
    rows = con.execute(
        "SELECT item_id, COALESCE(item_name, ''), "
        "SUM(CASE WHEN kind = 'buy' THEN quantity ELSE 0 END), SUM(CASE WHEN kind = 'buy' THEN total ELSE 0 END), "
        "SUM(CASE WHEN kind <> 'buy' THEN quantity ELSE 0 END), "
        "SUM(CASE WHEN kind <> 'buy' THEN total - COALESCE(fee, 0) ELSE 0 END) "
        "FROM trade WHERE evidence = 'confirmed' GROUP BY item_id, CASE WHEN item_id = 0 THEN item_name END "
        "ORDER BY SUM(total) DESC LIMIT ?", (limit,)).fetchall()
    out = []
    for item, name, bq, bt, sq, st in rows:
        out.append({"name": model.name(item) if item else (name or "?"), "bought_qty": bq, "bought": bt,
                    "sold_qty": sq, "sold": st})
    return out


THIN_MARKET = 20  # weniger gelistete Stueck des Produkts: der AH-Preis haengt an wenigen Angeboten


def report(con, out=print, near=8, stock_rows=15, ah_rows=12, chef=0):
    """chef: Rang des Vermaechtnis-Bonus "Meisterkoch" (0 = nicht eingerechnet)"""
    model = Model(con)
    scans = load_scans(con)
    if not scans:
        out("Die Datenbank enthält noch keine Scans.")
        return
    bonus = chef_bonus(chef) if chef else None
    per_scan = []
    for index, (scan_id, when, realm, faction) in enumerate(scans):
        # der Bestand ist nur der von heute: er zählt nur beim letzten Scan
        owned = load_owned(con, realm, faction) if index == len(scans) - 1 else None
        pricing = Pricing(model, load_prices(con, scan_id), load_tiers(con, scan_id), owned, bonus)
        per_scan.append((when, {r["id"]: pricing.evaluate(r) for r in model.recipes.values()}))
    when, latest = per_scan[-1]
    tier_items = con.execute("SELECT COUNT(DISTINCT item_id) FROM scan_tier WHERE scan_id = ?",
                             (scans[-1][0],)).fetchone()[0]

    rows = [res for res in latest.values() if not res["recipe"]["unlearned"]]
    not_learned = [res for res in latest.values() if res["recipe"]["unlearned"]]
    states = {}
    for res in rows:
        key = res["state"] or ("Gewinn" if res["profit_best"] > 0 else "kein Gewinn")
        states[key] = states.get(key, 0) + 1
    out(f"Letzter Scan: {datetime.fromtimestamp(when):%d.%m.%Y %H:%M}  ({scans[-1][2]} / {scans[-1][3]}), "
        f"{len(scans)} Scans insgesamt")
    out(f"{len(rows)} gelernte Rezepte: "
        + ", ".join(f"{n} {k}" for k, n in sorted(states.items(), key=lambda kv: -kv[1]))
        + (f"   |   {len(not_learned)} noch nicht gelernt" if not_learned else ""))
    if bonus:
        out(f"Meisterkoch Rang {max(0, min(CHEF_MAX, int(chef)))} ist eingerechnet: Erlös und Gewinn der "
            "Kochrezepte sind Durchschnittswerte über viele Herstellungen.")
    if tier_items:
        out(f"Preisstufen für {tier_items} Materialien: Kosten und Stückzahlen sind über die Stufen gerechnet.")
    else:
        out("Ohne Preisstufen: gerechnet ist mit dem niedrigsten Preis; für wie viele Herstellungen das reicht, "
            "ist nicht bekannt.")

    def line(res):
        r = res["recipe"]
        path = crafted_items(res["best"]["parts"])
        how = "herstellen: " + ", ".join(model.name(i) for i in dict.fromkeys(path)) if path else "kaufen"
        flag = "  ! zu wenig gelistet" if any_short(res["best"]["parts"]) else ""
        title = (f"{r['yield']} x " if r["yield"] > 1 else "") + model.name(r["out"])
        who = ", ".join(r["crafters"]) or ("nicht gelernt" if r.get("unlearned") else "?")
        return (f"  {title} ({r['prof']}, {who}): Händler {money(res['revenue'])}, "
                f"Zutaten kaufen {money(res['buy']['cost'])}, günstigster Weg {money(res['best']['cost'])} "
                f"-> Gewinn {money(res['profit_best'])}  [{how}]{flag}")

    scored = sorted((r for r in rows if r["profit_best"] is not None), key=lambda r: -r["profit_best"])
    winners = [r for r in scored if r["profit_best"] > 0]
    out("")
    out(f"Mit Gewinn im letzten Scan ({len(winners)}):")
    for res in winners:
        out(line(res))
        for text in describe(model, res["best"]["parts"]):
            out(text)
        b = res["batch"]
        if b:
            out(f"      Lohnt sich für {b['crafts']} Herstellungen: Gesamtgewinn {money(b['profit'])}, "
                f"Einsatz {money(b['cost'])} ({LIMIT_TEXT[b['limit']]})")
        elif any_inexact(res["best"]["parts"]):
            out("      Stückzahl unbekannt (ein Material ohne Preisstufen)")
    if not winners:
        out("  keine")
    out("")
    out(f"Knapp ohne Gewinn (die {near} kleinsten Verluste):")
    for res in [r for r in scored if r["profit_best"] <= 0][:near]:
        out(line(res))

    def ah_line(res):
        r = res["recipe"]
        thin = " - wenige Angebote, Preis unsicher" if res["ah_listed"] < THIN_MARKET else ""
        who = ", ".join(r["crafters"]) if r["crafters"] else "nicht gelernt"
        title = (f"{r['yield']} x " if r["yield"] > 1 else "") + model.name(r["out"])
        return (f"  {title} ({r['prof']}, {who}): Kosten {money(res['best']['cost'])}, "
                f"AH ab {money(res['ah_unit'])} je Stück, nach Gebühr {money(res['ah_revenue'])} "
                f"-> rechnerisch {money(res['ah_profit_best'])}  ({res['ah_listed']} gelistet{thin})")

    via_ah = sorted((r for r in rows if r["ah_profit_best"] is not None and r["ah_profit_best"] > 0),
                    key=lambda r: -r["ah_profit_best"])
    out("")
    out(f"Herstellen und im AH verkaufen ({len(via_ah)} gelernte Rezepte rechnerisch im Plus):")
    out("  Gerechnet mit dem niedrigsten gelisteten Preis nach 5 % Gebühr. Ein Gewinn entsteht nur, wenn es sich "
        "zu diesem Preis verkauft.")
    for res in via_ah[:ah_rows]:
        out(ah_line(res))
    if len(via_ah) > ah_rows:
        out(f"  ... und {len(via_ah) - ah_rows} weitere")

    if not_learned:
        vendor_new = sorted((r for r in not_learned if r["profit_best"] is not None and r["profit_best"] > 0),
                            key=lambda r: -r["profit_best"])
        ah_new = sorted((r for r in not_learned if r["ah_profit_best"] is not None and r["ah_profit_best"] > 0),
                        key=lambda r: -r["ah_profit_best"])
        out("")
        out(f"Noch nicht gelernt ({len(not_learned)} Rezepte): {len(vendor_new)} brächten beim Händler Gewinn, "
            f"{len(ah_new)} rechnerisch im AH.")

        def learn_note(r):
            parts = []
            if r["learners"]:
                parts.append("Beruf hat: " + ", ".join(r["learners"]))
            if r.get("source"):
                parts.append("woher: " + r["source"])
            return f"      {'; '.join(parts)}" if parts else None

        for res in vendor_new[:ah_rows]:
            out(line(res))
            if learn_note(res["recipe"]):
                out(learn_note(res["recipe"]))
        if ah_new:
            out("  Im AH (wenn es sich verkauft):")
            for res in ah_new[:ah_rows]:
                out("  " + ah_line(res))
                if learn_note(res["recipe"]):
                    out("  " + learn_note(res["recipe"]))

    # Aus dem Bestand: drei Möglichkeiten für das verbrauchte Material - roh im AH verkaufen, herstellen und
    # beim Händler verkaufen, herstellen und im AH verkaufen
    from_stock = []
    for res in rows:
        stock = res.get("stock")
        if not stock:
            continue
        material = int(stock["ah_value"] * AH_CUT)
        options = [("das Material roh im AH verkaufen", material)]
        if res["revenue"] is not None:
            options.append(("herstellen und beim Händler verkaufen", res["revenue"] * stock["crafts"]))
        if res["ah_revenue"] is not None:
            options.append(("herstellen und im AH verkaufen", res["ah_revenue"] * stock["crafts"]))
        if len(options) > 1:
            best = max(options, key=lambda o: o[1])
            from_stock.append((best[1] - material, res, options, best))
    from_stock.sort(key=lambda entry: -entry[0])
    if from_stock:
        out("")
        out(f"Aus dem Bestand herstellbar, ohne Zukauf ({len(from_stock)} Rezepte, jedes für sich gerechnet; "
            "AH-Werte nach 5 % Gebühr):")
        for _gain, res, options, best in from_stock[:stock_rows]:
            r, stock = res["recipe"], res["stock"]
            used = ", ".join(f"{q} x {model.name(i)}" for i, q in sorted(stock["used"].items()))
            values = {name: value for name, value in options}
            parts = [f"roh im AH {money(values['das Material roh im AH verkaufen'])}"]
            if "herstellen und beim Händler verkaufen" in values:
                parts.append(f"Händler {money(values['herstellen und beim Händler verkaufen'])}")
            if "herstellen und im AH verkaufen" in values:
                parts.append(f"hergestellt im AH {money(values['herstellen und im AH verkaufen'])}")
            note = " (für einen Teil des Materials gibt es keinen AH-Preis)" if stock["unpriced"] else ""
            out(f"  {stock['crafts']} x {model.name(r['out'])} ({r['prof']}): {', '.join(parts)} "
                f"-> am meisten: {best[0]}{note}")
            out(f"      verbraucht: {used}")
        if len(from_stock) > stock_rows:
            out(f"  ... und {len(from_stock) - stock_rows} weitere")

    if len(per_scan) > 1:
        out("")
        out(f"Über alle {len(per_scan)} Scans (Gewinn über den günstigsten Weg):")
        stats = []
        for rid, r in model.recipes.items():
            if r["unlearned"]:
                continue
            profits = [results[rid]["profit_best"] for _w, results in per_scan]
            known = [p for p in profits if p is not None]
            if known and max(known) > 0:
                stats.append((sum(1 for p in known if p > 0), max(known), r, profits))
        stats.sort(key=lambda s: (-s[0], -s[1]))
        for wins, _best, r, profits in stats:
            series = "  ".join(money(p) if p is not None else "fehlt" for p in profits)
            out(f"  {model.name(r['out'])}: in {wins} von {len(per_scan)} Scans mit Gewinn   [{series}]")
        if not stats:
            out("  In keinem Scan brachte ein Rezept Gewinn.")

    totals = trade_totals(con)
    if totals["entries"]:
        out("")
        out(f"Eigene Käufe und Verkäufe ({totals['entries']} Einträge, vom Spiel bestätigt):")
        for label, t in (("letzte 7 Tage", trade_totals(con, when - 7 * 86400)), ("gesamt", totals)):
            out(f"  {label}: gekauft {money(t['bought'])}, im AH verkauft {money(t['sold_ah'])} "
                f"(nach {money(t['fees'])} Gebühr), beim Händler verkauft {money(t['sold_vendor'])} "
                f"-> Ergebnis {money(t['net'])}")
        for it in trade_items(con, model):
            parts = []
            if it["bought_qty"]:
                parts.append(f"gekauft {it['bought_qty']} für {money(it['bought'])} "
                             f"(im Schnitt {money(it['bought'] / it['bought_qty'])})")
            if it["sold_qty"]:
                parts.append(f"verkauft {it['sold_qty']} für {money(it['sold'])} "
                             f"(im Schnitt {money(it['sold'] / it['sold_qty'])})")
            out(f"    {it['name']}: {', '.join(parts)}")

    missing = {}
    for res in rows:
        if res["state"] == "Preis fehlt":
            for item in set(res["best"]["missing"]):
                missing[item] = missing.get(item, 0) + 1
    if missing:
        out("")
        out("Fehlende Preise im letzten Scan:")
        for item, n in sorted(missing.items(), key=lambda kv: -kv[1]):
            out(f"  {model.name(item)} (ID {item}): {n} Rezepte")


def main(argv=None):
    ap = argparse.ArgumentParser(description="Händler-Gewinn je Rezept aus der SellerProfit-Datenbank.")
    ap.add_argument("--db", default=DEFAULT_DB)
    ap.add_argument("--meisterkoch", type=int, default=0, choices=range(0, CHEF_MAX + 1), metavar="RANG",
                    help="Rang des Vermächtnis-Bonus Meisterkoch (0-5) in die Kochrezepte einrechnen")
    args = ap.parse_args(argv)
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    if not os.path.exists(args.db):
        print(f"Datenbank nicht gefunden: {args.db}")
        return 1
    con = open_db(args.db)  # bringt eine ältere Datenbank dabei auf den aktuellen Stand
    try:
        report(con, chef=args.meisterkoch)
    finally:
        con.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
