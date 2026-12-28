-- Trockenlauf des ganzen Addons gegen eine nachgebildete Spielwelt (tests/spielwelt.lua).
-- Aufruf aus dem Projektordner:
--   luajit tests/test_smoke.lua
-- Durchgespielt wird ein Spieltag: einloggen, Berufe öffnen, Auktionshaus scannen, Taschen und Bank, kaufen und
-- verkaufen, angeln, alle Fenster öffnen. Es ersetzt keinen Test im Spiel.
local hier = arg and arg[0] and arg[0]:match("^(.*)[/\\][^/\\]*$") or "."
local welt = dofile(hier .. "/spielwelt.lua")

local passed, failed = 0, 0
local function eq(got, want, label)
    if got == want then
        passed = passed + 1
    else
        failed = failed + 1
        welt.zeige(("FEHLER  %s: erwartet %s, erhalten %s"):format(label, tostring(want), tostring(got)))
    end
end
local function ok(cond, label) eq(cond and true or false, true, label) end
local function hat(text, teil, label) ok(tostring(text):find(teil, 1, true), label .. " (" .. teil .. ")") end

local ICH = welt.guid
local ERZ, BARREN, HANDSCHUH, FLUSS, STAUB, ROBE, FADEN = 2770, 2840, 3000, 2880, 10940, 4000, 5555
local FISCH, GEBRATEN = 6289, 6290
welt.gegenstaende = {
    [ERZ] = { "Kupfererz", 5 }, [BARREN] = { "Kupferbarren", 10 }, [HANDSCHUH] = { "Kupferhandschuhe", 10000 },
    [FLUSS] = { "Schwaches Flussmittel", 25 }, [STAUB] = { "Seltsamer Staub", 0 }, [ROBE] = { "Seelengebundene Robe", 0 },
    [FISCH] = { "Langzahnschlammschnapper", 3 }, [GEBRATEN] = { "Gebratener Schlammschnapper", 40 },
}
welt.geladen[HANDSCHUH] = false -- diesen Gegenstand kennt der Client erst später

local BERGBAU = { id = 186, name = "Bergbau", rezepte = {
    { id = 2657, name = "Kupfer verhütten", out = BARREN, zutaten = { { ERZ, 1 } } },
} }
local SCHMIEDEN = { id = 164, name = "Schmiedekunst", rezepte = {
    { id = 9001, name = "Kupferhandschuhe", out = HANDSCHUH, zutaten = { { BARREN, 10 }, { STAUB, 1, art = 2 } } }, -- Staub: optional
    { id = 9002, name = "Kupferhelm", out = 4242, gelernt = false, quelle = "|cffffd100Lehrer:|r Testlehrer",
        zutaten = { { BARREN, 2 } } },
    { id = 9003, name = "Ohne Gegenstand", zutaten = { { STAUB, 2 } } },
    { id = 9004, name = "Unverkäufliche Robe", out = ROBE, zutaten = { { BARREN, 1 } } },
    { id = 9005, name = "Braucht Flussmittel", out = FLUSS, min = 2, max = 3,
        zutaten = { { BARREN, 1 }, { FADEN, 1, art = 0, pflicht = true } } },
} }
local KOCHEN = { id = 185, name = "Kochkunst", rezepte = {
    { id = 7751, name = "Gebratener Schlammschnapper", out = GEBRATEN, zutaten = { { FISCH, 1 } } },
} }

---------------------------------------------------------------------------
-- Laden und Einloggen
---------------------------------------------------------------------------
local ns, dateien = welt.LadeAddon(hier .. "/../addon/SellerProfit/")
eq(#dateien, 15, "die TOC-Datei nennt alle Module")
welt.Melde("ADDON_LOADED", "AnderesAddon")
eq(SellerProfitDB, nil, "ein fremdes Addon löst nichts aus")
welt.Melde("ADDON_LOADED", "SellerProfit")
welt.Melde("PLAYER_LOGIN")
local db = SellerProfitDB
eq(db.chars[ICH].name, "Tester", "Charakter gespeichert")
eq(ns.MarketKey(), "Testrealm|Horde", "ein Markt je Realm und Fraktion")
ok(SellerProfitMinimapButton, "Knopf an der Minikarte")
eq(#welt.fehler, 0, "Laden ohne Fehler")

-- Verteiler: ein unbekanntes Ereignis wird ausgelassen, ein fehlerhafter Empfänger hält die anderen nicht auf
eq(ns.On("GIBT_ES_NICHT", function() end), false, "unbekanntes Ereignis")
local angekommen = {}
eq(ns.On("TEST_EREIGNIS", function() error("Absicht") end), true, "bekanntes Ereignis")
ns.On("TEST_EREIGNIS", function(wert) angekommen[1] = wert end)
welt.Melde("TEST_EREIGNIS", 42)
eq(angekommen[1], 42, "der zweite Empfänger bekommt das Ereignis trotzdem, samt Wert")
ns.Listen("TEST_MELDUNG", function() error("Absicht") end)
ns.Listen("TEST_MELDUNG", function(a, b) angekommen[2] = a + b end)
ns.Fire("TEST_MELDUNG", 2, 3)
eq(angekommen[2], 5, "eigene Meldungen: dasselbe")
ns.Fire("NIEMAND_HOERT_ZU")
eq(#welt.fehler, 2, "beide Fehler wurden gemeldet")
welt.fehler = {}

---------------------------------------------------------------------------
-- Berufe lesen
---------------------------------------------------------------------------
welt.beruf = BERGBAU
welt.Melde("TRADE_SKILL_SHOW")
welt.Melde("TRADE_SKILL_LIST_UPDATE") -- zwei Ereignisse, ein Lesevorgang
welt.Warte(1)
local mein = db.recipes[ICH]
eq(mein[186].count, 1, "ein Verhüttungsrezept")
eq(mein[186].list[1].out, BARREN, "Verhütten ergibt Barren")
eq(mein[186].list[1].reagents[1].ids[1], ERZ, "aus Erz")

welt.beruf, welt.berufBereit = SCHMIEDEN, false
welt.Melde("TRADE_SKILL_SHOW")
welt.Warte(0.55)
eq(mein[164], nil, "Berufsfenster noch nicht bereit: nichts gespeichert")
welt.berufBereit = true
welt.Warte(5)
eq(mein[164].count, 4, "vier gelernte Rezepte")
eq(mein[164].unlearned, 1, "eines noch nicht gelernt")
local rezept = {}
for _, r in ipairs(mein[164].list) do rezept[r.id] = r end
eq(#rezept[9001].reagents, 1, "ein optionaler Zusatz zählt nicht als Zutat")
eq(#rezept[9005].reagents, 2, "eine erforderliche Sonderzutat zählt")
eq(rezept[9005].yield, 2, "gerechnet wird mit der sicheren Mindestausbeute")
eq(rezept[9002].source, "Lehrer: Testlehrer", "Herkunft ohne Farbcodes")

welt.berufFremd = true
welt.beruf = { id = 333, name = "Fremd", rezepte = BERGBAU.rezepte }
welt.Melde("TRADE_SKILL_SHOW")
welt.Warte(5)
eq(mein[333], nil, "der verlinkte Beruf eines anderen Spielers wird nicht gespeichert")
welt.berufFremd = false

welt.beruf = KOCHEN
welt.Melde("TRADE_SKILL_SHOW")
welt.Warte(5)
eq(mein[185].count, 1, "Kochkunst gespeichert")

---------------------------------------------------------------------------
-- Auktionshaus, Schritt 1: Überblick
---------------------------------------------------------------------------
ns.StartScan()
hat(welt.LetzteZeile(), "zuerst das Auktionshaus", "kein Scan ohne offenes Auktionshaus")
welt.Melde("AUCTION_HOUSE_SHOW")
welt.ahBereit = false
ns.StartScan()
welt.Warte(1)
eq(#welt.ahAnfragen, 0, "gedrosselt: die Anfrage wartet")
welt.ahBereit = true
welt.Warte(0.5)
eq(#welt.ahAnfragen, 1, "Anfrage geschickt, sobald das Auktionshaus bereit ist")
eq(welt.ahAnfragen[1].searchString, "", "leere Suche")

local E = welt.Eintrag
welt.ahSeite, welt.ahVoll = { E(BARREN, 600, 120), E(HANDSCHUH, 20000, 3) }, false
welt.Melde("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
eq(welt.ahWeitere, 1, "nächste Seite angefragt")
ok(ns.IsScanning(), "der Scan läuft noch")
welt.ahVoll = true
welt.ahAngebote = { [ERZ] = { { 500, 20 }, { 510, 80 }, { 900, 200 } }, [BARREN] = { { 600, 100 }, { 700, 20 } } }
welt.Melde("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", { E(ERZ, 500, 300), E(7000, 900, 2, 20), E(7000, 800, 5, 25), E(8000, 0, 5) })
local markt = db.markets["Testrealm|Horde"]
eq(markt.items, 4, "vier Gegenstände")
eq(markt.prices[7000].p, 800, "niedrigster Preis über die Varianten")
eq(markt.prices[7000].n, 7, "Menge über die Varianten")
eq(markt.prices[8000], nil, "ein Eintrag ohne Preis fällt weg")
eq(db.snapshots[1].data, "2770:500:300;2840:600:120;3000:20000:3;7000:800:7", "Schnappschuss-Text")

-- Schritt 2: Preisstufen der gelisteten Materialien
ok(ns.IsScanning(), "danach werden die Preisstufen gelesen")
hat(ns.ScanProgress(), "Preisstufen", "Fortschritt")
welt.BeantworteEinzelsuchen()
ok(not ns.IsScanning(), "Scan fertig")
eq(markt.prices[ERZ].tiers[2][1], 510, "zweite Preisstufe beim Erz")
eq(db.snapshots[1].tierItems, 2, "Stufen für zwei Materialien")
eq(db.snapshots[1].tiersComplete, true, "Abfrage vollständig")
welt.Warte(60)
eq(#db.snapshots, 1, "abgelaufene Wartezeiten ändern nichts")

---------------------------------------------------------------------------
-- Bewertung
---------------------------------------------------------------------------
local function Bewerte()
    local rows, total = ns.BuildResults()
    local nach = {}
    for _, r in ipairs(rows) do nach[r.recipe.id] = r end
    return nach, total, rows
end
local r, gesamt = Bewerte()
eq(gesamt, 7, "sieben Rezepte insgesamt")
eq(r[9001].sellUnknown, true, "Händlerpreis des Handschuhs noch nicht geladen")
eq(r[9001].profitBest, nil, "ohne Händlerpreis kein erfundener Gewinn")
eq(welt.angefordert[HANDSCHUH], 1, "die Daten wurden genau einmal angefordert")

SlashCmdList["SELLERPROFIT"]("")
local fenster = SellerProfitFrame
ok(fenster and fenster:IsShown(), "Hauptfenster offen")
welt.geladen[HANDSCHUH] = nil
welt.Melde("GET_ITEM_INFO_RECEIVED", HANDSCHUH, true)
welt.Warte(2)
r = Bewerte()
eq(r[9001].revenue, 10000, "Händlererlös")
eq(r[9001].profitBuy, 4000, "Gewinn mit gekauften Barren (10 x 600)")
eq(r[9001].profitBest, 5000, "Gewinn über Erz und Verhütten (10 x 500)")
ok(r[9001].batch and r[9001].batch.crafts > 1, "lohnt sich für mehr als eine Herstellung")
eq(r[2657].profitBuy, 10 - 500, "Verhütten allein: Verlust beim Händler")
eq(r[9005].profitBest, nil, "eine Zutat ohne Preis: unvollständig")
eq(r[9002].recipe.unlearned, true, "das nicht gelernte Rezept wird mit bewertet")

-- Fenster: Zeilen, Auswahl, Verkaufsweg, Rechnung im Tooltip
local function Zeilen()
    local sichtbar = {}
    for _, f in ipairs(welt.fenster) do
        if f.cells and f.res and f:IsShown() then sichtbar[#sichtbar + 1] = f end
    end
    return sichtbar
end
eq(#Zeilen(), 4, "vier Zeilen (Rezepte, die ein Händler ankauft)")
eq(Zeilen()[1].res.recipe.id, 9001, "der höchste Gewinn steht oben")
hat(fenster.status:GetText(), "1 mit Gewinn", "Statuszeile")
hat(fenster.missing:GetText(), "Gegenstand 5555 (1)", "die fehlende Zutat wird genannt")
Zeilen()[1].skripte.OnEnter(Zeilen()[1])
hat(welt.Tooltip(), "Kupfererz", "Tooltip nennt das Erz")
hat(welt.Tooltip(), "Lohnt sich für", "Tooltip nennt die Stückzahl")
hat(Zeilen()[1].cells.note:GetText(), "Kupferbarren", "Hinweis: Barren selbst herstellen")
welt.Klick(fenster.filter)
eq(fenster.filter.label:GetText(), "Zeige: nur Gewinn", "Auswahl: nur Gewinn")
eq(#Zeilen(), 1, "eine Zeile mit Gewinn")
for _ = 1, 4 do welt.Klick(fenster.filter) end
eq(fenster.filter.label:GetText(), "Zeige: alle", "Auswahl einmal herum")
welt.Klick(fenster.route)
hat(fenster.missing:GetText(), "nur, wenn es sich", "Verkauf im AH: der Vorbehalt steht dabei")
welt.Klick(fenster.route)
fenster.skripte.OnMouseWheel(fenster, -1)
fenster.skripte.OnMouseWheel(fenster, 1)

-- Einkaufszettel
welt.Klick(Zeilen()[1])
local zettel = SellerProfitShoppingFrame
ok(zettel and zettel:IsShown(), "Einkaufszettel offen")
hat(zettel.title:GetText(), "Kupferhandschuhe", "für das angeklickte Rezept")
eq(zettel.list[1].itemID, ERZ, "zu kaufen ist Erz")
hat(zettel.lines[2]:GetText(), "Kupfer verhütten", "erst verhütten")
zettel:Hide()

---------------------------------------------------------------------------
-- Händlerware
---------------------------------------------------------------------------
welt.haendler = {
    { id = FADEN, info = { price = 100, stackCount = 5, numAvailable = -1 } },             -- 20 je Stück
    { id = 6666, info = { price = 100, stackCount = 1, numAvailable = 3 } },               -- begrenzter Vorrat
    { id = 7777, info = { price = 100, stackCount = 1, numAvailable = -1, hasExtendedCost = true } },
}
welt.Melde("MERCHANT_SHOW")
welt.Warte(1)
eq(db.vendorBuy[FADEN], 20, "Händlerpreis je Stück")
eq(db.vendorBuy[6666], nil, "begrenzter Vorrat zählt nicht")
eq(db.vendorBuy[7777], nil, "Sonderwährung zählt nicht")
r = Bewerte()
eq(r[9005].buy.cost, 600 + 20, "mit dem Händlerpreis ist die Rechnung vollständig")

---------------------------------------------------------------------------
-- Bestand: Taschen laufend, Bank nur bei offenem Bankfenster
---------------------------------------------------------------------------
welt.taschen = { { BARREN, 12 }, { BARREN, 5 }, { ERZ, 3 } }
welt.bank = { { BARREN, 20 } }
welt.Melde("BAG_UPDATE_DELAYED")
welt.Melde("BAG_UPDATE_DELAYED")
welt.Warte(1)
eq(db.inventory[ICH].bags[BARREN], 17, "zwei Stapel zusammengezählt")
eq(db.inventory[ICH].bank, nil, "die Bank ist zu und bleibt ungelesen")
eq(ns.Owned(BARREN), 17, "Bestand ohne Bank")
welt.Melde("BANKFRAME_OPENED")
welt.Warte(1)
eq(ns.Owned(BARREN), 37, "Bestand mit Bank")
welt.Melde("BANKFRAME_CLOSED")
welt.bank = {}
welt.Melde("BAG_UPDATE_DELAYED")
welt.Warte(1)
eq(ns.Owned(BARREN), 37, "bei geschlossener Bank gilt ihr letzter Stand")
db.chars["Player-1-00000002"] = { name = "Zweitchar", realm = "Testrealm", faction = "Horde" }
db.chars["Player-2-00000003"] = { name = "Anderswo", realm = "Zweitrealm", faction = "Horde" }
db.inventory["Player-1-00000002"] = { bags = { [BARREN] = 40 } }
db.inventory["Player-2-00000003"] = { bags = { [BARREN] = 999 } }
welt.Melde("BAG_UPDATE_DELAYED")
welt.Warte(1)
eq(ns.Owned(BARREN), 77, "alle Charaktere dieses Markts, keiner von einem anderen Realm")
eq(ns.OwnedBy(BARREN)[1].name, "Zweitchar", "wer am meisten hat, zuerst")
eq(#ns.OwnedBy(BARREN), 2, "zwei Besitzer")
ok(ns.HasInventory(), "es gibt einen Bestand")
r = Bewerte()
eq(r[9001].stock.crafts, 8, "aus 77 Barren und 3 Erz: acht Paar Handschuhe ohne Zukauf")

---------------------------------------------------------------------------
-- Kontobuch: kaufen im AH, verkaufen beim Händler, Abrechnung aus der Post
---------------------------------------------------------------------------
welt.geld = 100000
C_AuctionHouse.StartCommoditiesPurchase(ERZ, 10)
welt.Melde("COMMODITY_PRICE_UPDATED", 500, 5000)
C_AuctionHouse.ConfirmCommoditiesPurchase(ERZ, 10)
eq(#db.ledger, 0, "vor der Bestätigung des Spiels wird nichts gebucht")
welt.geld = 95000
welt.Melde("COMMODITY_PURCHASE_SUCCEEDED")
welt.Melde("COMMODITY_PURCHASED") -- manche Clients melden beides
eq(#db.ledger, 1, "der Kauf zählt einmal")
eq(db.ledger[1].c, 5000, "zum genannten Preis")

welt.Melde("MERCHANT_SHOW")
welt.Warte(1)
welt.taschen, welt.geld = { { BARREN, 12 }, { ERZ, 3 } }, 95050 -- fünf Barren zu 10 c verkauft
welt.Melde("BAG_UPDATE_DELAYED")
welt.Warte(1)
eq(db.ledger[2].k, "vendor", "Verkauf beim Händler gebucht")
eq(db.ledger[2].q, 5, "fünf Barren")
welt.taschen, welt.geld = { { BARREN, 10 } }, 95900 -- Betrag passt nicht zum Händlerwert
welt.Melde("PLAYER_MONEY")
welt.Warte(1)
eq(#db.ledger, 2, "passt der Betrag nicht, wird nichts gebucht")
welt.Melde("MERCHANT_CLOSED")

MailFrame:Show()
welt.post = { { art = "seller", name = "Kupferhandschuhe", betrag = 20000, gebuehr = 1000, menge = 1, tage = 29.5 } }
welt.Melde("MAIL_INBOX_UPDATE")
welt.Warte(1)
welt.Melde("MAIL_INBOX_UPDATE")
welt.Warte(1)
eq(#db.ledger, 3, "dieselbe Abrechnung zählt einmal")
eq(db.ledger[3].i, HANDSCHUH, "die Abrechnung nennt nur den Namen, das Addon findet den Gegenstand")
local summe = ns.LedgerTotals()
eq(summe.net, 20000 - 1000 + 50 - 5000, "Ergebnis nach Gebühr")
welt.gegenstaende[8123] = { "Späte Ware", 7 } -- verkauft, bevor das Addon den Gegenstand kennt
welt.post = { { art = "seller", name = "Späte Ware", betrag = 900, gebuehr = 45, menge = 1, tage = 30 } }
welt.Melde("MAIL_INBOX_UPDATE")
welt.Warte(1)
eq(db.ledger[4].i, nil, "ein unbekannter Name bleibt ohne Gegenstand")
ns.ItemInfo(8123)
SlashCmdList["SELLERPROFIT"]("bilanz")
eq(SellerProfitLedgerFrame.rowFrames[1].icon.datei, "gegenstand:8123", "die Bilanz ordnet ihn nachträglich zu")
SellerProfitLedgerFrame:Hide()

---------------------------------------------------------------------------
-- Angeln und Kochen
---------------------------------------------------------------------------
welt.gebiet, welt.untergebiet = "Brachland", "Oase"
welt.Fange({ { FISCH, 1 } })
welt.Fange({ { FISCH, 2 } }, 20)
local ort = db.fishing.zones["Brachland|Oase"]
eq(ort.n, 2, "zwei Fänge, jeder einmal (LOOT_READY und LOOT_OPENED)")
eq(ort.items[FISCH], 3, "drei Fische")
welt.angelbeute = false
welt.beute = { { ERZ, 9 } }
welt.Melde("LOOT_READY")
welt.Melde("LOOT_CLOSED")
eq(ort.n, 2, "die Beute eines Gegners zählt nicht")
welt.angelbeute = true

---------------------------------------------------------------------------
-- Alle Fenster öffnen
---------------------------------------------------------------------------
local offen = {
    farm = "SellerProfitFarmFrame", angeln = "SellerProfitFishFrame", kochen = "SellerProfitCookFrame",
    bilanz = "SellerProfitLedgerFrame", boni = "SellerProfitBonusFrame",
}
for befehl, name in pairs(offen) do
    SlashCmdList["SELLERPROFIT"](befehl)
    local f = _G[name]
    ok(f and f:IsShown(), "/sprofit " .. befehl .. " öffnet sein Fenster")
    for _, zeile in ipairs(f and f.kinder or {}) do
        if zeile.entry and zeile.skripte.OnEnter then
            zeile.skripte.OnEnter(zeile)
            ok(#GameTooltip.zeilen > 2, "Tooltip in " .. befehl)
            break
        end
    end
end
SlashCmdList["SELLERPROFIT"]("kochen")
local koch = SellerProfitCookFrame
hat(koch.lines[1]:GetText(), "1 Kochrezepte (1 gelernt), bei 1", "Kochen kennt den gefangenen Fisch")
hat(koch.kinder and koch.rowFrames[1].cells.place:GetText(), "Oase, Brachland", "und wo er gefangen wurde")
ok(not SellerProfitFrame:IsShown(), "es ist immer nur ein Hauptfenster offen")
welt.Klick(SellerProfitMinimapButton)
ok(not koch:IsShown(), "Linksklick an der Minikarte schließt es")
welt.Klick(SellerProfitMinimapButton, "RightButton")
ok(SellerProfitFishFrame:IsShown(), "Rechtsklick öffnet das Angeln")
SlashCmdList["SELLERPROFIT"]("minimap")
ok(not SellerProfitMinimapButton:IsShown(), "der Knopf lässt sich ausblenden")

SlashCmdList["SELLERPROFIT"]("koch 5")
eq(ns.BonusRank("chef"), 5, "Rang per Chat-Befehl")
SlashCmdList["SELLERPROFIT"]("koch 99")
eq(ns.BonusRank("chef"), 5, "höchstens Rang 5")
local kochzeile = ns.CookingResults()[1]
eq(kochzeile.revenue, 60, "Meisterkoch 5: im Schnitt eineinhalb Stück zu 40 c")

---------------------------------------------------------------------------
-- Zweiter Scan ohne Erz, danach Abbrüche: es wird nie etwas Halbes gespeichert
---------------------------------------------------------------------------
welt.Warte(10)
ns.StartScan()
welt.Warte(0.1)
welt.ahSeite, welt.ahAngebote = { E(BARREN, 650, 4) }, { [BARREN] = { { 650, 4 } } }
welt.Melde("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
welt.BeantworteEinzelsuchen()
eq(markt.prices[ERZ].gone, true, "Erz ist nicht mehr gelistet")
eq(ns.BuyOffer(ERZ), nil, "und hat keinen Kaufpreis")
eq(ns.LastSeenPrice(ERZ), 500, "der letzte gesehene Preis bleibt zur Anzeige")
eq(markt.prices[BARREN].drop, 120, "Abgang seit dem vorigen Scan (geschätzt)")
r = Bewerte()
eq(r[9001].profitBest, 10000 - 6500, "nur noch Barren kaufen")
eq(r[9001].best.short, true, "zu wenig Barren gelistet")

local vorher, scans = markt.lastScan, #db.snapshots
ns.StartScan()
welt.Warte(60)
hat(welt.LetzteZeile(), "nicht geantwortet", "keine Antwort")
ns.StartScan()
welt.Warte(0.1)
C_AuctionHouse.SendBrowseQuery({ searchString = "Kupfer" })
hat(welt.LetzteZeile(), "andere Suche", "eine andere Suche bricht ab")
ns.StartScan()
welt.Warte(0.1)
welt.ahSeite = {}
welt.Melde("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
hat(welt.LetzteZeile(), "ohne Ergebnis", "leere Antwort")
ns.StartScan()
welt.Warte(0.1)
welt.Melde("AUCTION_HOUSE_CLOSED")
hat(welt.LetzteZeile(), "geschlossen", "Auktionshaus geschlossen")
ok(not ns.IsScanning(), "kein Scan läuft mehr")
eq(markt.lastScan, vorher, "die Preise sind unverändert")
eq(#db.snapshots, scans, "kein zusätzlicher Schnappschuss")

---------------------------------------------------------------------------
-- Realm-Name fehlt (im Spiel beobachtet): der bekannte Name wird übernommen
---------------------------------------------------------------------------
db.chars["Player-2-00000003"], db.inventory["Player-2-00000003"] = nil, nil
welt.realm = ""
welt.Melde("PLAYER_LOGIN")
eq(ns.realm, "Testrealm", "Realm-Name von einem bekannten Charakter")
welt.realm = "Testrealm"

SlashCmdList["SELLERPROFIT"]("status")
hat(welt.LetzteZeile(), "Letzter AH-Scan", "/sprofit status")
SlashCmdList["SELLERPROFIT"]("hilfe")
hat(welt.LetzteZeile(), "/sprofit status", "unbekannter Befehl: Hilfe")
eq(#welt.fehler, 0, "kein Lua-Fehler im ganzen Lauf" .. (welt.fehler[1] and (": " .. welt.fehler[1]) or ""))

welt.zeige(("%d Prüfungen bestanden, %d fehlgeschlagen"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
