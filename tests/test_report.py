"""Tests fuer die Rechnung der Auswertung (tools\\sp_report.py). Sie entspricht Calc.lua im Addon.
Aufruf aus dem Projektordner SellerProfit:
    python tests\\test_report.py
"""
import os
import sqlite3
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import sp_import as imp  # noqa: E402
import sp_report as rep  # noqa: E402

ORE, BAR, GLOVE, FLUX, ROD = 2770, 2840, 3000, 2880, 200


class FakeModel:
    def __init__(self, recipes, sell, vendor_buy=None):
        self.names, self.sell, self.vendor_buy = {}, sell, vendor_buy or {}
        self.recipes = {r["id"]: r for r in recipes}
        self.makers = {}
        for r in recipes:
            if r["out"]:
                self.makers.setdefault(r["out"], []).append(r)

    def name(self, item):
        return f"Gegenstand {item}"


def recipe(rid, out, yield_, *reagents):
    return {"id": rid, "name": f"Rezept {rid}", "prof": "Test", "out": out, "yield": yield_, "odd": False,
            "crafters": ["Tester"], "reagents": [{"ids": [item], "qty": qty} for item, qty in reagents]}


SMELT = recipe(1, BAR, 1, (ORE, 1))
GLOVES = recipe(2, GLOVE, 1, (BAR, 10))


class TierCost(unittest.TestCase):
    def test_tiers(self):
        tiers = [(500, 25), (700, 100)]
        self.assertEqual(rep.tier_cost(tiers, 10), (5000, True))
        self.assertEqual(rep.tier_cost(tiers, 25), (12500, True))
        self.assertEqual(rep.tier_cost(tiers, 30), (12500 + 5 * 700, True))
        self.assertEqual(rep.tier_cost(tiers, 125), (12500 + 70000, True))
        # mehr als gelistet: der Rest zaehlt zum teuersten Preis, Ergebnis ist eine Untergrenze
        self.assertEqual(rep.tier_cost(tiers, 130), (12500 + 70000 + 5 * 700, False))
        self.assertEqual(rep.tier_cost([], 5), (None, False))


class WithoutTiers(unittest.TestCase):
    def test_glove_example(self):
        model = FakeModel([SMELT, GLOVES], {GLOVE: 10000})
        res = rep.Pricing(model, {BAR: (600, 120), ORE: (500, 300)}).evaluate(GLOVES)
        self.assertEqual(res["profit_buy"], 4000)
        self.assertEqual(res["profit_best"], 5000)
        self.assertEqual(res["best"]["parts"][0]["how"], "craft")
        # ohne Preisstufen gibt es keine Aussage zur Stueckzahl
        self.assertIsNone(res["batch"])
        self.assertTrue(rep.any_inexact(res["best"]["parts"]))

    def test_missing_price(self):
        model = FakeModel([GLOVES], {GLOVE: 10000})
        res = rep.Pricing(model, {}).evaluate(GLOVES)
        self.assertIsNone(res["profit_best"])
        self.assertEqual(res["state"], "Preis fehlt")
        self.assertEqual(res["best"]["missing"], [BAR])


class WithTiers(unittest.TestCase):
    def pricing(self, sell, ore_tiers, bar_tiers=None, vendor=None, recipes=(SMELT, GLOVES)):
        model = FakeModel(list(recipes), sell, vendor)
        prices, tiers = {}, {}
        if ore_tiers:
            prices[ORE], tiers[ORE] = (ore_tiers[0][0], sum(q for _p, q in ore_tiers)), ore_tiers
        if bar_tiers:
            prices[BAR], tiers[BAR] = (bar_tiers[0][0], sum(q for _p, q in bar_tiers)), bar_tiers
        return rep.Pricing(model, prices, tiers)

    def test_single_craft_uses_first_tier(self):
        p = self.pricing({GLOVE: 5800}, [(500, 25), (700, 100)], [(600, 1000)])
        res = p.evaluate(GLOVES)
        self.assertEqual(res["best"]["cost"], 5000)
        self.assertEqual(res["profit_best"], 800)
        self.assertFalse(rep.any_inexact(res["best"]["parts"]))

    def test_batch_stops_when_cheap_material_is_gone(self):
        # 25 Erz zu 5s, danach 7s; Barren 6s. Erloes 58s je Handschuh (10 Barren).
        # 1: 800   2: 1600   3: 17400-16000 = 1400   4: 200   danach Verlust
        p = self.pricing({GLOVE: 5800}, [(500, 25), (700, 100)], [(600, 1000)])
        batch = p.evaluate(GLOVES)["batch"]
        self.assertEqual(batch, {"crafts": 2, "profit": 1600, "cost": 10000, "limit": "price"})

    def test_plan_switches_to_buying_when_crafting_gets_expensive(self):
        p = self.pricing({GLOVE: 5800}, [(500, 25), (700, 100)], [(600, 1000)])
        self.assertEqual(p.plan(GLOVES, True, 3)["cost"], 12500 + 5 * 700)   # 30 Erz
        self.assertEqual(p.plan(GLOVES, True, 6)["cost"], 36000)             # 60 Barren kaufen (Erz: 37000)
        self.assertEqual(p.plan(GLOVES, True, 6)["parts"][0]["how"], "buy")

    def test_batch_stops_at_listed_quantity(self):
        p = self.pricing({GLOVE: 5800}, [(500, 25)])
        batch = p.evaluate(GLOVES)["batch"]
        self.assertEqual(batch["crafts"], 2)
        self.assertEqual(batch["profit"], 1600)
        self.assertEqual(batch["limit"], "stock")

    def test_batch_cap(self):
        p = self.pricing({GLOVE: 5800}, [(500, 100000)])
        batch = p.batch(GLOVES, 5800, cap=7)
        self.assertEqual((batch["crafts"], batch["profit"], batch["limit"]), (7, 5600, "cap"))

    def test_no_batch_without_profit(self):
        p = self.pricing({GLOVE: 4000}, [(500, 100)])
        res = p.evaluate(GLOVES)
        self.assertEqual(res["profit_best"], -1000)
        self.assertIsNone(res["batch"])

    def test_single_craft_short_of_material(self):
        p = self.pricing({GLOVE: 5800}, [(500, 4)])
        res = p.evaluate(GLOVES)
        self.assertTrue(rep.any_short(res["best"]["parts"]))
        self.assertIsNone(res["batch"])

    def test_vendor_material_is_exact_and_unlimited(self):
        gloves = recipe(3, GLOVE, 1, (BAR, 10), (FLUX, 2))
        p = self.pricing({GLOVE: 7000}, None, [(600, 30)], vendor={FLUX: 25}, recipes=(gloves,))
        res = p.evaluate(gloves)
        self.assertEqual(res["best"]["cost"], 6050)
        self.assertFalse(rep.any_inexact(res["best"]["parts"]))
        self.assertEqual(res["batch"]["crafts"], 3)       # 30 Barren reichen fuer drei
        self.assertEqual(res["batch"]["limit"], "stock")

    def test_intermediate_with_yield(self):
        # 3 Erz -> 2 Stangen; ein Teil braucht 3 Stangen: zwei Herstellungen, eine Stange bleibt uebrig
        rods = recipe(4, ROD, 2, (ORE, 3))
        part = recipe(5, GLOVE, 1, (ROD, 3))
        p = self.pricing({GLOVE: 5000}, [(100, 12)], recipes=(rods, part))
        res = p.evaluate(part)
        self.assertEqual(res["best"]["cost"], 600)
        self.assertEqual(res["best"]["parts"][0]["crafts"], 2)
        # zwei Teile brauchen 6 Stangen = 3 Herstellungen = 9 Erz; drei Teile 9 Stangen = 5 Herst. = 15 Erz > 12
        self.assertEqual(res["batch"]["crafts"], 2)
        self.assertEqual(res["batch"]["cost"], 900)
        self.assertEqual(res["batch"]["limit"], "stock")


class FromStock(unittest.TestCase):
    def pricing(self, owned, recipes=(SMELT, GLOVES), prices=None):
        model = FakeModel(list(recipes), {GLOVE: 10000})
        if prices is None:
            prices = {BAR: (600, 500), ORE: (500, 500)}
        return rep.Pricing(model, prices, None, owned)

    def test_nothing_owned(self):
        self.assertIsNone(self.pricing({}).from_stock(GLOVES))
        self.assertIsNone(self.pricing({BAR: 9}).from_stock(GLOVES))

    def test_direct_material(self):
        stock = self.pricing({BAR: 37}).from_stock(GLOVES)
        self.assertEqual(stock["crafts"], 3)
        self.assertEqual(stock["used"], {BAR: 30})
        self.assertEqual(stock["ah_value"], 18000)
        self.assertEqual(stock["unpriced"], [])

    def test_intermediate_is_made_from_owned_raw_material(self):
        # 7 Barren und 25 Erz: drei Handschuhe brauchen 30 Barren = 7 vorhandene + 23 verhuettete
        stock = self.pricing({BAR: 7, ORE: 25}).from_stock(GLOVES)
        self.assertEqual(stock["crafts"], 3)
        self.assertEqual(stock["used"], {BAR: 7, ORE: 23})
        self.assertEqual(stock["ah_value"], 7 * 600 + 23 * 500)

    def test_same_material_for_two_reagents_is_not_counted_twice(self):
        double = recipe(6, GLOVE, 1, (BAR, 10), (BAR, 5))
        stock = self.pricing({BAR: 29}, recipes=(double,)).from_stock(double)
        self.assertEqual(stock["crafts"], 1)   # 15 je Herstellung: 29 reichen fuer eine, nicht fuer zwei
        self.assertEqual(stock["used"], {BAR: 15})

    def test_yield_surplus_and_missing_price(self):
        rods = recipe(4, ROD, 2, (ORE, 3))
        part = recipe(5, GLOVE, 1, (ROD, 3))
        p = self.pricing({ORE: 9}, recipes=(rods, part), prices={})
        stock = p.from_stock(part)
        # 2 Teile = 6 Stangen = 3 Herstellungen = 9 Erz; kein AH-Preis fuer Erz
        self.assertEqual(stock["crafts"], 2)
        self.assertEqual(stock["used"], {ORE: 9})
        self.assertEqual(stock["ah_value"], 0)
        self.assertEqual(stock["unpriced"], [ORE])

    def test_cap_and_cycle(self):
        self.assertEqual(self.pricing({BAR: 100000}).from_stock(GLOVES, cap=4)["crafts"], 4)
        a = recipe(7, 11, 1, (12, 1))
        b = recipe(8, 12, 1, (11, 1))
        part = recipe(9, GLOVE, 1, (11, 1))
        self.assertIsNone(self.pricing({ORE: 5}, recipes=(a, b, part)).from_stock(part))

    def test_advantage_against_selling_the_material(self):
        p = self.pricing({BAR: 37})
        res = p.evaluate(GLOVES)
        # 3 Handschuhe = 3g beim Haendler; 30 Barren zu 6s = 1g 80s, nach 5 % Gebuehr 1g 71s
        self.assertEqual(rep.stock_advantage(res), (30000, 17100, 12900))
        cheap = FakeModel([GLOVES], {GLOVE: 5000})
        res = rep.Pricing(cheap, {BAR: (600, 500)}, None, {BAR: 10}).evaluate(GLOVES)
        self.assertEqual(rep.stock_advantage(res), (5000, 5700, -700))


class ReportFromDatabase(unittest.TestCase):
    def test_report_runs_on_imported_data(self):
        con = sqlite3.connect(":memory:")
        con.executescript(imp.SCHEMA)
        data = {
            "snapshots": {1: {"v": 1, "t": 1000, "realm": "R", "faction": "Horde", "complete": True, "items": 2,
                              "data": f"{ORE}:500:125;{BAR}:600:1000",
                              "tiers": f"{ORE}=500*25,700*100;{BAR}=600*1000", "tiersComplete": True}},
            "itemCache": {"key": "1|deDE", "items": {GLOVE: {"n": "Handschuhe", "s": 5800},
                                                     BAR: {"n": "Barren", "s": 10}, ORE: {"n": "Erz", "s": 5}}},
            "chars": {"P1": {"name": "Tester", "realm": "R", "faction": "Horde", "seen": 1},
                      "P2": {"name": "Fremd", "realm": "R", "faction": "Alliance", "seen": 1}},
            "inventory": {"P1": {"bags": {BAR: 12}, "bagsAt": 1, "bank": {ORE: 9}, "bankAt": 1},
                          "P2": {"bags": {BAR: 500}, "bagsAt": 1}},
            "recipes": {"P1": {164: {"name": "Schmiedekunst", "scanned": 1, "list": {
                1: {"id": 1, "name": "Verhütten", "out": BAR, "yield": 1,
                    "reagents": {1: {"ids": {1: ORE}, "qty": 1}}},
                2: {"id": 2, "name": "Handschuhe", "out": GLOVE, "yield": 1,
                    "reagents": {1: {"ids": {1: BAR}, "qty": 10}}}}}}},
        }
        imp.import_data(con, data, now=2000)
        lines = []
        rep.report(con, out=lines.append)
        text = "\n".join(lines)
        self.assertIn("Preisstufen für 2 Materialien", text)
        self.assertIn("Handschuhe (Schmiedekunst, Tester)", text)
        self.assertIn("Gewinn 8s 0c", text)
        self.assertIn("Lohnt sich für 2 Herstellungen: Gesamtgewinn 16s 0c, Einsatz 1g 0s 0c", text)
        self.assertIn("herstellen: Barren", text)
        # Bestand: 12 Barren + 9 Erz der eigenen Fraktion (die 500 der anderen Fraktion zaehlen nicht)
        self.assertEqual(rep.load_owned(con, "R", "Horde"), {BAR: 12, ORE: 9})
        self.assertIn("Aus dem Bestand herstellbar", text)
        # 12 Barren zu 6s und 8 Erz zu 5s = 1g 12s, nach Gebuehr 1g 6s 40c; zwei Handschuhe beim Haendler 1g 16s
        self.assertIn("2 x Handschuhe (Schmiedekunst): roh im AH 1g 6s 40c, Händler 1g 16s 0c "
                      "-> am meisten: herstellen und beim Händler verkaufen", text)
        self.assertIn("9 x Barren (Schmiedekunst): roh im AH 42s 75c, Händler 90c, hergestellt im AH 51s 30c "
                      "-> am meisten: herstellen und im AH verkaufen", text)
        # 2 Handschuhe = 20 Barren: die 12 vorhandenen und 8 aus Erz verhuettete (nach Item-ID sortiert)
        self.assertIn("verbraucht: 8 x Erz, 12 x Barren", text)
        con.close()


class ShoppingList(unittest.TestCase):
    def pricing(self, recipes, tiers, vendor=None):
        model = FakeModel(list(recipes), {}, vendor)
        prices = {item: (steps[0][0], sum(q for _p, q in steps)) for item, steps in tiers.items()}
        return rep.Pricing(model, prices, tiers)

    def test_buy_up_to_price_and_limit(self):
        # 25 Erz zu 5s, 100 zu 7s; Barren 6s. Drei Handschuhe = 30 Barren: Erz kaufen und verhuetten
        p = self.pricing((SMELT, GLOVES), {ORE: [(500, 25), (700, 100)], BAR: [(600, 1000)]})
        s = p.shopping(GLOVES, 3, 5800)
        self.assertEqual(s["cost"], 12500 + 5 * 700)
        self.assertEqual(s["revenue"], 17400)
        self.assertEqual(s["profit"], 1400)
        self.assertEqual(len(s["items"]), 1)
        ore = s["items"][0]
        self.assertEqual((ore["item"], ore["qty"], ore["cost"], ore["up_to"]), (ORE, 30, 16000, 700))
        self.assertEqual(ore["limit"], 580)          # 17400 / 30: so viel darf das Erz im Schnitt kosten
        self.assertFalse(ore["short"])
        # erst verhuetten, dann die Handschuhe
        self.assertEqual([(st["recipe"]["id"], st["crafts"]) for st in s["steps"]], [(1, 30), (2, 3)])

    def test_same_material_from_two_branches_is_priced_as_one_quantity(self):
        # ein Teil braucht 2 Stangen und 4 Barren; die Stange wird aus 3 Barren gemacht (nicht kaufbar)
        rod = recipe(4, ROD, 1, (BAR, 3))
        part = recipe(5, GLOVE, 1, (ROD, 2), (BAR, 4))
        p = self.pricing((rod, part), {BAR: [(100, 8), (200, 100)]})
        s = p.shopping(part, 1, 3000)
        bar = s["items"][0]
        self.assertEqual(bar["qty"], 10)                       # 6 fuer die Stangen + 4 direkt
        self.assertEqual(bar["cost"], 8 * 100 + 2 * 200)       # als eine Menge: nur 8 Stueck sind billig
        self.assertEqual(bar["up_to"], 200)
        self.assertEqual(s["cost"], 1200)
        # die Einzelrechnung nimmt fuer beide Zweige die billige Stufe an und liegt darunter
        self.assertEqual(p.plan(part, True, 1)["cost"], 6 * 100 + 4 * 100)
        self.assertEqual([(st["recipe"]["id"], st["crafts"]) for st in s["steps"]], [(4, 2), (5, 1)])

    def test_vendor_material_shortage_and_missing_price(self):
        gloves = recipe(3, GLOVE, 1, (BAR, 10), (FLUX, 2))
        p = self.pricing((gloves,), {BAR: [(600, 15)]}, vendor={FLUX: 25})
        s = p.shopping(gloves, 2)
        items = {b["item"]: b for b in s["items"]}
        self.assertTrue(items[BAR]["short"])                   # 20 gebraucht, 15 gelistet
        self.assertEqual(items[BAR]["up_to"], 600)
        self.assertEqual((items[FLUX]["src"], items[FLUX]["cost"], items[FLUX]["up_to"]), ("vendor", 100, 25))
        self.assertIsNone(s["profit"])                         # ohne Erloes kein Gewinn und keine Preisgrenze
        self.assertIsNone(items[BAR]["limit"])
        self.assertIsNone(self.pricing((gloves,), {BAR: [(600, 15)]}).shopping(gloves, 1))

    def test_tier_top(self):
        tiers = [(500, 25), (700, 100)]
        self.assertEqual(rep.tier_top(tiers, 1), 500)
        self.assertEqual(rep.tier_top(tiers, 25), 500)
        self.assertEqual(rep.tier_top(tiers, 26), 700)
        self.assertEqual(rep.tier_top(tiers, 9999), 700)
        self.assertIsNone(rep.tier_top([], 5))


class OwnTrades(unittest.TestCase):
    def test_totals_and_report(self):
        con = sqlite3.connect(":memory:")
        con.executescript(imp.SCHEMA)
        day = 86400
        data = {
            "snapshots": {1: {"v": 1, "t": 20 * day, "realm": "R", "faction": "Horde", "complete": True,
                              "data": f"{ORE}:500:300"}},
            "itemCache": {"key": "1|deDE", "items": {ORE: {"n": "Erz", "s": 5}, GLOVE: {"n": "Handschuhe", "s": 1}}},
            "chars": {"P1": {"name": "Tester", "realm": "R", "faction": "Horde", "seen": 1}},
            "ledger": {
                1: {"id": 1, "t": 2 * day, "k": "buy", "i": ORE, "q": 100, "c": 40000, "ch": "P1"},      # alt
                2: {"id": 2, "t": 19 * day, "k": "buy", "i": ORE, "q": 30, "c": 16000, "ch": "P1"},
                3: {"id": 3, "t": 19 * day, "k": "sale", "n": "Handschuhe", "i": GLOVE, "q": 2, "c": 20000,
                    "f": 1000, "ch": "P1"},
                4: {"id": 4, "t": 20 * day, "k": "vendor", "i": GLOVE, "q": 1, "c": 5800, "ch": "P1"}},
        }
        imp.import_data(con, data, now=21 * day)
        self.assertEqual(rep.trade_totals(con), {"entries": 4, "bought": 56000, "sold_ah": 19000, "fees": 1000,
                                                 "sold_vendor": 5800, "net": -31200})
        week = rep.trade_totals(con, 13 * day)
        self.assertEqual((week["entries"], week["bought"], week["net"]), (3, 16000, 8800))
        self.assertEqual(rep.trade_totals(con, 30 * day)["entries"], 0)

        lines = []
        rep.report(con, out=lines.append)
        text = "\n".join(lines)
        self.assertIn("Eigene Käufe und Verkäufe (4 Einträge, vom Spiel bestätigt):", text)
        self.assertIn("letzte 7 Tage: gekauft 1g 60s 0c, im AH verkauft 1g 90s 0c (nach 10s 0c Gebühr), "
                      "beim Händler verkauft 58s 0c -> Ergebnis 88s 0c", text)
        self.assertIn("gesamt: gekauft 5g 60s 0c", text)
        self.assertIn("Erz: gekauft 130 für 5g 60s 0c (im Schnitt 4s 31c)", text)
        self.assertIn("Handschuhe: verkauft 3 für 2g 48s 0c (im Schnitt 82s 67c)", text)
        con.close()


class SellInAuctionHouse(unittest.TestCase):
    def test_second_sale_route(self):
        model = FakeModel([SMELT, GLOVES], {GLOVE: 4000})
        res = rep.Pricing(model, {BAR: (600, 120), ORE: (500, 300), GLOVE: (9000, 12)}).evaluate(GLOVES)
        self.assertEqual(res["profit_best"], -1000)            # beim Haendler ein Verlust
        self.assertEqual((res["ah_unit"], res["ah_listed"]), (9000, 12))
        self.assertEqual(res["ah_revenue"], 8550)              # 90s abzueglich 5 % Gebuehr
        self.assertEqual(res["ah_profit_best"], 3550)          # ueber Erz und Verhuetten (50s Kosten)

    def test_product_not_listed(self):
        model = FakeModel([GLOVES], {GLOVE: 4000})
        res = rep.Pricing(model, {BAR: (600, 120)}).evaluate(GLOVES)
        self.assertIsNone(res["ah_unit"])
        self.assertIsNone(res["ah_profit_best"])


class LegacyBonus(unittest.TestCase):
    """Vermaechtnis-Bonus Meisterkoch (Chance auf ein zusaetzliches Stueck).
    Dieselben Zahlen wie in tests\\test_calc.lua, Abschnitt 19.
    Feilschen wird nicht gerechnet: der Haendlerpreis gilt so, wie ein Haendler ihn gezeigt hat."""
    FISH, MEAL, FEAST = 6000, 6002, 6010

    def test_revenue_with_chance_of_one_extra_item(self):
        self.assertEqual(rep.revenue(100, 1), 100)
        self.assertEqual(rep.revenue(25, 1, 50), 37)       # 25 + 12,5 -> abgerundet
        self.assertEqual(rep.revenue(25, 2, 50), 62)       # ein Stueck mehr, nicht die doppelte Ausbeute
        self.assertEqual(rep.revenue(33, 1, 30), 42)       # 33 + 9,9
        self.assertEqual(rep.revenue(120, 1, 10), 132)

    def test_chef_bonus_only_for_cooking(self):
        self.assertEqual(rep.chef_bonus(3)({"prof_id": rep.COOKING}), 30)
        self.assertEqual(rep.chef_bonus(3)({"prof_id": 164}), 0)
        self.assertEqual(rep.chef_bonus(9)({"prof_id": rep.COOKING}), 50)
        self.assertEqual(rep.chef_bonus(5)({}), 0)

    def pricing(self, bonus, fish_tiers=((100, 10), (170, 100)), extra=()):
        cook = recipe(2, self.MEAL, 1, (self.FISH, 1))
        model = FakeModel([cook, *extra], {self.MEAL: 120, self.FEAST: 1000})
        tiers = {self.FISH: list(fish_tiers)}
        prices = {self.FISH: (fish_tiers[0][0], sum(q for _p, q in fish_tiers)), self.MEAL: (200, 40)}
        return rep.Pricing(model, prices, tiers, None, bonus), cook

    def test_evaluate_without_and_with_bonus(self):
        p, cook = self.pricing(None)
        res = p.evaluate(cook)
        self.assertEqual((res["bonus_pct"], res["revenue"], res["profit_best"]), (0, 120, 20))
        self.assertEqual((res["ah_revenue"], res["ah_profit_best"]), (190, 90))
        # zehn Fische zu 1s, danach 1s 70c: ohne Bonus lohnt es nur fuer die zehn billigen
        self.assertEqual(res["batch"], {"crafts": 10, "profit": 200, "cost": 1000, "limit": "price"})

        p, cook = self.pricing(lambda r: 50 if r["id"] == 2 else 0)
        res = p.evaluate(cook)
        self.assertEqual((res["bonus_pct"], res["revenue"], res["profit_best"]), (50, 180, 80))
        self.assertEqual((res["ah_revenue"], res["ah_profit_best"]), (285, 185))       # 190 + 95
        # mit Bonus bringt auch der teure Fisch noch 10c je Herstellung: alle 110 gelisteten
        self.assertEqual(res["batch"], {"crafts": 110, "profit": 1800, "cost": 18000, "limit": "stock"})

    def test_bonus_does_not_count_for_intermediates(self):
        # ein Festmahl braucht zwei Gerichte: gerechnet wird mit zwei Herstellungen, nicht mit 1,33
        feast = recipe(3, self.FEAST, 1, (self.MEAL, 2))
        p, _cook = self.pricing(lambda r: 50, fish_tiers=((100, 1000),), extra=(feast,))
        p.prices.pop(self.MEAL)                              # das Gericht ist nicht kaufbar
        res = p.evaluate(feast)
        self.assertEqual(res["best"]["cost"], 200)
        self.assertEqual(res["best"]["parts"][0]["crafts"], 2)
        self.assertEqual(res["revenue"], 1500)

    def test_report_mentions_the_bonus(self):
        con = sqlite3.connect(":memory:")
        con.executescript(imp.SCHEMA)
        data = {
            "snapshots": {1: {"v": 1, "t": 1000, "realm": "R", "faction": "Horde", "complete": True,
                              "data": f"{self.FISH}:100:300"}},
            "itemCache": {"key": "1|deDE", "items": {self.FISH: {"n": "Fisch", "s": 1},
                                                     self.MEAL: {"n": "Gericht", "s": 120}}},
            "chars": {"P1": {"name": "Koch", "realm": "R", "faction": "Horde", "seen": 1}},
            # Einstellungen und der gemerkte Feilschen-Rang stehen in der Spieldatei, der Importer laesst sie aus
            "settings": {"chef": 5, "haggle": 2}, "vendorSeen": {2880: 2},
            "recipes": {"P1": {185: {"name": "Kochkunst", "scanned": 1, "list": {
                1: {"id": 2, "name": "Kochen", "out": self.MEAL, "yield": 1,
                    "reagents": {1: {"ids": {1: self.FISH}, "qty": 1}}}}}}},
        }
        imp.import_data(con, data, now=2000)
        self.assertEqual(rep.Model(con).recipes[2]["prof_id"], rep.COOKING)
        plain, chef = [], []
        rep.report(con, out=plain.append)
        rep.report(con, out=chef.append, chef=5)
        self.assertIn("Händler 1s 20c, Zutaten kaufen 1s 0c, günstigster Weg 1s 0c -> Gewinn 20c", "\n".join(plain))
        self.assertNotIn("Meisterkoch", "\n".join(plain))
        self.assertIn("Meisterkoch Rang 5 ist eingerechnet", "\n".join(chef))
        self.assertIn("Händler 1s 80c, Zutaten kaufen 1s 0c, günstigster Weg 1s 0c -> Gewinn 80c", "\n".join(chef))
        con.close()


class UnlearnedRecipes(unittest.TestCase):
    def setUp(self):
        self.con = sqlite3.connect(":memory:")
        self.con.executescript(imp.SCHEMA)
        data = {
            "snapshots": {1: {"v": 1, "t": 1000, "realm": "R", "faction": "Horde", "complete": True,
                              "data": f"{ORE}:500:300;{BAR}:900:120;{GLOVE}:9000:12;{ROD}:2000:300"}},
            "itemCache": {"key": "1|deDE", "items": {GLOVE: {"n": "Handschuhe", "s": 12000},
                                                     BAR: {"n": "Barren", "s": 10}, ORE: {"n": "Erz", "s": 5},
                                                     ROD: {"n": "Stange", "s": 100}}},
            "chars": {"P1": {"name": "Schmied", "realm": "R", "faction": "Horde", "seen": 1},
                      "P2": {"name": "Zweit", "realm": "R", "faction": "Horde", "seen": 1}},
            "recipes": {
                "P1": {164: {"name": "Schmiedekunst", "scanned": 1, "list": {
                    # gelernt: Stange aus Barren
                    1: {"id": 3, "name": "Stange", "out": ROD, "yield": 1,
                        "reagents": {1: {"ids": {1: BAR}, "qty": 1}}},
                    # nicht gelernt: Handschuhe aus Barren, und das Verhuetten kennt hier niemand
                    2: {"id": 2, "name": "Handschuhe", "out": GLOVE, "yield": 1, "unlearned": True,
                        "source": "Lehrer in Donnerfels", "reagents": {1: {"ids": {1: BAR}, "qty": 10}}},
                    3: {"id": 1, "name": "Verhütten", "out": BAR, "yield": 1, "unlearned": True,
                        "reagents": {1: {"ids": {1: ORE}, "qty": 1}}}}}},
                "P2": {164: {"name": "Schmiedekunst", "scanned": 1, "list": {
                    1: {"id": 2, "name": "Handschuhe", "out": GLOVE, "yield": 1, "unlearned": True,
                        "reagents": {1: {"ids": {1: BAR}, "qty": 10}}}}}}},
        }
        imp.import_data(self.con, data, now=2000)
        self.model = rep.Model(self.con)

    def tearDown(self):
        self.con.close()

    def test_model(self):
        gloves, smelt, rod = self.model.recipes[2], self.model.recipes[1], self.model.recipes[3]
        self.assertTrue(gloves["unlearned"])
        self.assertEqual(gloves["learners"], ["Schmied", "Zweit"])
        self.assertEqual(gloves["source"], "Lehrer in Donnerfels")
        self.assertFalse(rod["unlearned"])
        self.assertEqual(rod["crafters"], ["Schmied"])
        # ein nicht gelerntes Rezept stellt nichts her: Barren muessen gekauft werden
        self.assertTrue(smelt["unlearned"])
        self.assertNotIn(BAR, self.model.makers)
        self.assertIn(ROD, self.model.makers)

    def test_unlearned_recipe_is_priced_with_bought_material(self):
        pricing = rep.Pricing(self.model, rep.load_prices(self.con, 1), None, {BAR: 500})
        res = pricing.evaluate(self.model.recipes[2])
        self.assertEqual(res["best"]["cost"], 9000)      # 10 Barren zu 90s, nicht ueber das ungelernte Verhuetten
        self.assertEqual(res["profit_best"], 3000)
        self.assertIsNone(res["stock"])                  # aus dem Bestand geht es ohne das Rezept nicht

    def test_report_sections(self):
        lines = []
        rep.report(self.con, out=lines.append)
        text = "\n".join(lines)
        self.assertIn("1 gelernte Rezepte: 1 kein Gewinn   |   2 noch nicht gelernt", text)
        # im AH waere auch das ungelernte Verhuetten im Plus (Erz 5s, Barren 9s abzueglich Gebuehr)
        self.assertIn("Noch nicht gelernt (2 Rezepte): 1 brächten beim Händler Gewinn, 1 rechnerisch im AH.", text)
        self.assertIn("Barren (Schmiedekunst, nicht gelernt): Kosten 5s 0c, AH ab 9s 0c je Stück", text)
        self.assertIn("Handschuhe (Schmiedekunst, nicht gelernt): Händler 1g 20s 0c", text)
        self.assertIn("Beruf hat: Schmied, Zweit; woher: Lehrer in Donnerfels", text)
        # gelernte Rezepte im AH: die Stange bringt 20s * 0,95 = 19s bei 9s Kosten
        self.assertIn("Herstellen und im AH verkaufen (1 gelernte Rezepte rechnerisch im Plus)", text)
        self.assertIn("Stange (Schmiedekunst, Schmied): Kosten 9s 0c, AH ab 20s 0c je Stück, nach Gebühr 19s 0c "
                      "-> rechnerisch 10s 0c  (300 gelistet)", text)


if __name__ == "__main__":
    unittest.main(verbosity=1)
