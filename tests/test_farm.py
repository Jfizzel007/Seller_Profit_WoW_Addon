"""Tests fuer die Farmauswertung (tools\\sp_farm.py). Aufruf aus dem Projektordner SellerProfit:
    python tests\\test_farm.py
"""
import os
import sqlite3
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import sp_farm as farm  # noqa: E402
import sp_import as imp  # noqa: E402
from test_report import FakeModel, recipe  # noqa: E402

ORE, BAR, FISH, SPICE, MEAL, ROD = 2770, 2840, 6000, 6001, 6002, 6003


class MainInput(unittest.TestCase):
    def test_single_reagent(self):
        smelt = recipe(1, BAR, 1, (ORE, 2))
        model = FakeModel([smelt], {})
        self.assertEqual(farm.main_input(model, {ORE: (500, 10)}, smelt), (ORE, 2, 0))
        # die einzige Zutat darf auch ohne Preis die Hauptzutat sein
        self.assertEqual(farm.main_input(model, {}, smelt), (ORE, 2, 0))

    def test_most_valuable_reagent_and_other_costs(self):
        cook = recipe(2, MEAL, 1, (SPICE, 1), (FISH, 2))
        model = FakeModel([cook], {})
        self.assertEqual(farm.main_input(model, {FISH: (100, 50), SPICE: (5, 900)}, cook), (FISH, 2, 5))
        # ohne Preis fuer das Gewuerz laesst sich der Wert nicht zuordnen
        self.assertIsNone(farm.main_input(model, {FISH: (100, 50)}, cook))
        # Haendlerware zaehlt zum Haendlerpreis
        model.vendor_buy = {SPICE: 10}
        self.assertEqual(farm.main_input(model, {FISH: (100, 50)}, cook), (FISH, 2, 10))


class Analyse(unittest.TestCase):
    def test_raw_against_processed(self):
        smelt = recipe(1, BAR, 1, (ORE, 2))
        cook = recipe(2, MEAL, 5, (SPICE, 1), (FISH, 2))
        rods = recipe(3, ROD, 1, (BAR, 3))   # Barren sind kein Rohstoff: sie werden selbst hergestellt
        model = FakeModel([smelt, cook, rods], {BAR: 400, MEAL: 30, FISH: 20})
        prices = {ORE: (500, 1000), BAR: (1200, 40), FISH: (100, 300), SPICE: (5, 900), MEAL: (80, 250),
                  ROD: (9000, 5)}
        result = farm.analyse(model, prices, [smelt, cook, rods])
        self.assertEqual(sorted(result), [ORE, FISH])

        ore = result[ORE]
        self.assertEqual((ore["raw"], ore["listed"], ore["vendor"]), (475, 1000, None))
        # 2 Erz -> 1 Barren: im AH 1200 * 0,95 = 1140 -> 570 je Erz; beim Haendler 400 -> 200 je Erz
        self.assertEqual([(f["where"], f["value"], f["listed"]) for f in ore["routes"]],
                         [("ah", 570.0, 40), ("vendor", 200.0, None)])
        self.assertEqual(farm.best_value(ore), 570.0)

        fish = result[FISH]
        self.assertEqual((fish["raw"], fish["vendor"]), (95, 20))
        # 2 Fisch + 1 Gewuerz (5c) -> 5 Gerichte: AH 76 * 5 - 5 = 375 -> 187,5; Haendler 150 - 5 = 145 -> 72,5
        self.assertEqual([(f["where"], f["value"], f["other"]) for f in fish["routes"]],
                         [("ah", 187.5, 5), ("vendor", 72.5, 5)])

    def test_master_chef_preview_and_setting(self):
        smelt = recipe(1, BAR, 1, (ORE, 2))
        cook = recipe(2, MEAL, 5, (SPICE, 1), (FISH, 2))
        model = FakeModel([smelt, cook], {BAR: 400, MEAL: 30, FISH: 20})
        prices = {ORE: (500, 1000), BAR: (1200, 40), FISH: (100, 300), SPICE: (5, 900), MEAL: (80, 250)}

        def chance(r):
            return 50 if r["id"] == 2 else None

        # nicht eingestellt: value = base; "mit Meisterkoch" ist eine Vorschau (ein Stueck mehr mit 50 % Chance)
        result = farm.analyse(model, prices, [smelt, cook], None, chance)
        ah, vendor = result[FISH]["routes"]
        # AH: 76 * 5 + 38 - 5 = 413 -> 206,5; Haendler: 150 + 15 - 5 = 160 -> 80
        self.assertEqual((ah["value"], ah["base"], ah["chef"]), (187.5, 187.5, 206.5))
        self.assertEqual((vendor["value"], vendor["base"], vendor["chef"]), (72.5, 72.5, 80.0))
        self.assertEqual([f["chef"] for f in result[ORE]["routes"]], [None, None])   # kein Kochrezept
        s = farm.summarise(result[FISH])
        self.assertEqual((s["best"], s["how"], s["plain"], s["chef"], s["locked"]), (187.5, "craft", 187.5, 206.5, False))
        s = farm.summarise(result[ORE])
        self.assertEqual((s["best"], s["plain"], s["chef"]), (570.0, 570.0, None))

        # eingestellt: der Bonus zaehlt zum besten Wert
        result = farm.analyse(model, prices, [smelt, cook], lambda r: chance(r) or 0, chance)
        ah = result[FISH]["routes"][0]
        self.assertEqual((ah["value"], ah["base"], ah["chef"]), (206.5, 187.5, 206.5))
        self.assertEqual(farm.best_value(result[FISH]), 206.5)

    def test_unlearned_recipe_is_listed_but_is_not_the_best_value(self):
        steak = recipe(4, MEAL, 1, (FISH, 1))
        steak["unlearned"], steak["crafters"] = True, []
        model = FakeModel([], {})                 # (ein nicht gelerntes Rezept stellt nichts her)
        prices = {FISH: (100, 300), MEAL: (300, 50)}
        result = farm.analyse(model, prices, [steak], None, lambda r: 50)
        route = result[FISH]["routes"][0]
        self.assertTrue(route["unlearned"])
        self.assertEqual((route["value"], route["chef"]), (285.0, 427.0))      # 285 + 142
        s = farm.summarise(result[FISH])
        # heute geht nur der Rohverkauf; die Spalten zeigen das ungelernte Rezept und sind als solches markiert
        self.assertEqual((s["best"], s["how"], s["top"]), (95, "raw", None))
        self.assertEqual((s["plain"], s["chef"], s["locked"]), (285.0, 427.0, True))
        self.assertIs(s["wish"], route)

        # daneben ein gelerntes Rezept: die Spalten zeigen das gelernte, der Wunsch bleibt das bessere ungelernte
        soup = recipe(5, ROD, 1, (FISH, 1))
        prices[ROD] = (200, 80)
        result = farm.analyse(FakeModel([soup], {}), prices, [steak, soup])
        s = farm.summarise(result[FISH])
        self.assertEqual((s["best"], s["how"], s["plain"], s["locked"]), (190.0, "craft", 190.0, False))
        self.assertEqual(s["top"]["recipe"]["id"], 5)
        self.assertEqual(s["wish"]["recipe"]["id"], 4)
        # bringt das ungelernte Rezept weniger als der Rohverkauf, gibt es keinen Wunsch
        prices[MEAL] = (90, 50)
        s = farm.summarise(farm.analyse(model, prices, [steak])[FISH])
        self.assertEqual((s["best"], s["wish"]), (95, None))

    def test_unlisted_raw_material_and_no_output_price(self):
        cook = recipe(2, MEAL, 1, (FISH, 1))
        model = FakeModel([cook], {FISH: 9})
        result = farm.analyse(model, {}, [cook])
        self.assertEqual(result[FISH]["raw"], None)
        self.assertEqual(result[FISH]["routes"], [])
        self.assertEqual(farm.best_value(result[FISH]), 9)


class Fishing(unittest.TestCase):
    """Wert eines Fangs je Gebiet. Dieselben Zahlen wie in tests\\test_calc.lua, Abschnitt 20."""
    WORTH = {FISH: 100, MEAL: 400}       # ROD hat keinen bekannten Wert

    def worth(self, item):
        return self.WORTH.get(item)

    def test_value_per_catch_and_shares(self):
        rec = {"n": 40, "q": 0, "items": {FISH: 30, MEAL: 10, ROD: 10}, "secs": 1800, "nt": 36}
        r = farm.fishing(rec, self.worth)
        self.assertEqual((r["catches"], r["pieces"], r["value"], r["unpriced"]), (40, 50, 7000, 10))
        # groesster Wertbeitrag zuerst: 10 x 400 vor 30 x 100, dann das Stueck ohne Wert
        self.assertEqual([(row["item"], row["count"], row["share"], row["sum"]) for row in r["rows"]],
                         [(MEAL, 10, 0.2, 4000), (FISH, 30, 0.6, 3000), (ROD, 10, 0.2, None)])
        self.assertEqual((r["per_catch"], r["base"]), (175.0, 175.0))
        self.assertEqual(r["per_hour"], 72.0)                      # 36 Faenge in 30 Minuten
        self.assertEqual(farm.with_luremaster(r, 2), 262.5)        # +50 % mit Rang 2 und Koeder

    def test_luremaster_catches_are_scaled_back(self):
        # 40 Faenge, davon 16 mit Koedermeister Rang 2 (q = 32): gerechnet wie 40 + 32/4 = 48 Faenge ohne Bonus
        rec = {"n": 40, "q": 32, "items": {FISH: 48}}
        r = farm.fishing(rec, self.worth)
        self.assertEqual((r["per_catch"], r["base"]), (120.0, 100.0))
        self.assertEqual(farm.with_luremaster(r, 1), 125.0)
        self.assertIsNone(r["per_hour"])

    def test_too_little_time_and_no_catches(self):
        r = farm.fishing({"n": 4, "items": {FISH: 4}, "secs": 200, "nt": 4}, self.worth)
        self.assertIsNone(r["per_hour"])                           # weniger als fuenf Minuten gemessen
        r = farm.fishing({"n": 0, "items": {}}, self.worth)
        self.assertEqual((r["pieces"], r["per_catch"], r["base"], r["rows"]), (0, None, None, []))
        self.assertIsNone(farm.with_luremaster(r, 2))

    def test_merge(self):
        a = {"n": 10, "q": 4, "lure": 5, "secs": 600, "nt": 9, "items": {FISH: 12}}
        b = {"n": 30, "items": {FISH: 18, MEAL: 10}}
        self.assertEqual(farm.merge_catches([a, b]),
                         {"n": 40, "q": 4, "lure": 5, "secs": 600, "nt": 9, "items": {FISH: 30, MEAL: 10}})


class FishingReport(unittest.TestCase):
    def test_report_from_database(self):
        con = sqlite3.connect(":memory:")
        con.executescript(imp.SCHEMA)
        data = {
            "snapshots": {1: {"v": 1, "t": 1000, "realm": "R", "faction": "Horde", "complete": True,
                              "data": f"{FISH}:100:300;{MEAL}:400:250"}},
            "itemCache": {"key": "1|deDE", "items": {FISH: {"n": "Fisch", "s": 20}, MEAL: {"n": "Gericht", "s": 30},
                                                     ROD: {"n": "Alter Stiefel", "s": 7}}},
            "chars": {"P1": {"name": "Tester", "realm": "R", "faction": "Horde", "seen": 1}},
            "recipes": {"P1": {185: {"name": "Kochkunst", "scanned": 1, "list": {
                1: {"id": 2, "name": "Kochen", "out": MEAL, "yield": 1,
                    "reagents": {1: {"ids": {1: FISH}, "qty": 1}}}}}}},
            "fishing": {"v": 1, "zones": {
                "Tanaris|Pier": {"zone": "Tanaris", "sub": "Pier", "n": 40, "q": 0, "secs": 1800, "nt": 36,
                                 "last": 900, "items": {FISH: 30, ROD: 10}},
                "Feralas|": {"zone": "Feralas", "sub": "", "n": 10, "items": {ROD: 10}}}},
        }
        imp.import_data(con, data, now=2000)
        self.assertEqual(farm.load_fishing(con)["Tanaris|Pier"]["items"], {FISH: 30, ROD: 10})
        lines = []
        farm.fishing_report(con, out=lines.append, lure=2)
        text = "\n".join(lines)
        # ein Fisch ist gekocht 4s * 0,95 = 3s 80c wert, der Stiefel 7c: 30 * 380 + 10 * 7 = 11470 -> 286,75 je Fang
        self.assertIn("Tanaris - Pier: 40 Fänge, 40 Stück, je Fang 2s 87c (mit Ködermeister Rang 2 und Köder 4s 30c), "
                      "72 Fänge je Stunde = 3g 9s 69c je Stunde", text)
        self.assertIn("75%  Fisch: 30 Stück, 3s 80c je Stück", text)
        self.assertIn("Feralas: 10 Fänge, 10 Stück, je Fang 7c (mit Ködermeister Rang 2 und Köder 10c)", text)
        self.assertLess(text.index("Tanaris"), text.index("Feralas"))
        con.close()


class Cooking(unittest.TestCase):
    """Kochen und Angeln zusammen. Dieselben Zahlen wie in tests\\test_calc.lua, Abschnitt 21."""
    ZONES = {
        "Tanaris|Pier": {"zone": "Tanaris", "sub": "Pier", "n": 40, "items": {FISH: 30, ROD: 10}},
        "Feralas|": {"zone": "Feralas", "sub": "", "n": 20, "items": {FISH: 15, MEAL: 5}},
        # erst vier Stueck gezaehlt: der hohe Anteil dort ist noch unsicher und steht deshalb hinten
        "Azshara|Bucht": {"zone": "Azshara", "sub": "Bucht", "n": 4, "items": {FISH: 4}},
    }

    def test_catch_places(self):
        places = farm.catch_places(self.ZONES)
        self.assertEqual(sorted(places), sorted([FISH, ROD, MEAL]))
        self.assertEqual([(p["key"], p["count"], p["pieces"], p["share"], p["sure"]) for p in places[FISH]],
                         # gleicher Anteil: das Gebiet mit mehr Stueck zuerst; das unsichere ans Ende
                         [("Tanaris|Pier", 30, 40, 0.75, True), ("Feralas|", 15, 20, 0.75, True),
                          ("Azshara|Bucht", 4, 4, 1.0, False)])
        self.assertEqual(farm.place_text(places[FISH][0]), "Pier, Tanaris (75%)")
        self.assertEqual(farm.place_text(places[FISH][2]), "Bucht, Azshara (erst 4 Stück gezählt)")
        self.assertEqual(farm.place_text(places[MEAL][0]), "Feralas (25%)")
        self.assertEqual(farm.catch_places({}), {})
        # Eintraege mit 0 Stueck zaehlen nicht
        self.assertEqual(farm.catch_places({"X|": {"zone": "X", "items": {FISH: 0}}}), {})

    def test_main_ingredient(self):
        cook = recipe(2, MEAL, 1, (SPICE, 3), (FISH, 2))
        model = FakeModel([cook], {})
        # ohne Haendlerwissen und ohne Faenge: der hoechste Wert (3 x 50 gegen 2 x 60)
        self.assertEqual(farm.main_ingredient(model, {FISH: (60, 9), SPICE: (50, 9)}, cook), (SPICE, 3, 1))
        # was ein Haendler verkauft, ist keine gesammelte Zutat
        model.vendor_buy = {SPICE: 50}
        self.assertEqual(farm.main_ingredient(model, {FISH: (60, 9)}, cook), (FISH, 2, 1))
        # auch ohne Preis fuer den Fisch
        self.assertEqual(farm.main_ingredient(model, {}, cook), (FISH, 2, 1))
        # eine selbst gefangene Zutat hat Vorrang vor allem anderen
        model.vendor_buy = {}
        self.assertEqual(farm.main_ingredient(model, {FISH: (1, 9), SPICE: (50, 9)}, cook, {FISH: []}), (FISH, 2, 1))
        # Gleichstand: die zuerst genannte Zutat
        self.assertEqual(farm.main_ingredient(model, {}, cook), (SPICE, 3, 1))
        self.assertIsNone(farm.main_ingredient(model, {}, recipe(3, MEAL, 1)))

    def test_rows_join_recipe_prices_and_places(self):
        cook = recipe(2, MEAL, 1, (SPICE, 1), (FISH, 2))
        grill = recipe(3, ROD, 1, (ORE, 1))          # Zutat nie gefangen, kein Preis fuer das Produkt
        other = recipe(4, BAR, 1, (ORE, 2))          # kein Kochrezept
        for r, prof in ((cook, 185), (grill, 185), (other, 186)):
            r["prof_id"] = prof
        model = FakeModel([cook, grill, other], {MEAL: 150, ROD: 0}, {SPICE: 10})
        prices = {FISH: (100, 300), MEAL: (400, 50), ORE: (70, 10)}
        rows = farm.cooking_rows(model, prices, zones=self.ZONES)
        self.assertEqual([row["recipe"]["id"] for row in rows], [2, 3])
        meal = rows[0]
        # 2 Fisch (200) + 1 Gewuerz vom Haendler (10) = 210; im AH 400 * 0,95 = 380 -> +170; Haendler 150 -> -60
        self.assertEqual((meal["main"], meal["qty"], meal["others"], meal["raw_price"]), (FISH, 2, 1, 100))
        self.assertEqual((meal["cost"], meal["ah_unit"], meal["ah_profit"], meal["vendor_profit"], meal["gain"]),
                         (210, 400, 170, -60, 170))
        self.assertEqual(meal["places"][0]["key"], "Tanaris|Pier")
        rod = rows[1]
        self.assertEqual((rod["main"], rod["cost"], rod["ah_profit"], rod["vendor_profit"], rod["gain"], rod["places"]),
                         (ORE, 70, None, None, None, None))
        # Meisterkoch Rang 5: im Schnitt ein halbes Gericht mehr -> AH 380 + 190 - 210 = 360
        self.assertEqual(farm.cooking_rows(model, prices, chef=5, zones=self.ZONES)[0]["ah_profit"], 360)


class TierDrop(unittest.TestCase):
    def test_units_gone_from_earlier_price_levels(self):
        prev = [(10, 193), (11, 233), (12, 294)]
        # 143 der billigsten sind weg, jemand hat 100 Stueck fuer 9c neu eingestellt, bei 12c kamen 6 dazu
        cur = [(9, 100), (10, 50), (11, 233), (12, 300)]
        self.assertEqual(farm.tier_drop(prev, cur), 143)
        # eine ganze Preisstufe ist verschwunden
        self.assertEqual(farm.tier_drop(prev, [(11, 200), (12, 294)]), 193 + 33)
        self.assertEqual(farm.tier_drop(prev, prev), 0)

    def test_only_levels_both_lists_cover(self):
        prev = [(10, 100), (11, 100), (12, 100)]
        # die neue Liste wurde bei 11c abgeschnitten: ueber 12c laesst sich nichts sagen
        self.assertEqual(farm.tier_drop(prev, [(10, 40), (11, 100)], cur_complete=False), 60)
        self.assertEqual(farm.tier_drop(prev, [(10, 40), (11, 100)], cur_complete=True), 160)
        # die alte Liste war abgeschnitten: ihre Stufen zaehlen trotzdem alle
        self.assertEqual(farm.tier_drop(prev, [(10, 40)], prev_complete=False), 260)

    def test_no_comparison(self):
        self.assertIsNone(farm.tier_drop([], [(10, 1)]))
        self.assertIsNone(farm.tier_drop([(10, 1)], []))
        self.assertIsNone(farm.tier_drop(None, None))

    def test_between_the_last_two_scans_with_tiers(self):
        con = sqlite3.connect(":memory:")
        con.executescript(imp.SCHEMA)

        def snap(t, tiers=None):
            s = {"v": 1, "t": t, "realm": "R", "faction": "Horde", "complete": True,
                 "data": f"{ORE}:10:500;{FISH}:100:300"}
            if tiers:
                s["tiers"], s["tiersComplete"] = tiers, True
            return s

        data = {"snapshots": {1: snap(1000, f"{ORE}=10*300,11*200"), 2: snap(2000),
                              3: snap(4600, f"{ORE}=10*120,11*200+;{FISH}=100*300")}}
        imp.import_data(con, data, now=5000)
        drops, span = farm.drops_since_last(con)
        self.assertEqual(drops, {ORE: 180})     # fuer den Fisch gibt es keinen frueheren Scan mit Stufen
        self.assertEqual(span, 3600)
        con.execute("DELETE FROM scan_tier")
        con.execute("UPDATE scan SET tier_items = NULL")
        self.assertEqual(farm.drops_since_last(con), ({}, None))
        con.close()


class ReportFromDatabase(unittest.TestCase):
    def test_report(self):
        con = sqlite3.connect(":memory:")
        con.executescript(imp.SCHEMA)
        data = {
            "snapshots": {
                1: {"v": 1, "t": 1000, "realm": "R", "faction": "Horde", "complete": True,
                    "data": f"{ORE}:600:900;{BAR}:1200:40;{FISH}:100:300;{MEAL}:80:250"},
                2: {"v": 1, "t": 5000, "realm": "R", "faction": "Horde", "complete": True,
                    "data": f"{ORE}:500:1000;{BAR}:1200:40;{FISH}:100:300;{MEAL}:80:250"}},
            "itemCache": {"key": "1|deDE", "items": {ORE: {"n": "Erz", "s": 5}, BAR: {"n": "Barren", "s": 400},
                                                     FISH: {"n": "Fisch", "s": 20}, MEAL: {"n": "Gericht", "s": 30}}},
            "chars": {"P1": {"name": "Tester", "realm": "R", "faction": "Horde", "seen": 1}},
            "recipes": {"P1": {
                186: {"name": "Bergbau", "scanned": 1, "list": {
                    1: {"id": 1, "name": "Verhütten", "out": BAR, "yield": 1,
                        "reagents": {1: {"ids": {1: ORE}, "qty": 2}}}}},
                185: {"name": "Kochkunst", "scanned": 1, "list": {
                    1: {"id": 2, "name": "Kochen", "out": MEAL, "yield": 1,
                        "reagents": {1: {"ids": {1: FISH}, "qty": 1}}}}},
                164: {"name": "Schmiedekunst", "scanned": 1, "list": {
                    1: {"id": 3, "name": "Stange", "out": ROD, "yield": 1,
                        "reagents": {1: {"ids": {1: 7777}, "qty": 1}}}}}}},
        }
        imp.import_data(con, data, now=6000)
        lines = []
        farm.report(con, out=lines.append)
        text = "\n".join(lines)
        self.assertIn("Erz: roh im AH 4s 75c (1000 gelistet; in 2 Scans 4s 75c bis 5s 70c)", text)
        self.assertIn("als Barren im AH: 5s 70c  (+95c gegenüber roh; 40 gelistet - wenige Angebote, Preis unsicher)",
                      text)
        self.assertIn("-> verarbeiten lohnt sich: 5s 70c je Stück", text)
        self.assertIn("Fisch: roh im AH 95c (300 gelistet)", text)
        # ohne eingestellten Rang steht bei Kochrezepten dabei, was Meisterkoch Rang 5 braechte (76 + 38)
        self.assertIn("als Gericht im AH: 76c  (-19c gegenüber roh; 250 gelistet; "
                      "mit Meisterkoch Rang 5 im Schnitt 1s 14c)", text)
        self.assertIn("-> roh verkaufen bringt am meisten: 95c je Stück", text)
        self.assertIn("2 Rohstoffe", text)          # das Schmiederezept zaehlt ohne --alle nicht
        self.assertLess(text.index("Erz:"), text.index("Fisch:"))

        # mit eingestelltem Rang zaehlt der Bonus: 76 + 38 = 1s 14c schlaegt den Rohverkauf (95c)
        lines = []
        farm.report(con, out=lines.append, chef=5)
        text = "\n".join(lines)
        self.assertIn("Meisterkoch Rang 5 ist eingerechnet", text)
        self.assertIn("als Gericht im AH: 1s 14c  (+19c gegenüber roh; 250 gelistet; "
                      "mit Meisterkoch Rang 5 im Schnitt; ohne Bonus 76c)", text)
        self.assertIn("-> verarbeiten lohnt sich: 1s 14c je Stück", text)
        self.assertIn("als Barren im AH: 5s 70c  (+95c gegenüber roh; 40 gelistet - wenige Angebote, Preis unsicher)",
                      text)
        con.close()


if __name__ == "__main__":
    unittest.main(verbosity=1)
