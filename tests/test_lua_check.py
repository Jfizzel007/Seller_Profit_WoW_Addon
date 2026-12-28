"""Tests fuer das Lua-Pruefprogramm. Aufruf aus dem Projektordner SellerProfit:
    python tests\\test_lua_check.py
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import lua_check as lc  # noqa: E402


def errors(text):
    return lc.check_text(text, known={"print", "pairs", "ipairs", "math"}, known_writes=set())[0]


def warnings(text):
    return lc.check_text(text, known={"print", "pairs", "ipairs", "math"}, known_writes=set())[1]


class ValidCode(unittest.TestCase):
    def ok(self, text):
        e, w = lc.check_text(text, known={"print", "pairs", "ipairs", "math", "select"}, known_writes=set())
        self.assertEqual(e, [])
        self.assertEqual(w, [])

    def test_statements(self):
        self.ok("""
local a, b = 1, "zwei"
local t = { 1, 2, x = 3, ["y z"] = 4, [a] = b, { nested = true }; 5, }
local function f(x, ...)
    local n = select("#", ...)
    if x == nil then return n elseif x > 1 then return x * 2 else return -x end
end
function t.method(self) return self end
function t:other(v) self.v = v; return self end
for i = 1, 10, 2 do a = a + i end
for k, v in pairs(t) do print(k, v) end
while a > 0 do a = a - 1 if a == 3 then break end end
repeat local done = a < 0; a = a - 1 until done
do local z = f(1, 2, 3) print(z) end
t.x, t.y = t.y, t.x
print(("%d"):format(3), #t, not a, a .. b, 2 ^ 3 ^ 2, a and b or nil, (f)(1))
print(t.other(t, 1).v, t:other(2).v, f{ 1 }, f"text", f[[lang]])
return t
""")

    def test_comments_and_strings(self):
        self.ok('local s = "a\\"b" .. \'c\\\'d\' .. [[mehr\nzeilig]] .. [==[mit ]] drin]==]\n'
                "--[[ langer\nKommentar ]] local n = 0x1F + 1e3 + .5 + 3.\n--[==[ noch\n einer ]==]\nprint(s, n)")

    def test_scopes(self):
        self.ok("local function rec(n) if n > 0 then return rec(n - 1) end return n end\n"
                "local later\nlocal function use() return later() end\nfunction later() return 1 end\n"
                "print(rec(3), use())")

    def test_vararg_in_main_chunk(self):
        self.ok("local ADDON, ns = ...\nprint(ADDON, ns)")


class Errors(unittest.TestCase):
    def test_missing_end(self):
        self.assertIn("'end' zu 'if' in Zeile 1", errors("if true then\n  print(1)\n")[0])
        self.assertIn("'end' zur Funktion in Zeile 1", errors("local function f()\n  print(1)\n")[0])

    def test_too_many_ends(self):
        self.assertIn("Anweisung erwartet", errors("local a = 1\nend\n")[0])

    def test_brackets(self):
        self.assertIn("')' zum Funktionsaufruf in Zeile 1", errors("print(1, 2\nlocal a = 1")[0])
        self.assertIn("'}' zur Tabelle in Zeile 1", errors("local t = { 1, 2\nlocal a = 1")[0])
        self.assertTrue(errors("local a = (1 + 2"))

    def test_incomplete_statements(self):
        self.assertIn("unvollstaendig", errors("local a = 1\na.b\n")[0])
        self.assertIn("Ausdruck erwartet", errors("local a = 1\nlocal b = \n")[0])
        self.assertTrue(errors("local a = 1 +"))
        self.assertTrue(errors("x = = 1"))
        self.assertTrue(errors("local t = {} t.f() = 1"))

    def test_strings_and_numbers(self):
        self.assertIn("Zeichenkette nicht abgeschlossen", errors('local s = "offen\nprint(s)')[0])
        self.assertIn("fehlerhafte Zahl", errors("local n = 12abc")[0])
        self.assertIn("unerwartetes Zeichen", errors("local n = 1 @ 2")[0])

    def test_return_and_break(self):
        self.assertIn("letzte Anweisung", errors("local function f() return 1 print(2) end")[0])
        self.assertIn("ausserhalb einer Schleife", errors("break")[0])
        self.assertIn("ausserhalb einer Schleife", errors("for i = 1, 2 do local f = function() break end end")[0])

    def test_keywords_misused(self):
        self.assertTrue(errors("local end = 1"))
        self.assertTrue(errors("if x then else else end"))
        self.assertTrue(errors("for i = 1 do end"))
        self.assertTrue(errors("local function f(...) end local g = function() return ... end"))


class Warnings(unittest.TestCase):
    def test_unknown_global_read(self):
        w = warnings("local count = 1\nprint(cuont)\n")
        self.assertEqual(len(w), 1)
        self.assertIn("Zeile 2", w[0])
        self.assertIn("'cuont'", w[0])

    def test_global_write(self):
        w = warnings("local total = 0\ntotl = total + 1\n")
        self.assertEqual(len(w), 1)
        self.assertIn("legt den globalen Namen 'totl' an", w[0])

    def test_local_visible_only_in_block(self):
        w = warnings("do local inner = 1 end\nprint(inner)\n")
        self.assertIn("'inner'", w[0])
        self.assertEqual(warnings("for i = 1, 2 do print(i) end\nfor k, v in pairs({}) do print(k, v) end"), [])
        self.assertIn("'i'", warnings("for i = 1, 2 do end\nprint(i)")[0])

    def test_local_not_visible_in_own_initializer(self):
        self.assertIn("'x'", warnings("local x = x\nprint(x)")[0])

    def test_function_before_definition(self):
        # eine lokale Funktion, die erst spaeter angelegt wird, ist ein globaler Zugriff
        w = warnings("local function a() return b() end\nlocal function b() return 1 end\nprint(a())")
        self.assertIn("'b'", w[0])

    def test_fields_and_methods_are_not_globals(self):
        self.assertEqual(warnings("local t = {}\nt.unknown = 1\nprint(t.other, t:method())"), [])

    def test_repeat_until_sees_block_locals(self):
        self.assertEqual(warnings("repeat local done = true until done"), [])


class AddonFiles(unittest.TestCase):
    def test_addon_is_clean(self):
        folder = os.path.join(lc.PROJECT_DIR, "addon", "SellerProfit")
        files = sorted(f for f in os.listdir(folder) if f.endswith(".lua"))
        # jede Lua-Datei im Ordner steht in der TOC-Datei und umgekehrt
        with open(os.path.join(folder, "SellerProfit.toc"), encoding="utf-8") as fh:
            listed = sorted(line.strip() for line in fh if line.strip().endswith(".lua"))
        self.assertEqual(files, listed)
        for name in files:
            with open(os.path.join(folder, name), encoding="utf-8-sig") as fh:
                e, w = lc.check_text(fh.read())
            self.assertEqual((name, e, w), (name, [], []))


if __name__ == "__main__":
    unittest.main(verbosity=1)
