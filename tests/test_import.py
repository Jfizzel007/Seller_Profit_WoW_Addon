"""Tests fuer den Importer. Aufruf aus dem Projektordner SellerProfit:
    python tests\\test_import.py
"""
import os
import sqlite3
import sys
import tempfile
import unittest
from datetime import datetime

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import sp_import as imp  # noqa: E402


def unix(text):
    return int(datetime.strptime(text, "%Y-%m-%d %H:%M").timestamp())


T1, T2, T3 = unix("2026-11-18 08:40"), unix("2026-11-18 20:10"), unix("2026-11-19 09:00")

SAVED = '''
SellerProfitDB = {
	["schema"] = 1,
	["itemCache"] = {
		["key"] = "70959|deDE",
		["items"] = {
			[2840] = {
				["s"] = 10,
				["n"] = "Kupferbarren",
			},
			[3000] = {
				["s"] = 10000,
				["n"] = "Handschuhe \\"der Tester\\"",
			},
		},
	},
	["vendorBuy"] = {
		[2880] = 25,
	},
	["chars"] = {
		["Player-1-0001"] = {
			["name"] = "Tester",
			["realm"] = "Testrealm",
			["faction"] = "Horde",
			["seen"] = %(t1)d,
		},
	},
	["inventory"] = {
		["Player-1-0001"] = {
			["bags"] = {
				[2840] = 37,
				[2770] = 12,
			},
			["bagsAt"] = %(t1)d,
			["bank"] = {
				[2840] = 100,
			},
			["bankAt"] = %(t1)d,
		},
		["Player-1-0002"] = {
			["bags"] = {
			},
			["bagsAt"] = %(t2)d,
		},
	},
	["recipes"] = {
		["Player-1-0001"] = {
			[164] = {
				["name"] = "Schmiedekunst",
				["scanned"] = %(t1)d,
				["count"] = 2,
				["list"] = {
					{
						["id"] = 9001,
						["name"] = "Kupferhandschuhe",
						["out"] = 3000,
						["yield"] = 1,
						["yieldMax"] = 1,
						["reagents"] = {
							{
								["ids"] = {
									2840, -- [1]
								},
								["qty"] = 10,
							}, -- [1]
							{
								["ids"] = {
									2880, -- [1]
									2881, -- [2]
								},
								["qty"] = 2,
							}, -- [2]
						},
					}, -- [1]
					{
						["id"] = 9002,
						["name"] = "Seltsam",
						["odd"] = true,
						["yield"] = 1,
						["reagents"] = {
						},
					}, -- [2]
				},
			},
		},
	},
	["snapshots"] = {
		{
			["v"] = 1,
			["t"] = %(t1)d,
			["market"] = "Testrealm|Horde",
			["realm"] = "Testrealm",
			["faction"] = "Horde",
			["complete"] = true,
			["items"] = 2,
			["variants"] = 3,
			["data"] = "2770:500:300;2840:600:120",
			["tiers"] = "2770=500*100,520*200;2840=600*20,650*100+",
			["tierItems"] = 2,
			["tiersComplete"] = true,
		}, -- [1]
		{
			["v"] = 1,
			["t"] = %(t2)d,
			["market"] = "Testrealm|Horde",
			["realm"] = "Testrealm",
			["faction"] = "Horde",
			["complete"] = true,
			["items"] = 1,
			["variants"] = 1,
			["data"] = "2840:650:4",
		}, -- [2]
		{
			["v"] = 2,
			["t"] = %(t3)d,
			["realm"] = "Testrealm",
			["faction"] = "Horde",
			["data"] = "neues Format",
		}, -- [3]
	},
}
''' % {"t1": T1, "t2": T2, "t3": T3}


class LuaReaderTest(unittest.TestCase):
    def test_values(self):
        d = imp.parse_lua('A = { 1, "zwei", true, false, nil, -3.5, 1e3, 0x10 }\nB = "x"')
        self.assertEqual(imp.as_list(d["A"])[:4], [1, "zwei", True, False])
        self.assertEqual(d["A"][6], -3.5)
        self.assertEqual(d["A"][7], 1000.0)
        self.assertEqual(d["A"][8], 16)
        self.assertEqual(d["B"], "x")

    def test_keys_and_nesting(self):
        d = imp.parse_lua('T = { ["a b"] = 1, [5] = { x = "y", }, name = 2, [2.0] = 3, } -- Ende')
        self.assertEqual(d["T"]["a b"], 1)
        self.assertEqual(d["T"][5]["x"], "y")
        self.assertEqual(d["T"]["name"], 2)
        self.assertEqual(d["T"][2], 3)

    def test_strings(self):
        d = imp.parse_lua(r'''S = { "a\"b", "c\\d", "e\nf", 'g', "Händler -- kein Kommentar", "\65" }''')
        self.assertEqual(imp.as_list(d["S"]), ['a"b', "c\\d", "e\nf", "g", "Händler -- kein Kommentar", "A"])

    def test_comments_and_empty(self):
        d = imp.parse_lua("-- Kopf\nE = {\n}\nL = {\n\t7, -- [1]\n\t8, -- [2]\n}\n")
        self.assertEqual(d["E"], {})
        self.assertEqual(imp.as_list(d["L"]), [7, 8])

    def test_errors(self):
        for bad in ('X = {', 'X = "offen', 'X 1', 'X = @'):
            with self.assertRaises(imp.LuaError):
                imp.parse_lua(bad)

    def test_snapshot_text(self):
        self.assertEqual(imp.decode_snapshot("2770:500:300;2840:600:120"), [(2770, 500, 300), (2840, 600, 120)])
        self.assertEqual(imp.decode_snapshot(""), [])
        with self.assertRaises(ValueError):
            imp.decode_snapshot("2770:500")

    def test_tier_text(self):
        self.assertEqual(imp.decode_tiers("2770=500*100,520*200;2840=600*20+"),
                         {2770: ([(500, 100), (520, 200)], True), 2840: ([(600, 20)], False)})
        self.assertEqual(imp.decode_tiers(None), {})
        self.assertEqual(imp.decode_tiers(""), {})
        for bad in ("2770", "2770=500", "2770=500*x"):
            with self.assertRaises(ValueError):
                imp.decode_tiers(bad)


OLD_SCHEMA_V1 = """
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE market (market_id INTEGER PRIMARY KEY, realm TEXT NOT NULL, faction TEXT NOT NULL, UNIQUE (realm, faction));
CREATE TABLE scan (
    scan_id INTEGER PRIMARY KEY, market_id INTEGER NOT NULL REFERENCES market, scanned_at INTEGER NOT NULL,
    day TEXT NOT NULL, complete INTEGER NOT NULL, item_count INTEGER, variant_count INTEGER,
    format INTEGER NOT NULL, imported_at INTEGER NOT NULL, UNIQUE (market_id, scanned_at));
CREATE TABLE scan_price (
    scan_id INTEGER NOT NULL REFERENCES scan, item_id INTEGER NOT NULL, min_price INTEGER NOT NULL,
    quantity INTEGER NOT NULL, PRIMARY KEY (scan_id, item_id)) WITHOUT ROWID;
INSERT INTO meta VALUES ('schema_version', '1');
INSERT INTO market VALUES (1, 'Testrealm', 'Horde');
INSERT INTO scan VALUES (1, 1, 1000, '2026-11-17', 1, 1, 1, 1, 2000);
INSERT INTO scan_price VALUES (1, 2840, 590, 77);
"""


class MigrationTest(unittest.TestCase):
    def test_version_1_database_is_upgraded(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "alt.db")
            old = sqlite3.connect(path)
            old.executescript(OLD_SCHEMA_V1)
            old.commit()
            old.close()

            con = imp.open_db(path)
            self.assertEqual(con.execute("SELECT value FROM meta WHERE key = 'schema_version'").fetchone()[0],
                             str(imp.SCHEMA_VERSION))
            self.assertEqual(con.execute("SELECT min_price, quantity, tier_state FROM scan_price").fetchone(),
                             (590, 77, None))
            self.assertEqual(con.execute("SELECT item_count, tier_items, tiers_complete FROM scan").fetchone(),
                             (1, None, None))
            # die alte Datenbank nimmt danach neue Scans mit Preisstufen auf
            with con:
                s = imp.import_data(con, imp.parse_lua(SAVED)["SellerProfitDB"])
            self.assertEqual(s["new_scans"], 2)
            self.assertEqual(con.execute("SELECT COUNT(*) FROM scan").fetchone()[0], 3)
            self.assertEqual(con.execute("SELECT COUNT(*) FROM scan_tier").fetchone()[0], 4)
            con.close()
            imp.open_db(path).close()  # ein zweites Oeffnen aendert nichts mehr


class ImportTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "sub", "test.db")
        self.con = imp.open_db(self.path)
        self.data = imp.parse_lua(SAVED)["SellerProfitDB"]

    def tearDown(self):
        self.con.close()
        self.dir.cleanup()

    def one(self, sql, *args):
        return self.con.execute(sql, args).fetchone()

    def test_import_and_repeat(self):
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["new_scans"], 2)
        self.assertEqual(s["known_scans"], 0)
        self.assertEqual(s["prices"], 3)
        self.assertEqual(len(s["skipped"]), 1)  # das unbekannte Format
        self.assertIn("unbekanntes Format", s["skipped"][0])
        self.assertEqual(s["warnings"], [])
        self.assertEqual(self.one("SELECT COUNT(*) FROM scan")[0], 2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM scan_price")[0], 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM market")[0], 1)

        # dieselbe Datei noch einmal: nichts doppelt
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["new_scans"], 0)
        self.assertEqual(s["known_scans"], 2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM scan")[0], 2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM scan_price")[0], 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM recipe_reagent")[0], 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM character_recipe")[0], 2)

    def test_missing_realm_name_is_repaired_when_unambiguous(self):
        # beobachtet am 21.11.2026: der Client lieferte einen leeren Realm-Namen
        self.data["snapshots"][2]["realm"] = ""
        self.data["snapshots"][2]["market"] = "|Horde"
        self.data["chars"]["Player-1-0002"] = {"name": "Zweiter", "realm": "", "faction": "Horde", "seen": T2}
        self.data["chars"]["Player-9-0001"] = {"name": "Fremd", "realm": "", "faction": "Horde", "seen": T2}
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["new_scans"], 2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM market")[0], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM scan JOIN market USING (market_id) WHERE realm = 'Testrealm'")[0], 2)
        self.assertEqual(self.one("SELECT realm FROM character WHERE char_guid = 'Player-1-0002'")[0], "Testrealm")
        # andere Realm-Kennung in der GUID: nichts raten
        self.assertEqual(self.one("SELECT realm FROM character WHERE char_guid = 'Player-9-0001'")[0], "")
        self.assertEqual(len([w for w in s["warnings"] if "Realm-Name fehlte" in w]), 2)

    def test_missing_realm_name_stays_skipped_when_ambiguous(self):
        self.data["snapshots"][2]["realm"] = ""
        self.data["chars"]["Player-2-0001"] = {"name": "Anderswo", "realm": "Zweitrealm", "faction": "Horde", "seen": T2}
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["new_scans"], 1)
        self.assertTrue(any("Markt fehlt" in x for x in s["skipped"]))

    def test_daily_aggregate(self):
        with self.con:
            imp.import_data(self.con, self.data)
        bar = self.one("SELECT listed_scans, day_scans, price_min, price_max, price_avg, price_last, qty_min, "
                       "qty_max, qty_last FROM daily_price WHERE item_id = 2840 AND day = '2026-11-18'")
        self.assertEqual(bar, (2, 2, 600, 650, 625, 650, 4, 120, 4))
        # Erz war nur im ersten der zwei Scans gelistet
        ore = self.one("SELECT listed_scans, day_scans, price_last, qty_last FROM daily_price WHERE item_id = 2770")
        self.assertEqual(ore, (1, 2, 500, 300))
        self.assertEqual(self.one("SELECT COUNT(*) FROM daily_price")[0], 2)

    def test_price_tiers(self):
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["tier_items"], 2)
        first, second = [r[0] for r in self.con.execute("SELECT scan_id FROM scan ORDER BY scanned_at")]
        self.assertEqual(self.one("SELECT tier_items, tiers_complete FROM scan WHERE scan_id = ?", first), (2, 1))
        self.assertEqual(self.one("SELECT tier_items, tiers_complete FROM scan WHERE scan_id = ?", second),
                         (None, None))
        rows = self.con.execute("SELECT item_id, unit_price, quantity FROM scan_tier WHERE scan_id = ? "
                                "ORDER BY item_id, unit_price", (first,)).fetchall()
        self.assertEqual(rows, [(2770, 500, 100), (2770, 520, 200), (2840, 600, 20), (2840, 650, 100)])
        # tier_state: 1 = alle Angebote gelesen, 0 = nur ein Teil, NULL = keine Stufen
        self.assertEqual(self.one("SELECT tier_state FROM scan_price WHERE scan_id = ? AND item_id = 2770", first)[0], 1)
        self.assertEqual(self.one("SELECT tier_state FROM scan_price WHERE scan_id = ? AND item_id = 2840", first)[0], 0)
        self.assertEqual(self.one("SELECT tier_state FROM scan_price WHERE scan_id = ?", second)[0], None)
        with self.con:
            imp.import_data(self.con, self.data)
        self.assertEqual(self.one("SELECT COUNT(*) FROM scan_tier")[0], 4)

    def test_unlearned_recipes(self):
        # das Berufsfenster fuehrt ein Rezept auf, das der Charakter noch nicht gelernt hat
        self.data["recipes"]["Player-1-0001"][164]["list"][3] = {
            "id": 9003, "name": "Bronzehandschuhe", "out": 3001, "yield": 1, "unlearned": True,
            "source": "Lehrer", "reagents": {1: {"ids": {1: 2841}, "qty": 6}}}
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["recipes"], 3)
        rows = self.con.execute("SELECT recipe_id, learned FROM character_recipe ORDER BY recipe_id").fetchall()
        self.assertEqual(rows, [(9001, 1), (9002, 1), (9003, 0)])
        self.assertEqual(self.one("SELECT name, source FROM recipe WHERE recipe_id = 9003"),
                         ("Bronzehandschuhe", "Lehrer"))
        self.assertEqual(self.one("SELECT source FROM recipe WHERE recipe_id = 9001")[0], None)

        # spaeter gelernt: der Eintrag wird ersetzt, die Herkunft bleibt als Notiz stehen
        learned = self.data["recipes"]["Player-1-0001"][164]["list"][3]
        del learned["unlearned"], learned["source"]
        with self.con:
            imp.import_data(self.con, self.data)
        self.assertEqual(self.one("SELECT learned FROM character_recipe WHERE recipe_id = 9003")[0], 1)
        self.assertEqual(self.one("SELECT source FROM recipe WHERE recipe_id = 9003")[0], "Lehrer")

    def test_ledger(self):
        self.data["ledger"] = {
            1: {"id": 1, "t": T1, "k": "buy", "i": 2770, "q": 30, "c": 16000, "ch": "Player-1-0001"},
            2: {"id": 2, "t": T2, "k": "sale", "n": "Kupferhandschuhe", "q": 2, "c": 20000, "f": 1000,
                "ch": "Player-1-0001"},
            3: {"id": 3, "t": T2, "k": "vendor", "i": 3000, "q": 1, "c": 10000, "ch": "Player-1-0001"},
            4: {"id": 4, "t": T2, "k": "tausch", "i": 1, "q": 1, "c": 1, "ch": "Player-1-0001"},
        }
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["trades"], 3)
        self.assertTrue(any("Kontobuch-Eintrag 4" in line for line in s["skipped"]))
        rows = self.con.execute(
            "SELECT kind, item_id, item_name, quantity, unit_price, total, fee, evidence, char_guid, source_id "
            "FROM trade ORDER BY source_id").fetchall()
        self.assertEqual(rows, [
            ("buy", 2770, None, 30, 533, 16000, 0, "confirmed", "Player-1-0001", 1),
            # beim AH-Verkauf ist unit_price der Erloes je Stueck nach Gebuehr; 0 = nur der Name ist bekannt
            ("sale", 0, "Kupferhandschuhe", 2, 9500, 20000, 1000, "confirmed", "Player-1-0001", 2),
            ("vendor_sale", 3000, None, 1, 10000, 10000, 0, "confirmed", "Player-1-0001", 3),
        ])
        self.assertEqual(self.one("SELECT realm, faction FROM trade JOIN market USING (market_id) LIMIT 1"),
                         ("Testrealm", "Horde"))

        # noch einmal einlesen: nichts doppelt; ein neuer Eintrag mit gleicher Nummer, aber anderem Zeitpunkt
        # (das Addon hat neu angefangen) wird aufgenommen
        self.data["ledger"][5] = {"id": 1, "t": T3, "k": "buy", "i": 2770, "q": 5, "c": 2500,
                                  "ch": "Player-1-0001"}
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["trades"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM trade")[0], 4)

    def test_inventory(self):
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["inventory"], 3)
        rows = self.con.execute("SELECT char_guid, place, item_id, quantity FROM inventory "
                                "ORDER BY char_guid, place, item_id").fetchall()
        self.assertEqual(rows, [("Player-1-0001", "bags", 2770, 12), ("Player-1-0001", "bags", 2840, 37),
                                ("Player-1-0001", "bank", 2840, 100)])
        self.assertEqual(self.one("SELECT COUNT(*) FROM character")[0], 2)  # auch der Charakter ohne Rezepte

        # neuer Stand der Taschen ersetzt den alten; die Bank wurde nicht neu gelesen und bleibt
        changed = imp.parse_lua(SAVED)["SellerProfitDB"]
        changed["inventory"]["Player-1-0001"] = {"bags": {2840: 5}, "bagsAt": T2}
        with self.con:
            imp.import_data(self.con, changed)
        rows = self.con.execute("SELECT place, item_id, quantity, updated_at FROM inventory "
                                "WHERE char_guid = 'Player-1-0001' ORDER BY place, item_id").fetchall()
        self.assertEqual(rows, [("bags", 2840, 5, T2), ("bank", 2840, 100, T1)])

    def test_later_scan_updates_day(self):
        first = dict(self.data)
        first["snapshots"] = {1: self.data["snapshots"][1]}
        with self.con:
            imp.import_data(self.con, first)
        self.assertEqual(self.one("SELECT day_scans, price_max FROM daily_price WHERE item_id = 2840"), (1, 600))
        with self.con:
            imp.import_data(self.con, self.data)
        self.assertEqual(self.one("SELECT day_scans, price_max FROM daily_price WHERE item_id = 2840"), (2, 650))

    def test_master_data(self):
        with self.con:
            imp.import_data(self.con, self.data)
        self.assertEqual(self.one("SELECT name, vendor_sell, game_build FROM item WHERE item_id = 3000"),
                         ('Handschuhe "der Tester"', 10000, "70959|deDE"))
        self.assertEqual(self.one("SELECT unit_price FROM vendor_buy WHERE item_id = 2880")[0], 25)
        self.assertEqual(self.one("SELECT name, realm, faction FROM character"), ("Tester", "Testrealm", "Horde"))
        self.assertEqual(self.one("SELECT name, profession, profession_id, output_item_id, yield_min, odd "
                                  "FROM recipe WHERE recipe_id = 9001"),
                         ("Kupferhandschuhe", "Schmiedekunst", 164, 3000, 1, 0))
        self.assertEqual(self.one("SELECT output_item_id, odd FROM recipe WHERE recipe_id = 9002"), (None, 1))
        rows = self.con.execute("SELECT slot, alt, item_id, quantity FROM recipe_reagent WHERE recipe_id = 9001 "
                                "ORDER BY slot, alt").fetchall()
        self.assertEqual(rows, [(1, 1, 2840, 10), (2, 1, 2880, 2), (2, 2, 2881, 2)])

    def test_character_recipes_are_replaced(self):
        with self.con:
            imp.import_data(self.con, self.data)
        changed = imp.parse_lua(SAVED)["SellerProfitDB"]
        del changed["recipes"]["Player-1-0001"][164]["list"][2]
        with self.con:
            imp.import_data(self.con, changed)
        self.assertEqual(self.one("SELECT COUNT(*) FROM character_recipe")[0], 1)

    def test_count_mismatch_is_reported(self):
        self.data["snapshots"][1]["items"] = 5
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(len(s["warnings"]), 1)
        self.assertIn("5 erwartet", s["warnings"][0])

    def test_broken_scan_is_skipped_and_error_rolls_back(self):
        self.data["snapshots"][2]["data"] = "kaputt"
        with self.con:
            s = imp.import_data(self.con, self.data)
        self.assertEqual(s["new_scans"], 1)
        self.assertEqual(len(s["skipped"]), 2)

        # ein Fehler mitten im Import laesst die Datenbank unveraendert
        other = imp.open_db(os.path.join(self.dir.name, "rollback.db"))
        bad = imp.parse_lua(SAVED)["SellerProfitDB"]
        bad["recipes"]["Player-1-0001"][164]["list"][1]["reagents"][1]["ids"][1] = "kein Gegenstand"
        with self.assertRaises(ValueError):
            with other:
                imp.import_data(other, bad)
        self.assertEqual(other.execute("SELECT COUNT(*) FROM scan").fetchone()[0], 0)
        other.close()

    def test_status_and_schema_version(self):
        self.assertEqual(imp.status_lines(self.con, self.path), ["Die Datenbank enthält noch keine Scans."])
        with self.con:
            imp.import_data(self.con, self.data)
        text = "\n".join(imp.status_lines(self.con, self.path))
        self.assertIn("Scans: 2 an 1 Tagen", text)
        self.assertIn("Testrealm / Horde: 2 Scans", text)
        self.con.execute("UPDATE meta SET value = '99' WHERE key = 'schema_version'")
        self.con.commit()
        with self.assertRaises(SystemExit):
            imp.open_db(self.path)

    def test_fishing_zones_are_replaced_but_never_shrink(self):
        zone = {"zone": "Tanaris", "sub": "Dampfdruckpier", "map": 71, "n": 40, "q": 12, "lure": 30, "secs": 1800,
                "nt": 38, "first": 100, "last": 900, "items": {13754: 25, 13893: 4, 4603: 20}}
        self.data["fishing"] = {"v": 1, "zones": {"Tanaris|Dampfdruckpier": zone}}
        with self.con:
            s = imp.import_data(self.con, self.data, now=1000)
        self.assertEqual(s["fishing_zones"], 1)
        self.assertEqual(self.one("SELECT zone, subzone, map_id, catches, bonus_q, lure_catches, seconds, "
                                  "timed_catches FROM fishing_zone"),
                         ("Tanaris", "Dampfdruckpier", 71, 40, 12, 30, 1800, 38))
        self.assertEqual(self.con.execute("SELECT item_id, quantity FROM fishing_item ORDER BY item_id").fetchall(),
                         [(4603, 20), (13754, 25), (13893, 4)])
        self.assertIn("Angeln: 40 Fänge in 1 Gebieten", "\n".join(imp.status_lines(self.con, self.path)))

        # mehr Fänge: der Stand wird ersetzt (auch ein Gegenstand, der nicht mehr vorkommt, verschwindet)
        zone.update(n=55, items={13754: 40, 13893: 6})
        with self.con:
            imp.import_data(self.con, self.data, now=2000)
        self.assertEqual(self.one("SELECT catches FROM fishing_zone")[0], 55)
        self.assertEqual(self.one("SELECT COUNT(*) FROM fishing_item")[0], 2)

        # weniger Fänge (das Addon wurde zurückgesetzt): der gespeicherte Stand bleibt, mit Hinweis
        zone.update(n=3, items={13754: 3})
        with self.con:
            s = imp.import_data(self.con, self.data, now=3000)
        self.assertEqual(s["fishing_zones"], 0)
        self.assertTrue(any("Angeln, Tanaris" in w for w in s["warnings"]))
        self.assertEqual(self.one("SELECT catches FROM fishing_zone")[0], 55)
        self.assertEqual(self.one("SELECT quantity FROM fishing_item WHERE item_id = 13754")[0], 40)

    def test_trade_evidence_is_restricted(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.con.execute("INSERT INTO trade (item_id, happened_at, quantity, unit_price, kind, evidence) "
                             "VALUES (1, 1, 1, 1, 'sale', 'vermutet')")


if __name__ == "__main__":
    unittest.main(verbosity=1)
