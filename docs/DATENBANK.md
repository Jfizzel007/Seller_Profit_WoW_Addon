# Preisverlaufs-Datenbank: Schema und Export-/Import-Spezifikation

Stand: Schema-Version 6 (2: Preisstufen, 3: Bestand, 4: noch nicht gelernte Rezepte, 5: eigene Käufe und
Verkäufe, 6: Angelfänge), Schnappschuss-Format 1. Eine ältere Datenbank wird
beim nächsten Start des Importers automatisch umgestellt; vorhandene Daten bleiben erhalten.

## Ablauf

1. Das Addon legt jeden vollständigen AH-Scan als Schnappschuss in `SellerProfitDB.snapshots` ab (höchstens die letzten 30).
2. Das Spiel schreibt `SellerProfit.lua` beim Ausloggen, Beenden oder `/reload` nach
   `_forever_\WTF\Account\<Account>\SavedVariables\`.
3. Der Importer (`tools\sp_import.py`, Python 3 ohne Zusatzpakete) liest diese Datei **nur lesend** und überträgt
   neue Daten in `data\sellerprofit.db` (SQLite). Er verändert weder die Spieldatei noch das Addon.

Das Addon selbst öffnet keine Dateien und keine Datenbank.

## Export: was das Addon speichert

| Feld in `SellerProfitDB` | Inhalt |
|---|---|
| `snapshots[i]` | `v` Format, `t` Unix-Zeit des Scans, `market` „Realm\|Fraktion", `realm`, `faction`, `complete`, `items` Anzahl Gegenstände, `variants` Anzahl Einträge vor dem Zusammenfassen, `data` |
| `snapshots[i].data` (Format 1) | `itemID:Mindestpreis:Menge;…`, nach itemID sortiert. Preis in Kupfer pro Stück, Menge = alles, was gelistet war. Varianten eines Gegenstands (Stufe, Suffix) sind zusammengefasst: niedrigster Preis, Summe der Mengen. |
| `snapshots[i].tiers` (ab Addon 0.2, optional) | Preisstufen der Materialien: `itemID=Preis*Menge,Preis*Menge;…`, je Gegenstand günstigste Stufe zuerst, höchstens 40 Stufen. Ein `+` am Ende eines Gegenstands: es gab weitere Angebote, die nicht gelesen wurden. Dazu `tierItems` (Anzahl) und `tiersComplete` (`false`: die Abfrage wurde abgebrochen, es fehlen Materialien). |
| `chars[GUID]` | `name`, `realm`, `faction`, `seen` |
| `recipes[GUID][BerufsID]` | `name`, `scanned`, `count`, `list` mit je `id`, `name`, `out`, `yield`, `yieldMax`, `reagents = { { ids = {…}, qty } }`, `odd` |
| `itemCache` | `key` „Build\|Sprache", `items[itemID] = { n = Name, s = Händler-Verkaufspreis }` |
| `vendorBuy[itemID]` | Stückpreis, den ein Händler verlangt hat |
| `ledger[i]` (ab Addon 0.5) | eigene Käufe und Verkäufe: `id` laufende Nummer, `t` Zeitpunkt, `k` = `buy` (Kauf im AH), `sale` (Verkauf im AH) oder `vendor` (Verkauf beim Händler), `i` Item-ID (kann fehlen), `n` Name (bei AH-Verkäufen), `q` Menge, `c` Kupfer (bezahlt bzw. erlöst, beim AH-Verkauf vor Gebühr), `f` AH-Gebühr, `ch` GUID. Höchstens die letzten 5000 Einträge. |
| `inventory[GUID]` (ab Addon 0.3) | `bags = { [itemID] = Stück }`, `bagsAt`, `bank = { [itemID] = Stück }`, `bankAt`. Die Bank wird nur gelesen, während sie offen ist; fehlt `bank`, wurde sie bei diesem Charakter noch nie gelesen. |
| `fishing.zones["Gebiet\|Untergebiet"]` (ab Addon 0.7) | gezählte Angelfänge als laufende Summen: `zone`, `sub`, `map` (Karten-ID, kann fehlen), `n` Fänge, `lure` Fänge mit aktivem Köder, `q` Summe der eingestellten Ködermeister-Ränge über die Fänge mit Köder, `secs` gemessene Angelzeit in Sekunden, `nt` Fänge in dieser Zeit, `first` / `last` Zeitpunkte, `items = { [itemID] = Stück }` |
| `ui` (ab Addon 0.7) | Fensterposition und Minikarten-Knopf. Wird nicht importiert. |
| `settings` (ab Addon 0.6) | eingestellte Vermächtnis-Ränge (`chef`, `lure`). **Der Importer übernimmt sie nicht:** Meisterkoch lässt sich auf dem PC mit `--meisterkoch` einrechnen. Dateien aus 0.6.0/0.7.0 enthalten zusätzlich `settings.haggle` und `vendorSeen` (Feilschen); beides wird ignoriert und ab 0.7.1 vom Addon entfernt – `vendor_buy` enthält den Preis so, wie ein Händler ihn gezeigt hat. |

Es werden nur vollständige Scans gespeichert; ein abgebrochener Scan hinterlässt keinen Schnappschuss.

## Schema

```sql
meta(key PRIMARY KEY, value)                      -- schema_version

market(market_id PRIMARY KEY, realm, faction, UNIQUE(realm, faction))

item(item_id PRIMARY KEY, name, vendor_sell, game_build, updated_at)
     -- vendor_sell: Kupfer pro Stück, 0 = kein Händler kauft es, NULL = unbekannt

scan(scan_id PRIMARY KEY, market_id, scanned_at, day, complete, item_count, variant_count,
     format, imported_at, tier_items, tiers_complete, UNIQUE(market_id, scanned_at))
     -- scanned_at: Unix-Zeit; day: Kalendertag des PCs (JJJJ-MM-TT)
     -- tier_items: Materialien mit Preisstufen (NULL: keine); tiers_complete: 0 = Abfrage abgebrochen

scan_price(scan_id, item_id, min_price, quantity, tier_state, PRIMARY KEY(scan_id, item_id))
     -- ein Gegenstand, der in einem vollständigen Scan fehlt, war nicht gelistet
     -- tier_state: NULL = keine Preisstufen, 1 = alle Angebote gelesen, 0 = nur ein Teil

scan_tier(scan_id, item_id, unit_price, quantity, PRIMARY KEY(scan_id, item_id, unit_price))
     -- Preisstufen: so viele Stück gab es zu diesem Stückpreis

daily_price(market_id, item_id, day, listed_scans, day_scans, price_min, price_max, price_avg,
            price_last, qty_min, qty_max, qty_last, PRIMARY KEY(market_id, item_id, day))

character(char_guid PRIMARY KEY, name, realm, faction, last_seen)

recipe(recipe_id PRIMARY KEY, name, profession_id, profession, output_item_id, yield_min, yield_max, odd, source)
     -- source: woher man ein noch nicht gelerntes Rezept bekommt (Text des Spiels, falls vorhanden)
recipe_reagent(recipe_id, slot, alt, item_id, quantity, PRIMARY KEY(recipe_id, slot, alt))
     -- alt > 1: gleichwertige Alternative derselben Zutat
character_recipe(char_guid, recipe_id, scanned_at, learned, PRIMARY KEY(char_guid, recipe_id))
     -- learned = 0: das Berufsfenster führt das Rezept auf, der Charakter hat es aber noch nicht gelernt

vendor_buy(item_id PRIMARY KEY, unit_price, updated_at)

inventory(char_guid, place, item_id, quantity, updated_at, PRIMARY KEY(char_guid, place, item_id))
     -- place: 'bags' oder 'bank'. Je Charakter und Ort wird der Stand beim Import ersetzt; ein Ort, der
     -- in der Spieldatei fehlt, behält seinen alten Stand. Es gibt keinen Verlauf des Bestands.

trade(trade_id PRIMARY KEY, market_id, item_id, happened_at, quantity, unit_price, kind, evidence, note,
      total, fee, char_guid, item_name, source_id)
     -- kind: 'buy', 'sale', 'vendor_sale'; evidence: siehe „Verkäufe"
     -- total: bezahlt bzw. erlöst (beim AH-Verkauf vor Gebühr); fee: AH-Gebühr
     -- unit_price: was je Stück geflossen ist (beim AH-Verkauf nach Gebühr)
     -- item_id = 0: nur der Name (item_name) ist bekannt
     -- source_id: laufende Nummer im Addon; zusammen mit happened_at eindeutig (keine Duplikate)

fishing_zone(zone_key PRIMARY KEY, zone, subzone, map_id, catches, bonus_q, lure_catches, seconds,
             timed_catches, first_at, last_at, updated_at)
     -- ein Angelgebiet ("Gebiet|Untergebiet"); catches: gezählte Fänge; bonus_q: Summe der Ködermeister-Ränge
     -- über die Fänge mit Köder (Wert je Fang ohne Bonus = Wert aller Stücke / (catches + bonus_q / 4));
     -- seconds / timed_catches: gemessene Angelzeit und Fänge darin
fishing_item(zone_key, item_id, quantity, PRIMARY KEY(zone_key, item_id))
     -- so viele Stück dieses Gegenstands wurden in dem Gebiet gefangen
```

## Import-Regeln

- **Keine Duplikate:** Ein Scan ist durch Markt und Zeitpunkt eindeutig. Wird dieselbe Datei erneut eingelesen,
  werden bekannte Scans übersprungen.
- **Alles oder nichts:** Ein Importlauf ist eine Transaktion. Bei einem Fehler bleibt die Datenbank unverändert.
- **Stammdaten** (Gegenstände, Charaktere, Rezepte, Händlerpreise) werden auf den neuesten Stand gebracht; die
  Rezepte eines Charakters werden durch seinen aktuellen Stand ersetzt.
- **Fehlender Realm-Name:** Am 21.11.2026 speicherte das Addon (bis 0.5.0) Scans und Charaktere mit leerem
  Realm-Namen, weil der Client keinen lieferte. Ein Charakter bekommt beim Import den Namen, den ein anderer
  Charakter mit derselben Realm-Kennung in der GUID trägt. Ein Scan wird zugeordnet, wenn für seine Fraktion
  genau ein Realm bekannt ist; sonst wird er übersprungen. Jede Zuordnung erscheint als Hinweis.
- **Angelfänge:** Das Addon führt je Gebiet laufende Summen; es gibt keinen Verlauf einzelner Fänge. Beim
  Import ersetzt der Stand der Spieldatei den gespeicherten – außer die Spieldatei zählt weniger Fänge als
  gespeichert (das Addon wurde zurückgesetzt): dann bleibt der gespeicherte Stand, und es gibt einen Hinweis.
- **Unbekanntes Format:** Ein Schnappschuss mit anderem `v` als 1 wird nicht importiert und gemeldet.
- **Plausibilität:** Stimmt die Zahl der gelesenen Einträge nicht mit `items` überein, wird das gemeldet.

## Tagesaggregate

Für jeden Markt und Tag, an dem neue Scans dazukamen, wird `daily_price` neu berechnet – nur aus vollständigen Scans:

| Spalte | Bedeutung |
|---|---|
| `day_scans` | vollständige Scans an diesem Tag |
| `listed_scans` | in wie vielen davon der Gegenstand gelistet war |
| `price_min` / `price_max` / `price_avg` | niedrigster, höchster und mittlerer Mindestpreis des Tages |
| `price_last`, `qty_last` | Werte des letzten Scans, in dem er gelistet war |
| `qty_min` / `qty_max` | kleinste und größte gelistete Menge |

## Datenlücken

- Tage ohne Scan haben keine Zeile in `daily_price`. Auswertungen dürfen dazwischen nicht stillschweigend
  auffüllen.
- `listed_scans < day_scans` heißt: zeitweise nicht gelistet.
- Der Abstand zwischen Scans ist unregelmäßig; `scan.scanned_at` gibt den genauen Zeitpunkt.

## Verkäufe

Ein verschwundenes Angebot ist kein bestätigter Verkauf (es kann abgelaufen, zurückgezogen oder neu eingestellt
worden sein). `trade.evidence` hält deshalb fest, wie sicher ein Eintrag ist:

| `evidence` | Bedeutung |
|---|---|
| `confirmed` | eigene Transaktion, vom Spiel bestätigt (eigener Kauf, eigener Verkauf, Verkauf an Händler) |
| `observed` | im Spiel direkt beobachtet |
| `estimated` | aus Mengenänderungen zwischen Scans geschätzt |

Ab Addon 0.5 schreibt das Kontobuch die eigenen Käufe und Verkäufe mit; sie landen als `confirmed` in `trade`.
`observed` und `estimated` werden bisher nicht gespeichert: der „Abgang" zwischen zwei Scans wird bei Bedarf
aus `scan_tier` berechnet (`tools\sp_farm.py`) und ist ausdrücklich eine Schätzung.

## Speicherbedarf

Ein Scan hat rund 6600 Gegenstände: etwa 90 KB als Text im Addon. Gemessen am 18.11.2026 belegten drei Scans
samt Index und Tagesaggregat 0,9 MB, also rund 0,3 MB je Scan. Bei fünf Scans am Tag wären das etwa
550 MB im Jahr. Wird das zu viel, können alte Einzel-Scans gelöscht werden; die Tagesaggregate bleiben dann
als Verlauf erhalten. Das Löschen ist noch nicht eingebaut.
