# Seller Profit

**Ein Addon für World of Warcraft, das ausrechnet, welche Gegenstände sich herzustellen lohnt.**

In WoW kann man Material im Auktionshaus kaufen, daraus etwas herstellen und es wieder verkaufen. Ob dabei
Gewinn herauskommt, hängt an Hunderten von Preisen, die sich ständig ändern. Seller Profit liest die eigenen Rezepte
und die aktuellen Preise, vergleicht alle Wege und zeigt eine nach Gewinn sortierte Liste.

![Hauptfenster: Rezepte mit Erlös, Kosten, Gewinn und der Stückzahl, für die es sich lohnt](docs/bilder/rezepte.png)

*Die Bilder zeigen die echten Fenster des Addons mit erfundenen Daten. Sie sind
[außerhalb des Spiels gezeichnet](tests/beispiel.lua), deshalb stehen farbige Kacheln statt der Spielsymbole.*

## Was es kann

- **Zwei Wege vergleichen:** alle Zutaten kaufen, oder Zwischenprodukte selbst herstellen (Erz → Barren → Helm).
- **Stückzahl nennen:** Günstiges Material ist irgendwann aufgekauft. Das Addon rechnet mit den Preisstufen des
  Auktionshauses, für wie viele Herstellungen es sich lohnt.
- **Einkaufszettel:** was in welcher Menge zu kaufen ist und bis zu welchem Preis.
- **Bestand:** was sich aus Taschen und Bank aller Charaktere herstellen lässt, und ob das Material roh mehr brächte.
- **Bilanz:** ein Kontobuch der eigenen Käufe und Verkäufe. Mitgeschrieben wird nur, was sich eindeutig belegen lässt.
- **Farmen, Angeln, Kochen:** was ein Rohstoff roh und verarbeitet wert ist. Angelfänge werden je Gebiet mitgezählt.
- **Preisverlauf auf dem PC:** ein Python-Programm sammelt die Scans in einer SQLite-Datenbank und wertet sie aus.

Fehlt ein Preis, steht das in der Liste. Es wird nichts geschätzt, ohne es dazuzusagen.
Das Addon **liest nur**: Es kauft nichts, verkauft nichts und stellt nichts her.

| Die Rechnung zu einer Zeile | Der Einkaufszettel dazu |
|---|---|
| ![Tooltip mit allen Kosten beider Wege](docs/bilder/rechnung.png) | ![Einkaufszettel mit Mengen und Höchstpreisen](docs/bilder/einkaufszettel.png) |

<details>
<summary>Weitere Bilder: Angeln und Bilanz</summary>

![Fenster Angeln: Anteil und Wert jedes Fangs in einem Gebiet](docs/bilder/angeln.png)

![Fenster Bilanz: eigene Käufe und Verkäufe mit Summen](docs/bilder/bilanz.png)

</details>

## Ausprobieren ohne Spiel

Im Ordner `beispiel` liegt ein erfundener Spielstand. Damit laufen Import und Auswertung auf jedem PC mit
Python 3, ohne weitere Pakete:

```
python tools/sp_import.py --file beispiel/SellerProfit.lua --db beispiel/beispiel.db
python tools/sp_report.py --db beispiel/beispiel.db
python tools/sp_farm.py --db beispiel/beispiel.db --angeln
```

## Im Spiel benutzen

Das Addon ist für den Client **WoW Forever 1.60.1** (Interface 16001) mit deutschen Texten geschrieben.

1. Den Ordner `addon/SellerProfit` nach `World of Warcraft\_forever_\Interface\AddOns\` kopieren.
2. Jedes Berufsfenster einmal öffnen, damit das Addon die Rezepte kennt.
3. Im Auktionshaus auf **Seller Profit** und dann auf **AH scannen** klicken.

`/sprofit` öffnet das Fenster, `/sprofit hilfe` nennt alle Befehle. Für den Preisverlauf auf dem PC nach dem
Ausloggen `Scans_importieren.bat` doppelklicken.

## Aufbau

```
addon/SellerProfit/   das Addon: 15 Lua-Module, keine fremde Bibliothek
tools/                Import in die Datenbank, zwei Auswertungen, ein Prüfprogramm für Lua-Dateien
tests/                Tests und eine nachgebildete Spielwelt
beispiel/             erfundener Spielstand und das Ergebnis des Addons dazu
docs/                 Datenbank, Annahmen und Grenzen, Versionen
```

`Calc.lua` enthält die ganze Rechnung und ruft keine Spielfunktion auf, deshalb lässt sie sich ohne Spiel testen.
Welches Modul was macht, steht in [docs/ANNAHMEN.md](docs/ANNAHMEN.md#module).

## Tests

```
luajit tests/test_calc.lua        302 Prüfungen der Rechnung
luajit tests/test_smoke.lua       130 Prüfungen: ein ganzer Spieltag gegen die nachgebildete Spielwelt
python tests/test_beispiel.py     Lua- und Python-Rechnung müssen dasselbe ergeben
python tests/test_import.py       ebenso test_report.py, test_farm.py, test_lua_check.py (zusammen 97 Tests)
python tools/lua_check.py         Schreibfehler und unbekannte Namen in den Lua-Dateien
```

Alle Tests laufen bei jedem Push auch auf GitHub.

## Stand und Grenzen

- **Im Spiel gelaufen sind die Versionen 0.1 bis 0.7.0.** Die Fassung hier ist 0.8.1. Das Fenster „Kochen", das
  Mitzählen der Angelfänge und die in 0.8.1 neu geschriebenen Teile sind bisher nur außerhalb des Spiels getestet.
- Die nachgebildete Spielwelt prüft den Code gegen meine Annahmen über das Spiel, nicht gegen das Spiel selbst.
- Ein Preis im Auktionshaus ist kein sicherer Erlös. Das Addon weist in der Liste darauf hin.

Alle Annahmen und offenen Fragen stehen in [docs/ANNAHMEN.md](docs/ANNAHMEN.md), der Verlauf in
[docs/VERSIONEN.md](docs/VERSIONEN.md), das Datenbankschema in [docs/DATENBANK.md](docs/DATENBANK.md).

## Wie es entstanden ist

Im November 2026 in der Freizeit, gebaut mit einem KI-Assistenten als Programmierpartner. Idee, Anforderungen und die
Tests im Spiel kamen von mir, der Code entstand im Wechselspiel. Drei Dinge haben dabei geholfen:

- **Kleine Versionen mit Prüfliste:** Zu jeder Version gab es eine Liste, was im Spiel anzusehen ist. Was dabei
  auffiel, ging in die nächste. So kam heraus, dass ein Rabatt doppelt abgezogen wurde.
- **Zweimal rechnen:** Die Rechnung gibt es in Lua und getrennt davon in Python. Weichen die Ergebnisse ab, ist
  mindestens eine falsch.
- **Annahmen aufschreiben:** Was nicht belegt ist, steht als Annahme in der Dokumentation und nicht als Tatsache im Code.

Für die Veröffentlichung habe ich meine Spieldaten entfernt, zwei Teile des Codes neu geschrieben und die Lua-Tests auf
den aktuellen Stand gebracht.

## Herkunft

Welche Funktionen der Spiel-Client anbietet, habe ich an veröffentlichten Addons nachgesehen (Auctionator,
TradeSkillMaster, Mastercraft, Forever Fishing). Code, Datentabellen und Bilder daraus sind nicht enthalten. World of
Warcraft ist eine Marke von Blizzard Entertainment; dieses Projekt steht in keiner Verbindung zu Blizzard.
