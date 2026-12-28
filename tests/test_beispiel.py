"""Rechnen Addon (Lua) und Auswertung (Python) gleich? Beide sind getrennt geschrieben und bekommen hier denselben
erfundenen Spielstand. beispiel/ergebnis.txt stammt vom Addon (siehe tests/beispiel.lua).
Aufruf aus dem Projektordner:
    python tests/test_beispiel.py
"""
import os
import re
import sys
import tempfile
import unittest

PROJEKT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.join(PROJEKT, "tools"))
import sp_import as imp  # noqa: E402
import sp_report as rep  # noqa: E402


def lies(name):
    with open(os.path.join(PROJEKT, "beispiel", name), encoding="utf-8") as fh:
        return fh.read()


class Beispiel(unittest.TestCase):
    def test_addon_und_auswertung_rechnen_gleich(self):
        addon = {}
        for zeile in lies("ergebnis.txt").splitlines():
            name, gewinn, anzahl, gesamt = zeile.split(";")
            addon[name] = (rep.money(int(gewinn)), int(anzahl), rep.money(int(gesamt)))
        with tempfile.TemporaryDirectory() as ordner:
            con = imp.open_db(os.path.join(ordner, "beispiel.db"))
            try:
                imp.import_data(con, imp.parse_lua(lies("SellerProfit.lua"))["SellerProfitDB"])
                text = []
                rep.report(con, out=lambda *teile: text.append(" ".join(map(str, teile))), chef=2)
            finally:
                con.close()
        text = "\n".join(text).split("Knapp ohne Gewinn")[0]
        python = {
            name: (gewinn, int(anzahl), gesamt)
            for name, gewinn, anzahl, gesamt in re.findall(
                r"^  (?:\d+ x )?(\S.*?) \(\w+, \w+\): .*? -> Gewinn (.+?)  \[.*?Lohnt sich für (\d+) Herstellungen: "
                r"Gesamtgewinn (.+?), Einsatz", text, re.M | re.S)
        }
        self.assertEqual(len(addon), 12)
        self.assertEqual(python, addon)


if __name__ == "__main__":
    unittest.main()
