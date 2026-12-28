"""SellerProfit-Farmauswertung: was ist ein gesammelter Rohstoff wert - roh verkauft oder verarbeitet?

Aufruf aus dem Projektordner SellerProfit:
    python tools\\sp_farm.py            Rohstoffe der Bergbau- und Kochrezepte (Erz, Fisch, Fleisch)
    python tools\\sp_farm.py --alle     Rohstoffe der Rezepte aller Berufe
    python tools\\sp_farm.py --angeln   gezaehlte Angelfaenge je Gebiet
    python tools\\sp_farm.py --kochen   Kochrezepte mit Hauptzutat, Preisen, Gewinn und Fundort der Zutat

Ein Rohstoff ist hier die Hauptzutat eines Rezepts (die wertvollste Zutat), die keiner deiner Charaktere
selbst herstellen kann. Verglichen wird je Stueck Rohstoff im letzten Scan:
    roh im Auktionshaus  -  verarbeitet im Auktionshaus  -  verarbeitet beim Haendler
AH-Werte sind der niedrigste gelistete Preis abzueglich 5 % Gebuehr; uebrige Zutaten (Gewuerze ...) werden
zum niedrigsten Preis abgezogen. Der niedrigste Preis ist der, den man unterbieten muesste - ob und wie
schnell sich etwas verkauft, zeigen die Daten (noch) nicht.
"""
import argparse
import os
import sqlite3
import sys
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sp_import import open_db  # noqa: E402
from sp_report import (AH_CUT, CHEF_MAX, COOKING, DEFAULT_DB, Model, Pricing, chef_bonus, load_prices,  # noqa: E402
                       load_scans, load_tiers, money, revenue)

GATHER_PROFESSIONS = (185, 186)  # Kochkunst, Bergbau (Verhuettung)
THIN_MARKET = 100                # weniger gelistete Stueck: der Preis haengt an wenigen Angeboten


def after_cut(price):
    return int(price * AH_CUT)


def tier_drop(prev, cur, prev_complete=True, cur_complete=True):
    """Abgang zwischen zwei Scans: wie viele Stueck sind aus den Preisstufen des frueheren Scans verschwunden?

    prev, cur = [(Preis, Menge), ...] guenstigste zuerst. Gezaehlt wird je Preis der Rueckgang der Menge, und
    nur bis zu dem Preis, den beide Listen abdecken (eine unvollstaendige Liste endet bei ihrer letzten Stufe).
    Das ist eine Schaetzung: verschwundene Stuecke koennen verkauft, abgelaufen oder zurueckgezogen sein, und
    was zwischen den Scans eingestellt und gleich gekauft wurde, ist unsichtbar. None ohne Vergleichsdaten."""
    if not prev or not cur:
        return None
    limit = min(float("inf") if prev_complete else prev[-1][0], float("inf") if cur_complete else cur[-1][0])
    now = dict(cur)
    return sum(max(0, qty - now.get(price, 0)) for price, qty in prev if price <= limit)


def unit_cost(model, prices, ids):
    """Guenstigster Stueckpreis einer Zutat (AH oder Haendler); None, wenn unbekannt"""
    costs = [prices[i][0] for i in ids if i in prices]
    costs += [model.vendor_buy[i] for i in ids if i in model.vendor_buy]
    return min(costs) if costs else None


def main_input(model, prices, recipe):
    """Die wertvollste Zutat eines Rezepts: (itemID, Menge, Kosten der uebrigen Zutaten) oder None.

    None auch, wenn der Preis einer uebrigen Zutat fehlt - dann laesst sich der Wert nicht zuordnen."""
    best, total = None, 0
    for rg in recipe["reagents"]:
        cost = unit_cost(model, prices, rg["ids"])
        if cost is None:
            # eine Zutat ohne Preis kann nur dann die Hauptzutat sein, wenn sie die einzige ist
            if len(recipe["reagents"]) > 1:
                return None
            cost = 0
        value = cost * rg["qty"]
        total += value
        if best is None or value > best[2]:
            best = (rg["ids"][0], rg["qty"], value)
    if best is None:
        return None
    return best[0], best[1], total - best[2]


def analyse(model, prices, recipes, bonus=None, preview=None):
    """-> { itemID: { 'raw': Wert roh im AH oder None, 'listed': Menge, 'vendor': Haendlerwert oder None,
                      'routes': [ { value, base, chef, where ('ah' | 'vendor'), recipe, other, listed,
                                    unlearned } ] bester zuerst } }

    bonus(recipe) -> Chance in Prozent auf ein zusaetzliches Stueck mit dem eingestellten Rang (Meisterkoch);
    preview(recipe) -> dieselbe Chance fuer die Angabe "mit Meisterkoch" oder None, wenn der Bonus fuer das
    Rezept nicht gilt. Je Verwertung: base = ohne Bonus, value = mit bonus, chef = mit preview (oder None).
    Auch noch nicht gelernte Rezepte zaehlen mit (unlearned = True); siehe summarise. Entspricht Calc.Farm."""
    out = {}
    for r in recipes:
        if r["odd"] or not r["out"]:
            continue
        found = main_input(model, prices, r)
        if not found:
            continue
        item, qty, other = found
        if item in model.makers:
            continue  # ein Zwischenprodukt, kein Rohstoff
        entry = out.get(item)
        if entry is None:
            p = prices.get(item)
            entry = out[item] = {"raw": after_cut(p[0]) if p else None, "listed": p[1] if p else 0,
                                 "vendor": model.sell.get(item) or None, "routes": []}
        out_price, out_sell = prices.get(r["out"]), model.sell.get(r["out"])
        pct = bonus(r) if bonus else 0
        pre = preview(r) if preview else None

        def add(unit, where, listed):
            # unit: was ein Stueck des Produkts auf diesem Verkaufsweg einbringt
            entry["routes"].append({
                "value": (revenue(unit, r["yield"], pct) - other) / qty,
                "base": (unit * r["yield"] - other) / qty,
                "chef": (revenue(unit, r["yield"], pre) - other) / qty if pre else None,
                "where": where, "recipe": r, "other": other, "listed": listed,
                "unlearned": bool(r.get("unlearned"))})

        if out_price:
            add(after_cut(out_price[0]), "ah", out_price[1])
        if out_sell:
            add(out_sell, "vendor", None)
    for entry in out.values():
        entry["routes"].sort(key=lambda f: -f["value"])
    return out


def summarise(entry):
    """Was aus den Verwertungen eines Rohstoffs folgt (entspricht dem zweiten Teil von Calc.Farm):

    best / how ('raw' | 'vendor' | 'craft') / top: der hoechste Wert, der sich heute erzielen laesst - roh, oder
        ueber ein GELERNTES Rezept mit dem eingestellten Bonus (top = diese Verwertung oder None);
    plain / chef: der hoechste Wert ohne Bonus bzw. "mit Meisterkoch" ueber die gelernten Rezepte; gibt es
        keines, ueber die noch nicht gelernten (dann locked = True);
    wish: die beste Verwertung ueber ein noch nicht gelerntes Rezept, wenn sie mehr braechte als best."""
    best, how = entry["raw"], "raw" if entry["raw"] is not None else None
    if entry["vendor"] is not None and (best is None or entry["vendor"] > best):
        best, how = entry["vendor"], "vendor"
    top = next((f for f in entry["routes"] if not f.get("unlearned")), None)
    if top and (best is None or top["value"] > best):
        best, how = top["value"], "craft"
    shown = [f for f in entry["routes"] if bool(f.get("unlearned")) == (top is None)]
    plain = max((f["base"] for f in shown), default=None)
    chef = max((f["chef"] for f in shown if f.get("chef") is not None), default=None)
    wish = None
    if best is not None:
        wish = next((f for f in entry["routes"] if f.get("unlearned") and f["value"] > best), None)
    return {"best": best, "how": how, "top": top, "plain": plain, "chef": chef,
            "locked": top is None and plain is not None, "wish": wish}


# ---------------------------------------------------------------------------
# Angeln: was ist ein Fang in einem Gebiet im Schnitt wert? (entspricht Calc.Fishing im Addon)
# ---------------------------------------------------------------------------
FISH_MIN_SECS = 300    # erst ab so viel gemessener Angelzeit gibt es eine Angabe "Faenge je Stunde"
FISH_MIN_TIMED = 5     # ... und ab so vielen Faengen in dieser Zeit


def merge_catches(records):
    """Mehrere Gebiete zu einem zusammenzaehlen. -> rec wie in fishing()"""
    out = {"n": 0, "q": 0, "lure": 0, "secs": 0, "nt": 0, "items": {}}
    for rec in records:
        for key in ("n", "q", "lure", "secs", "nt"):
            out[key] += rec.get(key) or 0
        for item, count in (rec.get("items") or {}).items():
            out["items"][item] = out["items"].get(item, 0) + count
    return out


def fishing(rec, worth):
    """Auswertung der gezaehlten Faenge eines Gebiets.

    rec = { n: gezaehlte Faenge, q: Summe der Koedermeister-Raenge ueber die Faenge, bei denen der Bonus galt,
            items: { itemID: Stueck }, secs: gemessene Angelzeit in Sekunden, nt: Faenge in dieser Zeit }
    worth(itemID) -> bester Wert eines Stuecks in Kupfer oder None (unbekannt)

    Koedermeister (Vermaechtnis-Bonus): mit aktivem Koeder je Rang 25 % Chance auf einen zusaetzlichen Fisch.
    Faenge, bei denen der Bonus galt, enthalten im Schnitt (1 + Rang/4)-mal so viele Stueck; um den Wert ohne
    Bonus zu schaetzen, wird deshalb durch n + q/4 statt durch n geteilt.
    Annahme: der Bonus vervielfacht alles am Haken, nicht nur Fische.

    -> { catches, pieces, rows: [ { item, count, share, value (je Stueck oder None), sum } ] (groesster
         Wertbeitrag zuerst), value (Wert aller gezaehlten Stuecke), unpriced (Stueck ohne Wert),
         per_catch (Wert je Fang, wie gezaehlt), base (Wert je Fang ohne Koedermeister),
         per_hour (Faenge je Stunde oder None) }"""
    n, q = rec.get("n") or 0, rec.get("q") or 0
    rows, value, pieces, unpriced = [], 0, 0, 0
    for item, count in (rec.get("items") or {}).items():
        if count <= 0:
            continue
        each = worth(item)
        pieces += count
        if each is None:
            unpriced += count
        else:
            value += each * count
        rows.append({"item": item, "count": count, "value": each, "sum": each * count if each is not None else None})
    for row in rows:
        row["share"] = row["count"] / pieces
    rows.sort(key=lambda r: (-(r["sum"] or 0), -r["count"], r["item"]))
    secs, timed = rec.get("secs") or 0, rec.get("nt") or 0
    return {"catches": n, "pieces": pieces, "rows": rows, "value": value, "unpriced": unpriced,
            "per_catch": value / n if n > 0 else None,
            "base": value / (n + q / 4) if n > 0 else None,
            "per_hour": timed * 3600 / secs if secs >= FISH_MIN_SECS and timed >= FISH_MIN_TIMED else None}


def with_luremaster(result, rank):
    """Wert je Fang mit Koedermeister Rang `rank` und aktivem Koeder (None ohne Faenge)"""
    return result["base"] * (1 + rank / 4) if result["base"] is not None else None


def load_tier_scans(con):
    """Die Scans mit Preisstufen, aeltester zuerst: [(scan_id, Zeitpunkt)]"""
    return con.execute(
        "SELECT scan_id, scanned_at FROM scan WHERE complete = 1 AND tier_items > 0 ORDER BY scanned_at").fetchall()


def load_item_tiers(con, scan_id):
    """-> { itemID: ([(Preis, Menge), ...], vollstaendig) }"""
    tiers = {}
    for item, price, qty in con.execute(
            "SELECT item_id, unit_price, quantity FROM scan_tier WHERE scan_id = ? ORDER BY item_id, unit_price",
            (scan_id,)):
        tiers.setdefault(item, []).append((price, qty))
    state = dict(con.execute(
        "SELECT item_id, tier_state FROM scan_price WHERE scan_id = ? AND tier_state IS NOT NULL", (scan_id,)))
    return {item: (steps, state.get(item) == 1) for item, steps in tiers.items()}


def drops_since_last(con):
    """Abgang je Gegenstand zwischen den beiden letzten Scans mit Preisstufen.

    -> ({ itemID: Stueck }, Sekunden zwischen den Scans) oder ({}, None)"""
    scans = load_tier_scans(con)
    if len(scans) < 2:
        return {}, None
    (prev_id, prev_t), (cur_id, cur_t) = scans[-2], scans[-1]
    prev, cur = load_item_tiers(con, prev_id), load_item_tiers(con, cur_id)
    out = {}
    for item, (steps, complete) in prev.items():
        if item in cur:
            d = tier_drop(steps, cur[item][0], complete, cur[item][1])
            if d is not None:
                out[item] = d
    return out, cur_t - prev_t


def best_value(entry):
    """Der hoechste Wert je Stueck, der sich heute erzielen laesst (nur gelernte Rezepte); None ohne Wert"""
    return summarise(entry)["best"]


def report(con, all_professions=False, out=print, chef=0):
    """chef: Rang des Vermaechtnis-Bonus "Meisterkoch" (0 = nicht eingerechnet; dann steht bei Kochrezepten
    als Vorschau dabei, was der hoechste Rang braechte)"""
    chef = max(0, min(CHEF_MAX, int(chef)))
    bonus = chef_bonus(chef)
    preview_bonus = chef_bonus(chef or CHEF_MAX)

    def preview(r):
        return preview_bonus(r) or None

    model = Model(con)
    scans = load_scans(con)
    if not scans:
        out("Die Datenbank enthält noch keine Scans.")
        return
    history = [load_prices(con, scan_id) for scan_id, _w, _r, _f in scans]
    prices = history[-1]
    prof_ids = dict(con.execute("SELECT recipe_id, profession_id FROM recipe"))
    recipes = [r for r in model.recipes.values() if all_professions or prof_ids.get(r["id"]) in GATHER_PROFESSIONS]
    result = analyse(model, prices, recipes, bonus, preview)
    rows = sorted(((best_value(e), item, e) for item, e in result.items() if best_value(e) is not None),
                  key=lambda row: (-row[0], row[1]))

    drops, span = drops_since_last(con)
    out(f"Letzter Scan: {datetime.fromtimestamp(scans[-1][1]):%d.%m.%Y %H:%M}, {len(scans)} Scans insgesamt")
    out("Wert je Stück Rohstoff nach 5 % AH-Gebühr, gerechnet mit dem niedrigsten gelisteten Preis.")
    if chef:
        out(f"Meisterkoch Rang {chef} ist eingerechnet: Werte über Kochrezepte sind Durchschnittswerte.")
    else:
        out(f"Meisterkoch ist nicht eingerechnet; bei Kochrezepten steht dabei, was Rang {CHEF_MAX} im Schnitt "
            "brächte.")
    out("Rezepte, die noch niemand gelernt hat, sind aufgeführt, zählen aber nicht zum besten Wert.")
    if span:
        out(f"Abgang = aus den Preisstufen verschwunden seit dem Scan davor ({span // 60} Minuten): verkauft, "
            "abgelaufen oder zurückgezogen. Eine Schätzung, kein gezählter Verkauf.")
    else:
        out("Ob und wie schnell sich etwas verkauft, ist noch nicht bekannt (dafür braucht es zwei Scans mit "
            "Preisstufen).")
    out("")
    if not rows:
        out("Kein Rohstoff dieser Rezepte ist gelistet oder hat einen Händlerwert.")
        return
    for best, item, e in rows:
        seen = [h[item][0] for h in history if item in h]
        if e["raw"] is not None:
            raw = f"roh im AH {money(e['raw'])} ({e['listed']} gelistet"
            if len(seen) > 1 and min(seen) != max(seen):
                raw += f"; in {len(seen)} Scans {money(after_cut(min(seen)))} bis {money(after_cut(max(seen)))}"
            raw += ")"
            if item in drops:
                raw += f", Abgang {drops[item]}"
        else:
            raw = "roh nicht im AH gelistet"
        out(f"{model.name(item)}: {raw}")
        base = e["raw"]
        shown = 0
        # gelernte Rezepte zuerst, dann die noch nicht gelernten; jeweils das eintraeglichste zuerst
        for f in sorted(e["routes"], key=lambda f: (f["unlearned"], -f["value"])):
            # je Rezept nur der bessere der beiden Verkaufswege, hoechstens drei Rezepte
            if any(g["recipe"] is f["recipe"] and g["value"] > f["value"] for g in e["routes"]):
                continue
            if shown == 3:
                break
            shown += 1
            where = "im AH" if f["where"] == "ah" else "beim Händler"
            text = f"    als {model.name(f['recipe']['out'])} {where}: {money(f['value'])}"
            notes = []
            if base is not None:
                d = f["value"] - base
                notes.append(f"{'+' if d >= 0 else '-'}{money(abs(d))} gegenüber roh")
            if f["other"]:
                notes.append(f"übrige Zutaten {money(f['other'])} abgezogen")
            if f["listed"] is not None:
                thin = " - wenige Angebote, Preis unsicher" if f["listed"] < THIN_MARKET else ""
                notes.append(f"{f['listed']} gelistet{thin}")
            if f["chef"] is not None:
                if chef:
                    notes.append(f"mit Meisterkoch Rang {chef} im Schnitt; ohne Bonus {money(f['base'])}")
                else:
                    notes.append(f"mit Meisterkoch Rang {CHEF_MAX} im Schnitt {money(f['chef'])}")
            if f["unlearned"]:
                notes.append("Rezept noch nicht gelernt")
            out(text + (f"  ({'; '.join(notes)})" if notes else ""))
        if e["vendor"] is not None and (base is None or e["vendor"] >= base):
            out(f"    roh beim Händler: {money(e['vendor'])}")
        how = summarise(e)
        if how["how"] == "craft":
            verdict = "verarbeiten lohnt sich"
        elif how["how"] == "raw":
            verdict = "roh verkaufen bringt am meisten"
        else:
            verdict = "roh beim Händler verkaufen bringt am meisten"
        out(f"    -> {verdict}: {money(best)} je Stück")
        if how["wish"]:
            w = how["wish"]
            out(f"    Rezept fehlt: als {model.name(w['recipe']['out'])} "
                f"{'im AH' if w['where'] == 'ah' else 'beim Händler'} wären es {money(w['value'])}")
    out("")
    out(f"{len(rows)} Rohstoffe, der wertvollste zuerst.")


# ---------------------------------------------------------------------------
# Kochen und Angeln zusammen (entspricht Calc.CatchPlaces / Calc.MainIngredient und dem Fenster "Kochen")
# ---------------------------------------------------------------------------
PLACE_MIN = 10    # unter so vielen gezaehlten Stueck gilt der Anteil eines Gebiets noch als unsicher


def catch_places(zones):
    """zones = { zone_key: rec } wie aus load_fishing().

    -> { itemID: [ { key, zone, sub, count, pieces, share, sure } ] } - je Gegenstand die Gebiete, in denen er
    gefangen wurde. share = sein Anteil an allen dort gezaehlten Stuecken; sure = dort wurden mindestens
    PLACE_MIN Stueck gezaehlt. Reihenfolge: sichere Gebiete zuerst, dann der hoechste Anteil."""
    out = {}
    for key, rec in zones.items():
        items = {i: c for i, c in (rec.get("items") or {}).items() if c > 0}
        pieces = sum(items.values())
        for item, count in items.items():
            out.setdefault(item, []).append({
                "key": key, "zone": rec.get("zone"), "sub": rec.get("sub"), "count": count, "pieces": pieces,
                "share": count / pieces, "sure": pieces >= PLACE_MIN})
    for places in out.values():
        places.sort(key=lambda p: (not p["sure"], -p["share"], -p["count"], p["key"]))
    return out


def main_ingredient(model, prices, recipe, caught=()):
    """Die gesammelte Hauptzutat eines Rezepts: (itemID, Menge, Zahl der uebrigen Zutaten) oder None.

    Vorrang hat eine selbst gefangene Zutat (caught), dann eine, die kein Haendler verkauft (Gewuerze scheiden
    so aus), dann der hoechste Wert (Menge x guenstigster Preis, ohne Preis 0); bei Gleichstand die zuerst
    genannte."""
    best = None
    for rg in recipe["reagents"]:
        ids = rg["ids"]
        if not ids:
            continue
        vendor = any(i in model.vendor_buy for i in ids)
        fished = [i for i in ids if i in caught]
        rank = (2 if fished else 0) + (0 if vendor else 1)
        value = (unit_cost(model, prices, ids) or 0) * rg["qty"]
        if best is None or (rank, value) > (best[2], best[3]):
            best = (fished[0] if fished else ids[0], rg["qty"], rank, value)
    if best is None:
        return None
    return best[0], best[1], len(recipe["reagents"]) - 1


def place_text(place):
    name = f"{place['sub']}, {place['zone']}" if place.get("sub") else place["zone"]
    share = f"{place['share']:.0%}" if place["sure"] else f"erst {place['pieces']} Stück gezählt"
    return f"{name} ({share})"


def cooking_rows(model, prices, tiers=None, chef=0, zones=None):
    """Je Kochrezept: Bewertung wie im Addon-Fenster "Kochen".

    -> [ { recipe, main, qty, others, raw_price (Stueckpreis der Hauptzutat im AH oder None), cost (alle
           Zutaten einer Herstellung oder None), ah_unit, ah_profit, vendor_profit, gain (der bessere der
           beiden Gewinne oder None), places } ] - der hoechste Gewinn zuerst, ohne Gewinnangabe ans Ende"""
    places = catch_places(zones or {})
    pricing = Pricing(model, prices, tiers, bonus=chef_bonus(chef))
    rows = []
    for r in model.recipes.values():
        if r.get("prof_id") != COOKING or r["odd"] or not r["out"]:
            continue
        res = pricing.evaluate(r)
        main = main_ingredient(model, prices, r, places)
        cost = res["buy"]["cost"]
        ah_profit = res["ah_revenue"] - cost if res["ah_revenue"] is not None and cost is not None else None
        gains = [g for g in (ah_profit, res["profit_buy"]) if g is not None]
        rows.append({
            "recipe": r, "main": main[0] if main else None, "qty": main[1] if main else None,
            "others": main[2] if main else 0,
            "raw_price": prices[main[0]][0] if main and main[0] in prices else None,
            "cost": cost, "ah_unit": res["ah_unit"], "ah_profit": ah_profit, "vendor_profit": res["profit_buy"],
            "gain": max(gains) if gains else None, "places": places.get(main[0]) if main else None})
    rows.sort(key=lambda row: (row["gain"] is None, -(row["gain"] or 0), model.name(row["recipe"]["out"])))
    return rows


def cooking_report(con, out=print, chef=0):
    """Kochrezepte mit Hauptzutat, Preisen, Gewinn und Fundort der Zutat (aus den eigenen Angelfaengen)."""
    model = Model(con)
    scans = load_scans(con)
    if not scans:
        out("Die Datenbank enthält noch keine Scans.")
        return
    chef = max(0, min(CHEF_MAX, int(chef)))
    scan_id = scans[-1][0]
    rows = cooking_rows(model, load_prices(con, scan_id), load_tiers(con, scan_id), chef, load_fishing(con))
    out(f"Kochrezepte mit dem Scan vom {datetime.fromtimestamp(scans[-1][1]):%d.%m.%Y %H:%M}"
        f"{f', Meisterkoch Rang {chef} im Schnitt' if chef else ''}. Höchster Gewinn zuerst.")
    out("Zutat/Gericht im AH: niedrigster gelisteter Stückpreis. Gewinn AH: nach 5 % Gebühr, kein sicherer Erlös.")
    out("Fundort: nur aus den eigenen, mitgezählten Angelfängen.")
    for row in rows:
        r = row["recipe"]
        learned = "" if r["crafters"] else "  [nicht gelernt]"
        out(f"{model.name(r['out'])}{learned}")
        if row["main"] is None:
            continue
        more = f" +{row['others']}" if row["others"] else ""
        out(f"    Zutat: {row['qty']} x {model.name(row['main'])}{more}, im AH {money(row['raw_price'])}; "
            f"Kosten {money(row['cost'])}; Gericht im AH {money(row['ah_unit'])}; "
            f"Gewinn AH {money(row['ah_profit'])}, Händler {money(row['vendor_profit'])}")
        if row["places"]:
            out("    Fundort: " + "; ".join(place_text(p) for p in row["places"][:4]))
    out("")
    out(f"{len(rows)} Kochrezepte.")


def load_fishing(con):
    """Die gezaehlten Angelfaenge: { zone_key: rec } mit rec wie in fishing(), dazu zone, sub, last"""
    zones = {}
    for key, zone, sub, n, q, lure, secs, nt, last in con.execute(
            "SELECT zone_key, zone, subzone, catches, bonus_q, lure_catches, seconds, timed_catches, last_at "
            "FROM fishing_zone"):
        zones[key] = {"zone": zone, "sub": sub, "n": n, "q": q, "lure": lure, "secs": secs, "nt": nt,
                      "last": last, "items": {}}
    for key, item, qty in con.execute("SELECT zone_key, item_id, quantity FROM fishing_item"):
        if key in zones:
            zones[key]["items"][item] = qty
    return zones


def raw_worth(model, prices, item):
    """Bester Wert eines Gegenstands ohne Rezept: roh im AH (nach Gebuehr) oder beim Haendler; None ohne Wert"""
    values = []
    if item in prices:
        values.append(after_cut(prices[item][0]))
    if model.sell.get(item):
        values.append(model.sell[item])
    return max(values) if values else None


def fishing_report(con, out=print, chef=0, lure=0):
    """Je Gebiet: was ein Fang im Schnitt wert ist (bester Weg je Fisch, letzter Scan), haeufigste Faenge."""
    model = Model(con)
    scans = load_scans(con)
    zones = load_fishing(con)
    if not zones:
        out("Es sind noch keine Angelfänge gespeichert.")
        return
    if not scans:
        out("Die Datenbank enthält noch keine Scans - ohne Preise lässt sich kein Fang bewerten.")
        return
    chef, lure = max(0, min(CHEF_MAX, int(chef))), max(0, min(2, int(lure)))
    prices = load_prices(con, scans[-1][0])
    prof_ids = dict(con.execute("SELECT recipe_id, profession_id FROM recipe"))
    recipes = [r for r in model.recipes.values() if prof_ids.get(r["id"]) in GATHER_PROFESSIONS]
    index = analyse(model, prices, recipes, chef_bonus(chef))

    def worth(item):
        return summarise(index[item])["best"] if item in index else raw_worth(model, prices, item)

    out(f"Angelfänge in {len(zones)} Gebieten, bewertet mit dem Scan vom "
        f"{datetime.fromtimestamp(scans[-1][1]):%d.%m.%Y %H:%M}.")
    out(f"Wert je Stück: der beste Weg heute (roh oder mit einem gelernten Rezept gekocht"
        f"{f', Meisterkoch Rang {chef}' if chef else ''}); AH-Werte nach 5 % Gebühr, kein sicherer Erlös.")
    rows = sorted(((fishing(rec, worth), key, rec) for key, rec in zones.items()),
                  key=lambda row: (-(row[0]["base"] or 0), row[1]))
    for res, _key, rec in rows:
        name = f"{rec['zone']} - {rec['sub']}" if rec.get("sub") else rec["zone"]
        line = f"{name}: {res['catches']} Fänge, {res['pieces']} Stück, je Fang {money(res['base'])}"
        if lure:
            line += f" (mit Ködermeister Rang {lure} und Köder {money(with_luremaster(res, lure))})"
        if res["per_hour"]:
            each = with_luremaster(res, lure) if lure else res["base"]
            line += f", {res['per_hour']:.0f} Fänge je Stunde = {money(each * res['per_hour'])} je Stunde"
        if res["unpriced"]:
            line += f", {res['unpriced']} Stück ohne Wert"
        out(line)
        for row in res["rows"][:8]:
            value = f"{money(row['value'])} je Stück" if row["value"] is not None else "kein Wert"
            out(f"    {row['share']:.0%}  {model.name(row['item'])}: {row['count']} Stück, {value}")


def main(argv=None):
    ap = argparse.ArgumentParser(description="Was ist ein Rohstoff wert: roh oder verarbeitet?")
    ap.add_argument("--db", default=DEFAULT_DB)
    ap.add_argument("--alle", action="store_true", help="Rezepte aller Berufe statt nur Bergbau und Kochkunst")
    ap.add_argument("--meisterkoch", type=int, default=0, choices=range(0, CHEF_MAX + 1), metavar="RANG",
                    help="Rang des Vermächtnis-Bonus Meisterkoch (0-5) in die Kochrezepte einrechnen")
    ap.add_argument("--angeln", action="store_true", help="die gezählten Angelfänge je Gebiet auswerten")
    ap.add_argument("--koedermeister", type=int, default=0, choices=range(0, 3), metavar="RANG",
                    help="mit --angeln: Wert je Fang auch mit Ködermeister (0-2) und Köder angeben")
    ap.add_argument("--kochen", action="store_true",
                    help="Kochrezepte mit Hauptzutat, Preisen, Gewinn und Fundort der Zutat")
    args = ap.parse_args(argv)
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    if not os.path.exists(args.db):
        print(f"Datenbank nicht gefunden: {args.db}")
        return 1
    con = open_db(args.db)  # bringt eine ältere Datenbank dabei auf den aktuellen Stand
    try:
        if args.kochen:
            cooking_report(con, chef=args.meisterkoch)
        elif args.angeln:
            fishing_report(con, chef=args.meisterkoch, lure=args.koedermeister)
        else:
            report(con, all_professions=args.alle, chef=args.meisterkoch)
    finally:
        con.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
