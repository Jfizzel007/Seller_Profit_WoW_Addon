"""Prueft Lua-5.1-Dateien ohne Lua-Interpreter: Syntax und unbekannte globale Namen (Tippfehler).

Aufruf aus dem Projektordner SellerProfit:
    python tools\\lua_check.py                 alle Dateien des Addons
    python tools\\lua_check.py datei.lua ...   einzelne Dateien

Das ersetzt keinen Testlauf: es findet Schreibfehler in der Struktur (fehlendes 'end', Klammern) und Namen,
die nirgends als 'local' angelegt wurden und nicht zur bekannten Spiel-API gehoeren. Was der Code tut,
prueft es nicht.
"""
import glob
import os
import re
import sys

PROJECT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Globale Namen, die das Addon lesen darf: Lua-Standard und die belegte Spiel-API (siehe docs/ANNAHMEN.md)
KNOWN_GLOBALS = set("""
print pairs ipairs type tostring tonumber select pcall error unpack next math string table setmetatable
getmetatable rawget rawset time date assert _G
CreateFrame UIParent GameTooltip C_Timer C_Item C_TradeSkillUI C_AuctionHouse C_MerchantFrame Enum
GetItemInfo GetBuildInfo GetLocale UnitGUID UnitName UnitFactionGroup GetRealmName GetTime geterrorhandler
hooksecurefunc issecretvalue tinsert UISpecialFrames SlashCmdList AuctionHouseFrame GetMerchantNumItems
GetMerchantItemID SellerProfitDB C_Container C_Bank NUM_TOTAL_EQUIPPED_BAG_SLOTS NUM_BAG_SLOTS
GetMoney MailFrame GetInboxNumItems GetInboxHeaderInfo GetInboxInvoiceInfo
GetRealZoneText GetZoneText GetSubZoneText GetWeaponEnchantInfo GetProfessions GetProfessionInfo C_Spell C_Map
IsFishingLoot GetNumLootItems GetLootSlotLink GetLootSlotInfo GetLootSlotType
Minimap GetCursorPosition GetItemIcon
""".split())
# Globale Namen, die das Addon anlegen darf
KNOWN_WRITES = {"SellerProfitDB", "SLASH_SELLERPROFIT1", "SLASH_SELLERPROFIT2"}

KEYWORDS = set("and break do else elseif end false for function if in local nil not or repeat return then true "
               "until while".split())
SYMBOLS = ["...", "..", "==", "~=", "<=", ">=", "+", "-", "*", "/", "%", "^", "#", "<", ">", "=", "(", ")", "{",
           "}", "[", "]", ";", ":", ",", "."]
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_NUMBER = re.compile(r"0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?")
_LONG_OPEN = re.compile(r"\[(=*)\[")


class LuaSyntaxError(Exception):
    pass


def tokenize(text):
    """-> Liste von (Art, Wert, Zeile); Art: name, keyword, number, string, Symbol oder eof"""
    tokens, i, n, line = [], 0, len(text), 1
    while i < n:
        c = text[i]
        if c == "\n":
            line += 1
            i += 1
        elif c in " \t\r":
            i += 1
        elif text.startswith("--", i):
            m = _LONG_OPEN.match(text, i + 2)
            if m:
                end = text.find("]" + m.group(1) + "]", m.end())
                if end < 0:
                    raise LuaSyntaxError(f"Zeile {line}: langer Kommentar nicht abgeschlossen")
                line += text.count("\n", i, end)
                i = end + len(m.group(1)) + 2
            else:
                end = text.find("\n", i)
                i = n if end < 0 else end
        elif c == '"' or c == "'":
            j = i + 1
            while True:
                if j >= n or text[j] == "\n":
                    raise LuaSyntaxError(f"Zeile {line}: Zeichenkette nicht abgeschlossen")
                if text[j] == "\\":
                    if j + 1 < n and text[j + 1] == "\n":
                        line += 1
                    j += 2
                elif text[j] == c:
                    break
                else:
                    j += 1
            tokens.append(("string", text[i + 1:j], line))
            i = j + 1
        elif c == "[" and _LONG_OPEN.match(text, i):
            m = _LONG_OPEN.match(text, i)
            end = text.find("]" + m.group(1) + "]", m.end())
            if end < 0:
                raise LuaSyntaxError(f"Zeile {line}: lange Zeichenkette nicht abgeschlossen")
            tokens.append(("string", text[m.end():end], line))
            line += text.count("\n", i, end)
            i = end + len(m.group(1)) + 2
        elif c.isdigit() or (c == "." and i + 1 < n and text[i + 1].isdigit()):
            m = _NUMBER.match(text, i)
            tokens.append(("number", m.group(), line))
            i = m.end()
            if i < n and (text[i].isalnum() or text[i] == "_"):
                raise LuaSyntaxError(f"Zeile {line}: fehlerhafte Zahl")
        elif c.isalpha() or c == "_":
            m = _NAME.match(text, i)
            word = m.group()
            tokens.append(("keyword" if word in KEYWORDS else "name", word, line))
            i = m.end()
        else:
            for sym in SYMBOLS:
                if text.startswith(sym, i):
                    tokens.append((sym, sym, line))
                    i += len(sym)
                    break
            else:
                raise LuaSyntaxError(f"Zeile {line}: unerwartetes Zeichen {c!r}")
    tokens.append(("eof", "", line))
    return tokens


BINARY = {"or": (1, 1), "and": (2, 2), "<": (3, 3), ">": (3, 3), "<=": (3, 3), ">=": (3, 3), "~=": (3, 3),
          "==": (3, 3), "..": (5, 4), "+": (6, 6), "-": (6, 6), "*": (7, 7), "/": (7, 7), "%": (7, 7),
          "^": (10, 9)}
UNARY_PRIORITY = 8


class Parser:
    def __init__(self, text):
        self.toks = tokenize(text)
        self.p = 0
        self.scopes = [set()]
        self.global_reads = {}   # Name -> erste Zeile
        self.global_writes = {}
        self.loop_depth = [0]
        self.vararg = [True]

    # -- Hilfen
    def peek(self):
        return self.toks[self.p]

    def is_(self, kind, value=None):
        t = self.toks[self.p]
        return t[0] == kind and (value is None or t[1] == value)

    def kw(self, word):
        return self.is_("keyword", word)

    def fail(self, what):
        t = self.toks[self.p]
        found = "Dateiende" if t[0] == "eof" else repr(t[1])
        raise LuaSyntaxError(f"Zeile {t[2]}: {what} (gefunden: {found})")

    def take(self, kind, value=None, what=None):
        if not self.is_(kind, value):
            self.fail(what or f"{value or kind!r} erwartet")
        t = self.toks[self.p]
        self.p += 1
        return t

    def accept(self, kind, value=None):
        if self.is_(kind, value):
            self.p += 1
            return True
        return False

    def declare(self, name):
        self.scopes[-1].add(name)

    def is_local(self, name):
        return any(name in s for s in self.scopes)

    def read(self, name, line):
        if not self.is_local(name):
            self.global_reads.setdefault(name, line)

    # -- Bloecke und Anweisungen
    def chunk(self):
        self.block_body()
        if not self.is_("eof"):
            self.fail("Anweisung erwartet")

    def block_end(self):
        t = self.peek()
        return t[0] == "eof" or (t[0] == "keyword" and t[1] in ("end", "else", "elseif", "until"))

    def block_body(self):
        while not self.block_end():
            if self.kw("return"):
                self.p += 1
                if not self.block_end() and not self.is_(";"):
                    self.explist()
                self.accept(";")
                if not self.block_end():
                    self.fail("'return' muss die letzte Anweisung im Block sein")
                return
            if self.kw("break"):
                if self.loop_depth[-1] == 0:
                    self.fail("'break' ausserhalb einer Schleife")
                self.p += 1
                self.accept(";")
                if not self.block_end():
                    self.fail("'break' muss die letzte Anweisung im Block sein")
                return
            self.statement()
            self.accept(";")

    def block(self):
        self.scopes.append(set())
        self.block_body()
        self.scopes.pop()

    def statement(self):
        t = self.peek()
        if t[0] == "keyword":
            w = t[1]
            if w == "if":
                self.p += 1
                self.exp()
                self.take("keyword", "then")
                self.block()
                while self.kw("elseif"):
                    self.p += 1
                    self.exp()
                    self.take("keyword", "then")
                    self.block()
                if self.accept("keyword", "else"):
                    self.block()
                self.take("keyword", "end", "'end' zu 'if' in Zeile %d erwartet" % t[2])
                return
            if w == "while":
                self.p += 1
                self.exp()
                self.take("keyword", "do")
                self.loop_depth[-1] += 1
                self.block()
                self.loop_depth[-1] -= 1
                self.take("keyword", "end", "'end' zu 'while' in Zeile %d erwartet" % t[2])
                return
            if w == "do":
                self.p += 1
                self.block()
                self.take("keyword", "end", "'end' zu 'do' in Zeile %d erwartet" % t[2])
                return
            if w == "for":
                self.p += 1
                names = [self.take("name", what="Name erwartet")[1]]
                if self.accept("="):
                    self.exp()
                    self.take(",")
                    self.exp()
                    if self.accept(","):
                        self.exp()
                else:
                    while self.accept(","):
                        names.append(self.take("name", what="Name erwartet")[1])
                    self.take("keyword", "in")
                    self.explist()
                self.take("keyword", "do")
                self.scopes.append(set(names))
                self.loop_depth[-1] += 1
                self.block_body()
                self.loop_depth[-1] -= 1
                self.scopes.pop()
                self.take("keyword", "end", "'end' zu 'for' in Zeile %d erwartet" % t[2])
                return
            if w == "repeat":
                self.p += 1
                self.scopes.append(set())
                self.loop_depth[-1] += 1
                self.block_body()
                self.loop_depth[-1] -= 1
                self.take("keyword", "until", "'until' zu 'repeat' in Zeile %d erwartet" % t[2])
                self.exp()  # sieht die lokalen Namen des Blocks
                self.scopes.pop()
                return
            if w == "function":
                self.p += 1
                first = self.take("name", what="Funktionsname erwartet")
                method = False
                if self.is_(".") or self.is_(":"):
                    self.read(first[1], first[2])
                    while self.accept("."):
                        self.take("name", what="Name erwartet")
                    if self.accept(":"):
                        self.take("name", what="Name erwartet")
                        method = True
                elif not self.is_local(first[1]):
                    self.global_writes.setdefault(first[1], first[2])
                self.funcbody(method, t[2])
                return
            if w == "local":
                self.p += 1
                if self.accept("keyword", "function"):
                    name = self.take("name", what="Funktionsname erwartet")
                    self.declare(name[1])  # in der eigenen Funktion schon sichtbar
                    self.funcbody(False, t[2])
                    return
                names = [self.take("name", what="Name erwartet")[1]]
                while self.accept(","):
                    names.append(self.take("name", what="Name erwartet")[1])
                if self.accept("="):
                    self.explist()  # die rechte Seite sieht die neuen Namen noch nicht
                for name in names:
                    self.declare(name)
                return
            self.fail("Anweisung erwartet")
        # Zuweisung oder Funktionsaufruf
        targets = [self.suffixedexp(as_target=True)]
        if self.is_("=") or self.is_(","):
            while self.accept(","):
                targets.append(self.suffixedexp(as_target=True))
            self.take("=")
            self.explist()
            for kind, name, line in targets:
                if kind == "call":
                    raise LuaSyntaxError(f"Zeile {line}: einem Funktionsaufruf kann nichts zugewiesen werden")
                if kind == "name" and not self.is_local(name):
                    self.global_writes.setdefault(name, line)
        else:
            kind, name, line = targets[0]
            if kind != "call":
                raise LuaSyntaxError(f"Zeile {line}: Anweisung unvollstaendig ('=' oder Funktionsaufruf erwartet)")

    def funcbody(self, method, line):
        self.take("(")
        params = {"self"} if method else set()
        vararg = False
        if not self.is_(")"):
            while True:
                if self.accept("..."):
                    vararg = True
                    break
                params.add(self.take("name", what="Parametername erwartet")[1])
                if not self.accept(","):
                    break
        self.take(")")
        self.scopes.append(params)
        self.loop_depth.append(0)
        self.vararg.append(vararg)
        self.block_body()
        self.vararg.pop()
        self.loop_depth.pop()
        self.scopes.pop()
        self.take("keyword", "end", "'end' zur Funktion in Zeile %d erwartet" % line)

    # -- Ausdruecke
    def explist(self):
        self.exp()
        while self.accept(","):
            self.exp()

    def exp(self, limit=0):
        t = self.peek()
        if (t[0] == "keyword" and t[1] == "not") or t[0] in ("-", "#"):
            self.p += 1
            self.exp(UNARY_PRIORITY)
        else:
            self.simpleexp()
        while True:
            t = self.peek()
            op = t[1] if (t[0] == "keyword" and t[1] in ("and", "or")) or t[0] in BINARY else None
            if op is None or BINARY[op][0] <= limit:
                return
            self.p += 1
            self.exp(BINARY[op][1])

    def simpleexp(self):
        t = self.peek()
        if t[0] in ("number", "string"):
            self.p += 1
        elif t[0] == "keyword" and t[1] in ("nil", "true", "false"):
            self.p += 1
        elif t[0] == "...":
            if not self.vararg[-1]:
                self.fail("'...' ausserhalb einer Funktion mit variablen Argumenten")
            self.p += 1
        elif t[0] == "{":
            self.table()
        elif t[0] == "keyword" and t[1] == "function":
            self.p += 1
            self.funcbody(False, t[2])
        else:
            self.suffixedexp()

    def suffixedexp(self, as_target=False):
        """-> (Art, Name, Zeile): 'name' (einfacher Name), 'index' (Feldzugriff), 'call' oder 'paren'"""
        t = self.peek()
        if t[0] == "name":
            self.p += 1
            kind, name = "name", t[1]
        elif t[0] == "(":
            self.p += 1
            self.exp()
            self.take(")", what="')' erwartet")
            kind, name = "paren", None
        else:
            self.fail("Ausdruck erwartet")
        while True:
            n = self.peek()
            if n[0] in (".", "[", ":", "(", "{", "string"):
                if kind == "name":
                    self.read(name, t[2])  # der Name wird benutzt, nicht ueberschrieben
                if n[0] == ".":
                    self.p += 1
                    self.take("name", what="Feldname erwartet")
                    kind = "index"
                elif n[0] == "[":
                    self.p += 1
                    self.exp()
                    self.take("]", what="']' erwartet")
                    kind = "index"
                elif n[0] == ":":
                    self.p += 1
                    self.take("name", what="Methodenname erwartet")
                    self.args()
                    kind = "call"
                else:
                    self.args()
                    kind = "call"
            else:
                break
        if kind == "name" and not as_target:
            self.read(name, t[2])
        if kind == "paren" and as_target:
            raise LuaSyntaxError(f"Zeile {t[2]}: Anweisung beginnt mit einem geklammerten Ausdruck ohne Aufruf")
        return kind, name, t[2]

    def args(self):
        t = self.peek()
        if t[0] == "string":
            self.p += 1
        elif t[0] == "{":
            self.table()
        elif t[0] == "(":
            self.p += 1
            if not self.is_(")"):
                self.explist()
            self.take(")", what="')' zum Funktionsaufruf in Zeile %d erwartet" % t[2])
        else:
            self.fail("Funktionsargumente erwartet")

    def table(self):
        start = self.take("{")
        while not self.is_("}"):
            if self.is_("["):
                self.p += 1
                self.exp()
                self.take("]", what="']' erwartet")
                self.take("=", what="'=' erwartet")
                self.exp()
            elif self.is_("name") and self.toks[self.p + 1][0] == "=":
                self.p += 2
                self.exp()
            else:
                self.exp()
            if not (self.accept(",") or self.accept(";")):
                break
        self.take("}", what="'}' zur Tabelle in Zeile %d erwartet" % start[2])


def check_text(text, known=KNOWN_GLOBALS, known_writes=KNOWN_WRITES):
    """-> (Fehler, Warnungen) als Listen von Texten"""
    try:
        p = Parser(text)
        p.chunk()
    except LuaSyntaxError as e:
        return [str(e)], []
    warnings = []
    for name, line in sorted(p.global_reads.items(), key=lambda kv: kv[1]):
        if name not in known and name not in p.global_writes:
            warnings.append(f"Zeile {line}: unbekannter globaler Name '{name}' (Tippfehler oder fehlendes 'local'?)")
    for name, line in sorted(p.global_writes.items(), key=lambda kv: kv[1]):
        if name not in known_writes:
            warnings.append(f"Zeile {line}: legt den globalen Namen '{name}' an (fehlt 'local'?)")
    return [], warnings


def main(argv=None):
    args = (argv if argv is not None else sys.argv[1:])
    files = args or sorted(glob.glob(os.path.join(PROJECT_DIR, "addon", "SellerProfit", "*.lua")))
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    bad = 0
    for path in files:
        with open(path, encoding="utf-8-sig") as fh:
            text = fh.read()
        errors, warnings = check_text(text)
        state = "FEHLER" if errors else ("Hinweise" if warnings else "ok")
        print(f"{os.path.basename(path)}: {state}")
        for line in errors + warnings:
            print(f"    {line}")
        if errors or warnings:
            bad += 1
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
