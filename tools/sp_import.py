"""SellerProfit-Importer: uebertraegt die vom Addon gespeicherten Daten in eine SQLite-Datenbank.

Aufruf aus dem Projektordner SellerProfit:
    python tools\\sp_import.py            neue Scans importieren
    python tools\\sp_import.py --status   nur zeigen, was in der Datenbank ist

Liest die Spieldatei nur. Benoetigt Python 3 ohne Zusatzpakete. Spezifikation: docs\\DATENBANK.md
"""
import argparse
import glob
import os
import re
import sqlite3
import sys
import time
from datetime import datetime

# 2: Preisstufen (scan.tier_items, scan.tiers_complete, scan_price.tier_state)   3: Bestand (Tabelle inventory)
# 4: noch nicht gelernte Rezepte (character_recipe.learned, recipe.source)
# 5: eigene Käufe und Verkäufe (trade.total, fee, char_guid, item_name, source_id)
# 6: Angelfänge (fishing_zone, fishing_item)
SCHEMA_VERSION = 6
SNAPSHOT_FORMAT = 1
DEFAULT_SOURCE = r"C:\Program Files (x86)\World of Warcraft\_forever_\WTF\Account\*\SavedVariables\SellerProfit.lua"
PROJECT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DB = os.path.join(PROJECT_DIR, "data", "sellerprofit.db")


# ---------------------------------------------------------------------------
# Lua-Tabellen lesen (das Format, in dem der Client SavedVariables schreibt)
# ---------------------------------------------------------------------------
class LuaError(ValueError):
    pass


_SKIP = re.compile(r"(?:\s+|--[^\n]*)*")
_NUMBER = re.compile(r"-?(?:0[xX][0-9a-fA-F]+|\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)")
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_DQ = re.compile(r'"((?:[^"\\]|\\.)*)"', re.S)
_SQ = re.compile(r"'((?:[^'\\]|\\.)*)'", re.S)
_ESCAPE = re.compile(r"\\(\d{1,3}|.)", re.S)
_SIMPLE = {"n": "\n", "r": "\r", "t": "\t", "a": "\a", "b": "\b", "f": "\f", "v": "\v", "\n": "\n"}


def _unescape(text):
    if "\\" not in text:
        return text

    def repl(m):
        c = m.group(1)
        if c.isdigit():
            return chr(int(c))
        return _SIMPLE.get(c, c)

    return _ESCAPE.sub(repl, text)


class LuaReader:
    """Liest 'Name = Wert'-Zuweisungen; Tabellen werden zu dicts (Listen: Schluessel 1..n)."""

    def __init__(self, text):
        self.s = text
        self.i = 0

    def _skip(self):
        self.i = _SKIP.match(self.s, self.i).end()

    def _fail(self, what):
        line = self.s.count("\n", 0, self.i) + 1
        raise LuaError(f"Zeile {line}: {what}")

    def assignments(self):
        out = {}
        while True:
            self._skip()
            if self.i >= len(self.s):
                return out
            m = _NAME.match(self.s, self.i)
            if not m:
                self._fail("Name erwartet")
            self.i = m.end()
            self._skip()
            if self.s[self.i:self.i + 1] != "=":
                self._fail("'=' erwartet")
            self.i += 1
            out[m.group()] = self.value()

    def value(self):
        self._skip()
        s, i = self.s, self.i
        if i >= len(s):
            self._fail("Wert erwartet, Datei zu Ende")
        c = s[i]
        if c == "{":
            return self._table()
        if c == '"' or c == "'":
            m = (_DQ if c == '"' else _SQ).match(s, i)
            if not m:
                self._fail("Zeichenkette nicht abgeschlossen")
            self.i = m.end()
            return _unescape(m.group(1))
        m = _NUMBER.match(s, i)
        if m:
            self.i = m.end()
            t = m.group()
            if t.lower().startswith(("0x", "-0x")):
                return int(t, 16)
            return float(t) if any(ch in t for ch in ".eE") else int(t)
        m = _NAME.match(s, i)
        if m and m.group() in ("true", "false", "nil"):
            self.i = m.end()
            return {"true": True, "false": False, "nil": None}[m.group()]
        self._fail(f"unerwartetes Zeichen {c!r}")

    def _table(self):
        s = self.s
        self.i += 1
        out, index = {}, 0
        while True:
            self._skip()
            if self.i >= len(s):
                self._fail("Tabelle nicht abgeschlossen")
            c = s[self.i]
            if c == "}":
                self.i += 1
                return out
            if c == "[":
                self.i += 1
                key = self.value()
                self._skip()
                if s[self.i:self.i + 1] != "]":
                    self._fail("']' erwartet")
                self.i += 1
                self._skip()
                if s[self.i:self.i + 1] != "=":
                    self._fail("'=' erwartet")
                self.i += 1
                if isinstance(key, float) and key.is_integer():
                    key = int(key)
                out[key] = self.value()
            else:
                m = _NAME.match(s, self.i)
                named = False
                if m and m.group() not in ("true", "false", "nil"):
                    j = _SKIP.match(s, m.end()).end()
                    if s[j:j + 1] == "=" and s[j:j + 2] != "==":
                        self.i = j + 1
                        out[m.group()] = self.value()
                        named = True
                if not named:
                    index += 1
                    out[index] = self.value()
            self._skip()
            if s[self.i:self.i + 1] in (",", ";"):
                self.i += 1


def parse_lua(text):
    return LuaReader(text).assignments()


def as_list(table):
    """Lua-Liste (Schluessel 1..n) als Python-Liste."""
    out = []
    if isinstance(table, dict):
        i = 1
        while i in table:
            out.append(table[i])
            i += 1
    return out


def decode_snapshot(data):
    """'itemID:Preis:Menge;...' -> [(itemID, Preis, Menge), ...]"""
    rows = []
    for part in (data or "").split(";"):
        if not part:
            continue
        a, b, c = part.split(":")
        rows.append((int(a), int(b), int(c)))
    return rows


def decode_tiers(text):
    """'itemID=Preis*Menge,Preis*Menge+;...' -> { itemID: ([(Preis, Menge), ...], vollstaendig) }

    Ein '+' am Ende eines Gegenstands heisst: es gab weitere Angebote, die nicht gelesen wurden."""
    out = {}
    for part in (text or "").split(";"):
        if not part:
            continue
        item, steps = part.split("=")
        complete = not steps.endswith("+")
        tiers = []
        for step in steps.rstrip("+").split(","):
            price, qty = step.split("*")
            tiers.append((int(price), int(qty)))
        out[int(item)] = (tiers, complete)
    return out


# ---------------------------------------------------------------------------
# Datenbank
# ---------------------------------------------------------------------------
SCHEMA = """
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS market (
    market_id INTEGER PRIMARY KEY, realm TEXT NOT NULL, faction TEXT NOT NULL, UNIQUE (realm, faction));
CREATE TABLE IF NOT EXISTS item (
    item_id INTEGER PRIMARY KEY, name TEXT, vendor_sell INTEGER, game_build TEXT, updated_at INTEGER);
CREATE TABLE IF NOT EXISTS scan (
    scan_id INTEGER PRIMARY KEY, market_id INTEGER NOT NULL REFERENCES market, scanned_at INTEGER NOT NULL,
    day TEXT NOT NULL, complete INTEGER NOT NULL, item_count INTEGER, variant_count INTEGER,
    format INTEGER NOT NULL, imported_at INTEGER NOT NULL, tier_items INTEGER, tiers_complete INTEGER,
    UNIQUE (market_id, scanned_at));
CREATE TABLE IF NOT EXISTS scan_price (
    scan_id INTEGER NOT NULL REFERENCES scan, item_id INTEGER NOT NULL, min_price INTEGER NOT NULL,
    quantity INTEGER NOT NULL, tier_state INTEGER, PRIMARY KEY (scan_id, item_id)) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS scan_price_item ON scan_price (item_id, scan_id);
CREATE TABLE IF NOT EXISTS scan_tier (
    scan_id INTEGER NOT NULL REFERENCES scan, item_id INTEGER NOT NULL, unit_price INTEGER NOT NULL,
    quantity INTEGER NOT NULL, PRIMARY KEY (scan_id, item_id, unit_price)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS daily_price (
    market_id INTEGER NOT NULL REFERENCES market, item_id INTEGER NOT NULL, day TEXT NOT NULL,
    listed_scans INTEGER NOT NULL, day_scans INTEGER NOT NULL,
    price_min INTEGER NOT NULL, price_max INTEGER NOT NULL, price_avg INTEGER NOT NULL, price_last INTEGER NOT NULL,
    qty_min INTEGER NOT NULL, qty_max INTEGER NOT NULL, qty_last INTEGER NOT NULL,
    PRIMARY KEY (market_id, item_id, day)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS character (
    char_guid TEXT PRIMARY KEY, name TEXT, realm TEXT, faction TEXT, last_seen INTEGER);
CREATE TABLE IF NOT EXISTS recipe (
    recipe_id INTEGER PRIMARY KEY, name TEXT, profession_id INTEGER, profession TEXT, output_item_id INTEGER,
    yield_min INTEGER, yield_max INTEGER, odd INTEGER NOT NULL DEFAULT 0, source TEXT);
CREATE TABLE IF NOT EXISTS recipe_reagent (
    recipe_id INTEGER NOT NULL REFERENCES recipe, slot INTEGER NOT NULL, alt INTEGER NOT NULL,
    item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, PRIMARY KEY (recipe_id, slot, alt)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS character_recipe (
    char_guid TEXT NOT NULL REFERENCES character, recipe_id INTEGER NOT NULL REFERENCES recipe,
    scanned_at INTEGER, learned INTEGER NOT NULL DEFAULT 1, PRIMARY KEY (char_guid, recipe_id)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS inventory (
    char_guid TEXT NOT NULL REFERENCES character, place TEXT NOT NULL CHECK (place IN ('bags', 'bank')),
    item_id INTEGER NOT NULL, quantity INTEGER NOT NULL, updated_at INTEGER,
    PRIMARY KEY (char_guid, place, item_id)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS vendor_buy (item_id INTEGER PRIMARY KEY, unit_price INTEGER NOT NULL, updated_at INTEGER);
CREATE TABLE IF NOT EXISTS trade (
    trade_id INTEGER PRIMARY KEY, market_id INTEGER REFERENCES market, item_id INTEGER NOT NULL,
    happened_at INTEGER NOT NULL, quantity INTEGER NOT NULL, unit_price INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('buy', 'sale', 'vendor_sale')),
    evidence TEXT NOT NULL CHECK (evidence IN ('confirmed', 'observed', 'estimated')), note TEXT,
    total INTEGER, fee INTEGER, char_guid TEXT, item_name TEXT, source_id INTEGER);
CREATE TABLE IF NOT EXISTS fishing_zone (
    zone_key TEXT PRIMARY KEY, zone TEXT, subzone TEXT, map_id INTEGER, catches INTEGER NOT NULL,
    bonus_q INTEGER NOT NULL DEFAULT 0, lure_catches INTEGER NOT NULL DEFAULT 0, seconds INTEGER NOT NULL DEFAULT 0,
    timed_catches INTEGER NOT NULL DEFAULT 0, first_at INTEGER, last_at INTEGER, updated_at INTEGER);
CREATE TABLE IF NOT EXISTS fishing_item (
    zone_key TEXT NOT NULL REFERENCES fishing_zone, item_id INTEGER NOT NULL, quantity INTEGER NOT NULL,
    PRIMARY KEY (zone_key, item_id)) WITHOUT ROWID;
"""

# Indizes auf Spalten, die erst eine Umstellung anlegt: nach _migrate ausführen
INDEXES = """
CREATE UNIQUE INDEX IF NOT EXISTS trade_source ON trade (source_id, happened_at) WHERE source_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS trade_item ON trade (item_id, happened_at);
"""


def _columns(con, table):
    return {row[1] for row in con.execute(f"PRAGMA table_info({table})")}


def _migrate(con, version):
    """Eine aeltere Datenbank auf den aktuellen Stand bringen. Rueckgabe: neue Version."""
    if version == 1:
        # 1 -> 2: Preisstufen. tier_state: NULL = keine Stufen, 1 = vollstaendig, 0 = nur ein Teil gelesen
        if "tier_items" not in _columns(con, "scan"):
            con.execute("ALTER TABLE scan ADD COLUMN tier_items INTEGER")
            con.execute("ALTER TABLE scan ADD COLUMN tiers_complete INTEGER")
        if "tier_state" not in _columns(con, "scan_price"):
            con.execute("ALTER TABLE scan_price ADD COLUMN tier_state INTEGER")
        version = 2
    if version == 2:
        version = 3  # 2 -> 3: die Tabelle inventory legt das Schema oben selbst an
    if version == 3:
        # 3 -> 4: Rezepte, die ein Charakter noch nicht gelernt hat (learned = 0), und woher man sie bekommt
        if "learned" not in _columns(con, "character_recipe"):
            con.execute("ALTER TABLE character_recipe ADD COLUMN learned INTEGER NOT NULL DEFAULT 1")
        if "source" not in _columns(con, "recipe"):
            con.execute("ALTER TABLE recipe ADD COLUMN source TEXT")
        version = 4
    if version == 4:
        # 4 -> 5: eigene Käufe und Verkäufe aus dem Kontobuch des Addons. total: bezahlt bzw. erlöst (beim
        # AH-Verkauf vor Gebühr); fee: AH-Gebühr; source_id: laufende Nummer des Eintrags im Addon
        have = _columns(con, "trade")
        for column, kind in (("total", "INTEGER"), ("fee", "INTEGER"), ("char_guid", "TEXT"),
                             ("item_name", "TEXT"), ("source_id", "INTEGER")):
            if column not in have:
                con.execute(f"ALTER TABLE trade ADD COLUMN {column} {kind}")
        version = 5
    if version == 5:
        version = 6  # 5 -> 6: Angelfänge je Gebiet; die Tabellen fishing_zone / fishing_item legt das Schema an
    return version


def open_db(path):
    folder = os.path.dirname(os.path.abspath(path))
    os.makedirs(folder, exist_ok=True)
    con = sqlite3.connect(path)
    con.execute("PRAGMA foreign_keys = ON")
    con.executescript(SCHEMA)
    row = con.execute("SELECT value FROM meta WHERE key = 'schema_version'").fetchone()
    if row is None:
        con.execute("INSERT INTO meta (key, value) VALUES ('schema_version', ?)", (str(SCHEMA_VERSION),))
        con.commit()
    elif int(row[0]) < SCHEMA_VERSION:
        with con:
            version = _migrate(con, int(row[0]))
            con.execute("UPDATE meta SET value = ? WHERE key = 'schema_version'", (str(version),))
    elif int(row[0]) > SCHEMA_VERSION:
        con.close()
        raise SystemExit(f"Die Datenbank hat Schema-Version {row[0]}, dieses Programm erwartet {SCHEMA_VERSION}.")
    con.executescript(INDEXES)
    return con


def local_day(unix_time):
    return datetime.fromtimestamp(unix_time).strftime("%Y-%m-%d")


def market_id(con, realm, faction):
    con.execute("INSERT OR IGNORE INTO market (realm, faction) VALUES (?, ?)", (realm, faction))
    return con.execute("SELECT market_id FROM market WHERE realm = ? AND faction = ?", (realm, faction)).fetchone()[0]


def rebuild_day(con, market, day):
    """Tagesaggregat eines Marktes aus allen vollstaendigen Scans dieses Tages neu berechnen."""
    scans = con.execute(
        "SELECT scan_id FROM scan WHERE market_id = ? AND day = ? AND complete = 1 ORDER BY scanned_at",
        (market, day)).fetchall()
    con.execute("DELETE FROM daily_price WHERE market_id = ? AND day = ?", (market, day))
    agg = {}
    for (scan_id,) in scans:  # zeitlich aufsteigend: der letzte Scan liefert price_last / qty_last
        for item, price, qty in con.execute(
                "SELECT item_id, min_price, quantity FROM scan_price WHERE scan_id = ?", (scan_id,)):
            a = agg.get(item)
            if a is None:
                agg[item] = [1, price, price, price, price, qty, qty, qty]
            else:
                a[0] += 1
                if price < a[1]:
                    a[1] = price
                if price > a[2]:
                    a[2] = price
                a[3] += price
                a[4] = price
                if qty < a[5]:
                    a[5] = qty
                if qty > a[6]:
                    a[6] = qty
                a[7] = qty
    con.executemany(
        "INSERT INTO daily_price VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        [(market, item, day, a[0], len(scans), a[1], a[2], int(a[3] / a[0] + 0.5), a[4], a[5], a[6], a[7])
         for item, a in agg.items()])


_GUID_REALM = re.compile(r"Player-(\d+)-")


def _guid_realm(guid):
    """'Player-1234-0ABCDEF1' -> '1234': die Kennung des Realms steckt in der GUID des Charakters."""
    m = _GUID_REALM.match(str(guid))
    return m.group(1) if m else None


def repair_realms(con, db):
    """Ergaenzt einen fehlenden Realm-Namen, wenn er sich eindeutig bestimmen laesst.

    Beobachtet am 21.11.2026: der Client lieferte fuer den Realm-Namen einen leeren Text; das Addon (bis 0.5.0)
    hat ihn so gespeichert. Ein Charakter bekommt den Namen, den andere Charaktere mit derselben Realm-Kennung
    in der GUID tragen. Ein Scan bekommt den Realm, wenn fuer seine Fraktion genau einer bekannt ist. Ist es
    nicht eindeutig, bleibt der Eintrag leer (und der Scan wird wie bisher uebersprungen).
    Rueckgabe: Hinweise fuer die Zusammenfassung."""
    notes = []
    chars = {str(g): c for g, c in (db.get("chars") or {}).items() if isinstance(c, dict)}
    known = [(str(g), r, f) for g, r, f in con.execute("SELECT char_guid, realm, faction FROM character") if r]
    known += [(g, c["realm"], c.get("faction")) for g, c in chars.items() if c.get("realm")]

    for guid, c in chars.items():
        if c.get("realm"):
            continue
        prefix = _guid_realm(guid)
        names = {r for g, r, _f in known if prefix and _guid_realm(g) == prefix}
        if len(names) == 1:
            c["realm"] = names.pop()
            notes.append(f"Charakter {c.get('name')}: Realm-Name fehlte, ergänzt zu „{c['realm']}“ (gleiche Kennung "
                         f"{prefix} wie ein bekannter Charakter)")

    snaps = as_list(db.get("snapshots"))
    for snap in snaps:
        faction = snap.get("faction")
        if snap.get("realm") or not faction:
            continue
        names = {r for _g, r, f in known if f == faction}
        names |= {c["realm"] for c in chars.values() if c.get("realm") and c.get("faction") == faction}
        names |= {s["realm"] for s in snaps if s.get("realm") and s.get("faction") == faction}
        names |= {r for (r,) in con.execute("SELECT realm FROM market WHERE faction = ? AND realm <> ''", (faction,))}
        if len(names) == 1:
            snap["realm"] = names.pop()
            snap["market"] = f"{snap['realm']}|{faction}"
            when = snap.get("t")
            stamp = f"{datetime.fromtimestamp(when):%d.%m.%Y %H:%M}" if isinstance(when, (int, float)) else "?"
            notes.append(f"Scan vom {stamp}: Realm-Name fehlte, zugeordnet zu „{snap['realm']}“ (einziger bekannter "
                         f"Realm für {faction})")
    return notes


def import_data(con, db, now=None):
    """Uebertraegt den Inhalt von SellerProfitDB. Rueckgabe: Zusammenfassung als dict."""
    now = int(now or time.time())
    summary = {"new_scans": 0, "known_scans": 0, "skipped": [], "warnings": [], "prices": 0, "tier_items": 0,
               "items": 0, "characters": 0, "recipes": 0, "inventory": 0, "trades": 0, "fishing_zones": 0}
    touched = set()
    summary["warnings"] += repair_realms(con, db)

    for snap in as_list(db.get("snapshots")):
        when = snap.get("t")
        if snap.get("v") != SNAPSHOT_FORMAT:
            summary["skipped"].append(f"Scan vom {when}: unbekanntes Format {snap.get('v')!r}")
            continue
        if not isinstance(when, (int, float)) or not snap.get("realm") or not snap.get("faction"):
            summary["skipped"].append(f"Scan vom {when}: Zeitpunkt oder Markt fehlt")
            continue
        when = int(when)
        market = market_id(con, snap["realm"], snap["faction"])
        if con.execute("SELECT 1 FROM scan WHERE market_id = ? AND scanned_at = ?", (market, when)).fetchone():
            summary["known_scans"] += 1
            continue
        try:
            rows = decode_snapshot(snap.get("data"))
            tiers = decode_tiers(snap.get("tiers"))
        except ValueError:
            summary["skipped"].append(f"Scan vom {local_day(when)}: Daten nicht lesbar")
            continue
        if snap.get("items") is not None and int(snap["items"]) != len(rows):
            summary["warnings"].append(
                f"Scan vom {datetime.fromtimestamp(when):%d.%m.%Y %H:%M}: {len(rows)} Einträge gelesen, "
                f"{int(snap['items'])} erwartet")
        day = local_day(when)
        tiers_complete = None
        if tiers:
            tiers_complete = 1 if snap.get("tiersComplete") else 0
        cur = con.execute(
            "INSERT INTO scan (market_id, scanned_at, day, complete, item_count, variant_count, format, imported_at, "
            "tier_items, tiers_complete) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (market, when, day, 1 if snap.get("complete") else 0, len(rows), snap.get("variants"),
             SNAPSHOT_FORMAT, now, len(tiers) if tiers else None, tiers_complete))
        scan_id = cur.lastrowid
        con.executemany(
            "INSERT INTO scan_price (scan_id, item_id, min_price, quantity, tier_state) VALUES (?, ?, ?, ?, ?)",
            [(scan_id, item, price, qty, (1 if tiers[item][1] else 0) if item in tiers else None)
             for item, price, qty in rows])
        con.executemany(
            "INSERT INTO scan_tier (scan_id, item_id, unit_price, quantity) VALUES (?, ?, ?, ?)",
            [(scan_id, item, price, qty) for item, (steps, _complete) in tiers.items() for price, qty in steps])
        summary["new_scans"] += 1
        summary["prices"] += len(rows)
        summary["tier_items"] += len(tiers)
        touched.add((market, day))

    for market, day in sorted(touched):
        rebuild_day(con, market, day)

    cache = db.get("itemCache") or {}
    build = str(cache.get("key") or "")
    for item, e in (cache.get("items") or {}).items():
        if isinstance(item, int) and isinstance(e, dict):
            con.execute(
                "INSERT INTO item (item_id, name, vendor_sell, game_build, updated_at) VALUES (?, ?, ?, ?, ?) "
                "ON CONFLICT (item_id) DO UPDATE SET name = excluded.name, vendor_sell = excluded.vendor_sell, "
                "game_build = excluded.game_build, updated_at = excluded.updated_at",
                (item, e.get("n"), e.get("s"), build, now))
            summary["items"] += 1

    for item, price in (db.get("vendorBuy") or {}).items():
        if isinstance(item, int) and isinstance(price, (int, float)):
            con.execute(
                "INSERT INTO vendor_buy (item_id, unit_price, updated_at) VALUES (?, ?, ?) "
                "ON CONFLICT (item_id) DO UPDATE SET unit_price = excluded.unit_price, updated_at = excluded.updated_at",
                (item, int(price), now))

    for guid, c in (db.get("chars") or {}).items():
        if isinstance(c, dict):
            con.execute(
                "INSERT INTO character (char_guid, name, realm, faction, last_seen) VALUES (?, ?, ?, ?, ?) "
                "ON CONFLICT (char_guid) DO UPDATE SET name = excluded.name, realm = excluded.realm, "
                "faction = excluded.faction, last_seen = excluded.last_seen",
                (str(guid), c.get("name"), c.get("realm"), c.get("faction"), c.get("seen")))
            summary["characters"] += 1

    # Kontobuch: eigene Käufe und Verkäufe, vom Spiel bestätigt. Jeder Eintrag hat im Addon eine laufende
    # Nummer; zusammen mit dem Zeitpunkt macht sie ihn eindeutig (auch wenn das Addon einmal neu anfängt).
    kinds = {"buy": "buy", "sale": "sale", "vendor": "vendor_sale"}
    chars = db.get("chars") or {}
    for e in as_list(db.get("ledger")):
        sid, kind, qty, total, when = e.get("id"), kinds.get(e.get("k")), e.get("q"), e.get("c"), e.get("t")
        if not isinstance(sid, int) or kind is None or not isinstance(when, (int, float)) \
                or not isinstance(qty, (int, float)) or qty <= 0 or not isinstance(total, (int, float)):
            summary["skipped"].append(f"Kontobuch-Eintrag {sid!r}: unvollständig")
            continue
        when, qty, total, fee = int(when), int(qty), int(total), int(e.get("f") or 0)
        if con.execute("SELECT 1 FROM trade WHERE source_id = ? AND happened_at = ?", (sid, when)).fetchone():
            continue
        owner = chars.get(e.get("ch")) or {}
        market = market_id(con, owner["realm"], owner["faction"]) if owner.get("realm") and owner.get("faction") \
            else None
        # unit_price: was je Stück geflossen ist - beim AH-Verkauf nach Abzug der Gebühr
        net = total - fee if kind == "sale" else total
        item = e.get("i") if isinstance(e.get("i"), int) else 0  # 0: nur der Name ist bekannt
        con.execute(
            "INSERT INTO trade (market_id, item_id, happened_at, quantity, unit_price, kind, evidence, total, fee, "
            "char_guid, item_name, source_id) VALUES (?, ?, ?, ?, ?, ?, 'confirmed', ?, ?, ?, ?, ?)",
            (market, item, when, qty, int(net / qty + 0.5), kind, total, fee, e.get("ch"), e.get("n"), sid))
        summary["trades"] += 1

    # Bestand: je Charakter und Ort (Taschen, Bank) durch den zuletzt gelesenen Stand ersetzen
    for guid, inv in (db.get("inventory") or {}).items():
        if not isinstance(inv, dict):
            continue
        guid = str(guid)
        con.execute("INSERT OR IGNORE INTO character (char_guid) VALUES (?)", (guid,))
        for place, stamp in (("bags", "bagsAt"), ("bank", "bankAt")):
            counts = inv.get(place)
            if not isinstance(counts, dict):
                continue  # nie gelesen (z. B. Bank noch nicht besucht): alten Stand behalten
            con.execute("DELETE FROM inventory WHERE char_guid = ? AND place = ?", (guid, place))
            con.executemany(
                "INSERT INTO inventory (char_guid, place, item_id, quantity, updated_at) VALUES (?, ?, ?, ?, ?)",
                [(guid, place, item, int(qty), inv.get(stamp)) for item, qty in counts.items()
                 if isinstance(item, int) and isinstance(qty, (int, float)) and qty > 0])
            summary["inventory"] += len(counts)

    # Angelfänge: das Addon führt je Gebiet laufende Summen. Ein Gebiet wird durch den Stand der Spieldatei
    # ersetzt - ausser sie enthält weniger Fänge als schon gespeichert (dann wurde das Addon zurückgesetzt):
    # der gespeicherte Stand bleibt, und es gibt einen Hinweis.
    zones = (db.get("fishing") or {}).get("zones") if isinstance(db.get("fishing"), dict) else None
    for key, z in (zones or {}).items():
        if not isinstance(z, dict) or not isinstance(z.get("n"), (int, float)):
            continue
        key, catches = str(key), int(z["n"])
        old = con.execute("SELECT catches FROM fishing_zone WHERE zone_key = ?", (key,)).fetchone()
        if old and old[0] > catches:
            summary["warnings"].append(
                f"Angeln, {z.get('zone') or key}: die Spieldatei zählt {catches} Fänge, gespeichert sind {old[0]} - "
                "der gespeicherte Stand bleibt")
            continue
        con.execute("DELETE FROM fishing_item WHERE zone_key = ?", (key,))
        con.execute(
            "INSERT INTO fishing_zone (zone_key, zone, subzone, map_id, catches, bonus_q, lure_catches, seconds, "
            "timed_catches, first_at, last_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
            "ON CONFLICT (zone_key) DO UPDATE SET zone = excluded.zone, subzone = excluded.subzone, "
            "map_id = excluded.map_id, catches = excluded.catches, bonus_q = excluded.bonus_q, "
            "lure_catches = excluded.lure_catches, seconds = excluded.seconds, "
            "timed_catches = excluded.timed_catches, first_at = excluded.first_at, last_at = excluded.last_at, "
            "updated_at = excluded.updated_at",
            (key, z.get("zone"), z.get("sub"), z.get("map") if isinstance(z.get("map"), int) else None, catches,
             int(z.get("q") or 0), int(z.get("lure") or 0), int(z.get("secs") or 0), int(z.get("nt") or 0),
             z.get("first"), z.get("last"), now))
        con.executemany(
            "INSERT INTO fishing_item (zone_key, item_id, quantity) VALUES (?, ?, ?)",
            [(key, item, int(qty)) for item, qty in (z.get("items") or {}).items()
             if isinstance(item, int) and isinstance(qty, (int, float)) and qty > 0])
        summary["fishing_zones"] += 1

    seen_recipes = set()
    for guid, professions in (db.get("recipes") or {}).items():
        if not isinstance(professions, dict):
            continue
        guid = str(guid)
        con.execute("INSERT OR IGNORE INTO character (char_guid) VALUES (?)", (guid,))
        con.execute("DELETE FROM character_recipe WHERE char_guid = ?", (guid,))  # durch den aktuellen Stand ersetzen
        for prof_id, prof in professions.items():
            if not isinstance(prof, dict):
                continue
            for r in as_list(prof.get("list")):
                rid = r.get("id")
                if not isinstance(rid, int):
                    continue
                if rid not in seen_recipes:
                    seen_recipes.add(rid)
                    con.execute(
                        "INSERT INTO recipe (recipe_id, name, profession_id, profession, output_item_id, yield_min, "
                        "yield_max, odd, source) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (recipe_id) DO UPDATE "
                        "SET name = excluded.name, profession_id = excluded.profession_id, "
                        "profession = excluded.profession, output_item_id = excluded.output_item_id, "
                        "yield_min = excluded.yield_min, yield_max = excluded.yield_max, odd = excluded.odd, "
                        "source = COALESCE(excluded.source, recipe.source)",
                        (rid, r.get("name"), prof_id if isinstance(prof_id, int) else None, prof.get("name"),
                         r.get("out"), r.get("yield"), r.get("yieldMax"), 1 if r.get("odd") else 0, r.get("source")))
                    con.execute("DELETE FROM recipe_reagent WHERE recipe_id = ?", (rid,))
                    for slot, rg in enumerate(as_list(r.get("reagents")), 1):
                        for alt, item in enumerate(as_list(rg.get("ids")), 1):
                            con.execute("INSERT INTO recipe_reagent VALUES (?, ?, ?, ?, ?)",
                                        (rid, slot, alt, int(item), int(rg.get("qty") or 0)))
                # unlearned: das Berufsfenster führt das Rezept auf, der Charakter hat es aber noch nicht gelernt
                con.execute(
                    "INSERT OR REPLACE INTO character_recipe (char_guid, recipe_id, scanned_at, learned) "
                    "VALUES (?, ?, ?, ?)", (guid, rid, prof.get("scanned"), 0 if r.get("unlearned") else 1))
    summary["recipes"] = len(seen_recipes)
    return summary


def status_lines(con, path):
    lines = []
    scans, first, last = con.execute("SELECT COUNT(*), MIN(scanned_at), MAX(scanned_at) FROM scan").fetchone()
    if not scans:
        return ["Die Datenbank enthält noch keine Scans."]
    days = con.execute("SELECT COUNT(DISTINCT day) FROM scan").fetchone()[0]
    prices = con.execute("SELECT COUNT(*) FROM scan_price").fetchone()[0]
    lines.append(f"Scans: {scans} an {days} Tagen, vom {datetime.fromtimestamp(first):%d.%m.%Y %H:%M} "
                 f"bis {datetime.fromtimestamp(last):%d.%m.%Y %H:%M}")
    for realm, faction, n in con.execute(
            "SELECT realm, faction, COUNT(*) FROM scan JOIN market USING (market_id) GROUP BY market_id"):
        lines.append(f"  Markt {realm} / {faction}: {n} Scans")
    lines.append(f"Preiszeilen: {prices}   Gegenstände mit Namen: "
                 f"{con.execute('SELECT COUNT(*) FROM item').fetchone()[0]}")
    lines.append(f"Charaktere: {con.execute('SELECT COUNT(*) FROM character').fetchone()[0]}   "
                 f"Rezepte: {con.execute('SELECT COUNT(*) FROM recipe').fetchone()[0]}")
    zones, catches = con.execute("SELECT COUNT(*), COALESCE(SUM(catches), 0) FROM fishing_zone").fetchone()
    if zones:
        lines.append(f"Angeln: {catches} Fänge in {zones} Gebieten")
    if os.path.exists(path):
        lines.append(f"Datenbankgröße: {os.path.getsize(path) / 1024 / 1024:.1f} MB")
    return lines


def find_sources(pattern):
    return sorted(glob.glob(pattern))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Importiert SellerProfit-Scans in eine SQLite-Datenbank.")
    ap.add_argument("--file", help="SellerProfit.lua (Standard: im WoW-Forever-Ordner suchen)")
    ap.add_argument("--db", default=DEFAULT_DB, help="Pfad der Datenbank")
    ap.add_argument("--status", action="store_true", help="nur zeigen, was in der Datenbank ist")
    args = ap.parse_args(argv)
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")

    con = open_db(args.db)
    try:
        if not args.status:
            sources = [args.file] if args.file else find_sources(DEFAULT_SOURCE)
            if not sources:
                print("Keine SellerProfit.lua gefunden. Das Spiel schreibt sie beim Ausloggen oder bei /reload.")
                print(f"Gesucht unter: {DEFAULT_SOURCE}")
                return 1
            for source in sources:
                with open(source, encoding="utf-8-sig", errors="replace") as fh:
                    text = fh.read()
                db = parse_lua(text).get("SellerProfitDB")
                if not isinstance(db, dict):
                    print(f"{source}: enthält keine SellerProfit-Daten.")
                    continue
                with con:  # eine Transaktion: bei einem Fehler bleibt die Datenbank unverändert
                    s = import_data(con, db)
                age = time.time() - os.path.getmtime(source)
                print(f"Gelesen: SellerProfit.lua (vom Spiel geschrieben vor {int(age // 60)} Minuten)")
                print(f"  Neue Scans: {s['new_scans']} ({s['prices']} Preise, Preisstufen für "
                      f"{s['tier_items']} Materialien)   bereits bekannt: {s['known_scans']}")
                print(f"  Gegenstände: {s['items']}   Charaktere: {s['characters']}   Rezepte: {s['recipes']}   "
                      f"Bestandszeilen: {s['inventory']}   neue eigene Käufe/Verkäufe: {s['trades']}   "
                      f"Angelgebiete: {s['fishing_zones']}")
                for line in s["skipped"]:
                    print(f"  Übersprungen: {line}")
                for line in s["warnings"]:
                    print(f"  Hinweis: {line}")
            print()
        for line in status_lines(con, args.db):
            print(line)
        print(f"Datenbank: {args.db}")
    finally:
        con.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
