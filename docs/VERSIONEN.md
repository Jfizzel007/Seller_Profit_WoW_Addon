# Versionen

| Version | Neu | Im Spiel getestet |
|---|---|---|
| 0.1 | Rezepte lesen, Überblick-Scan im Auktionshaus, Gewinnliste | ja |
| 0.2 | Preisstufen je Material, „Lohnt sich für" | ja, 18.11.2026: Überblick in rund 27 Sekunden, 132 Materialien in 98 Sekunden; die Werte stimmten mit der Nachrechnung in Python überein |
| 0.3 | Bestand aus Taschen und Bank | ja, 18.11.2026, drei Charaktere |
| 0.4 | noch nicht gelernte Rezepte, Verkauf im Auktionshaus, Fenster „Farm" | ja, 18.11.2026: 566 nicht gelernte Rezepte gelesen, alle Ansichten geprüft |
| 0.5 | Einkaufszettel, Bilanz mit Kontobuch | ja, 21.11.2026: die Einträge passten zu den Abrechnungen |
| 0.5.1 | Ersatz für einen fehlenden Realm-Namen (siehe unten) | am 22.11.2026 fiel auf, dass das nicht reichte |
| 0.6 | Vermächtnis-Boni, zwei neue Spalten im Farm-Fenster | ja, 22.11.2026 |
| 0.7.0 | einheitliches Aussehen, Reiter, Knopf an der Minikarte, Fenster „Angeln" | ja, 22.11.2026, außer dem Mitzählen der Angelfänge |
| 0.7.1 | Feilschen wird nicht mehr umgerechnet, Korrekturen an der Darstellung | ja, zusammen mit 0.8.0 |
| 0.8.0 | Fenster „Kochen" mit Fundort der Zutat | ja |
| 0.8.1 | Bestand (`Inventory.lua`) und Ereignisverteiler (`Core.lua`) neu geschrieben; die Bilanz ordnet Verkäufe nachträglich zu; Lua-Tests für alle Module; Beispieldaten | noch nicht |

## Zwei Fehler, die erst das Spiel gezeigt hat

**Der Realm-Name fehlte.** Am 21.11.2026 lieferte der Client statt des Realm-Namens einen leeren Text. Das Addon legte
daraufhin einen zweiten, namenlosen Markt an. Version 0.5.1 übernahm den Namen von einem bekannten Charakter. Am
nächsten Tag hatten sich aber alle Charaktere einmal ohne Namen eingeloggt, und keiner trug ihn mehr. Seit 0.7 kommt
der Name in diesem Fall aus den gespeicherten Märkten und Scans, sofern er dort eindeutig ist.

**Der Rabatt wurde doppelt abgezogen.** Der Bonus „Feilschen" senkt die Preise der Händler. Das Addon zog ihn vom
gespeicherten Preis ab, obwohl der Händler ihn schon gewährt hatte: Ein Faden stand mit 81 statt 90 Kupfer auf dem
Einkaufszettel. Seit 0.7.1 gilt der Preis so, wie ihn der Händler zuletzt gezeigt hat.
