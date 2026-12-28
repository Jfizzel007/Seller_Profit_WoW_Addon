-- Tests fuer die Rechenlogik (Calc.lua). Aufruf aus dem Projektordner SellerProfit:
--   luajit tests\test_calc.lua
local here = arg and arg[0] and arg[0]:match("^(.*)[/\\][^/\\]*$") or "."
local path = here .. "/../addon/SellerProfit/Calc.lua"
local chunk = assert(loadfile(path))
local ns = {}
chunk("SellerProfit", ns)
local Calc, Codec = ns.Calc, ns.Codec

local passed, failed = 0, 0
local function eq(got, want, label)
    if got == want then
        passed = passed + 1
    else
        failed = failed + 1
        print(("FEHLER  %s: erwartet %s, erhalten %s"):format(label, tostring(want), tostring(got)))
    end
end

-- Kontext aus einfachen Tabellen: prices[itemID] = Stueckpreis oder { unit, avail, src }, sells[itemID] = Haendlerpreis
local function Ctx(prices, sells, recipes)
    local makers = {}
    for _, r in ipairs(recipes or {}) do
        if r.out then
            makers[r.out] = makers[r.out] or {}
            table.insert(makers[r.out], r)
        end
    end
    return {
        buy = function(id)
            local p = prices[id]
            if type(p) == "number" then return { unit = p, src = "ah" } end
            return p
        end,
        sell = function(id) return sells[id] end,
        makers = makers,
    }
end
local function R(id, name, out, yield, ...)
    local reagents = {}
    for _, rg in ipairs({ ... }) do
        reagents[#reagents + 1] = { ids = type(rg[1]) == "table" and rg[1] or { rg[1] }, qty = rg[2] }
    end
    return { id = id, name = name, out = out, yield = yield, reagents = reagents }
end

local ORE, BAR, GLOVE, ROD, SWORD, FLUX = 2770, 2840, 100, 200, 300, 2880

---------------------------------------------------------------------------
-- 1. Das Beispiel: Handschuh (1g beim Haendler) aus 10 Kupferbarren.
--    10 Barren = 60s im AH, 10 Erz = 50s, Verhuetten kostet nichts.
---------------------------------------------------------------------------
do
    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local ctx = Ctx({ [BAR] = 600, [ORE] = 500 }, { [GLOVE] = 10000 }, { smelt, glove })
    local res = Calc.Evaluate(ctx, glove)
    eq(res.revenue, 10000, "1 Erloes")
    eq(res.buy.cost, 6000, "1 Kosten Barren kaufen")
    eq(res.profitBuy, 4000, "1 Gewinn Barren kaufen")
    eq(res.best.cost, 5000, "1 Kosten Erz kaufen und verhuetten")
    eq(res.profitBest, 5000, "1 Gewinn guenstigster Weg")
    eq(res.best.parts[1].how, "craft", "1 Barren werden hergestellt")
    eq(res.best.parts[1].buyCost, 6000, "1 Vergleichswert Kaufen")
    eq(res.best.parts[1].parts[1].itemID, ORE, "1 Erz wird gekauft")
    eq(res.best.crafted[1], BAR, "1 hergestellte Zwischenprodukte")
    eq(res.buy.parts[1].maxUnit, 1000, "1 max. Einkaufspreis Barren")
    eq(res.roiBest, 1, "1 Gewinn pro investiertem Kupfer")
end

---------------------------------------------------------------------------
-- 2. Erz teurer als Barren: Barren kaufen bleibt der guenstigste Weg
---------------------------------------------------------------------------
do
    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local ctx = Ctx({ [BAR] = 600, [ORE] = 700 }, { [GLOVE] = 10000 }, { smelt, glove })
    local res = Calc.Evaluate(ctx, glove)
    eq(res.profitBuy, 4000, "2 Gewinn Kauf")
    eq(res.profitBest, 4000, "2 Gewinn guenstigster Weg = Kauf")
    eq(res.best.parts[1].how, "buy", "2 Barren werden gekauft")
    eq(res.best.parts[1].craftCost, 7000, "2 Vergleichswert Herstellen")
    eq(res.best.crafted, nil, "2 nichts hergestellt")
end

---------------------------------------------------------------------------
-- 3. Gleiche Kosten: kaufen (weniger Schritte)
---------------------------------------------------------------------------
do
    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local res = Calc.Evaluate(Ctx({ [BAR] = 600, [ORE] = 600 }, { [GLOVE] = 10000 }, { smelt, glove }), glove)
    eq(res.best.parts[1].how, "buy", "3 Gleichstand -> kaufen")
end

---------------------------------------------------------------------------
-- 4. Drei Stufen: Erz -> Barren -> Stange -> Schwert, plus eine gekaufte Zutat
---------------------------------------------------------------------------
do
    local smelt = R(1, "Verhuetten", BAR, 1, { ORE, 1 })
    local rod = R(2, "Stange", ROD, 1, { BAR, 2 })
    local sword = R(3, "Schwert", SWORD, 1, { ROD, 3 }, { FLUX, 2 })
    -- Stange im AH 1500, Barren 600, Erz 100, Flussmittel 50
    local ctx = Ctx({ [ROD] = 1500, [BAR] = 600, [ORE] = 100, [FLUX] = 50 }, { [SWORD] = 9000 }, { smelt, rod, sword })
    local res = Calc.Evaluate(ctx, sword)
    eq(res.buy.cost, 3 * 1500 + 2 * 50, "4 alles kaufen")
    -- guenstigster Weg: 3 Stangen = 6 Barren = 6 Erz = 600, plus 100 Flussmittel
    eq(res.best.cost, 700, "4 guenstigster Weg ueber drei Stufen")
    eq(res.profitBest, 8300, "4 Gewinn")
    local rodNode = res.best.parts[1]
    eq(rodNode.how, "craft", "4 Stange herstellen")
    eq(rodNode.parts[1].how, "craft", "4 Barren herstellen")
    eq(rodNode.parts[1].qty, 6, "4 Barrenmenge")
    eq(rodNode.parts[1].parts[1].qty, 6, "4 Erzmenge")
    eq(res.best.parts[2].how, "buy", "4 Flussmittel kaufen")
end

---------------------------------------------------------------------------
-- 5. Ausbeute > 1 beim Zwischenprodukt: nur ganze Herstellungen
---------------------------------------------------------------------------
do
    local bolt = R(1, "Bolzen", ROD, 2, { ORE, 3 }) -- 3 Erz -> 2 Stangen
    local item = R(2, "Teil", SWORD, 1, { ROD, 3 })
    local ctx = Ctx({ [ORE] = 100 }, { [SWORD] = 5000 }, { bolt, item })
    local res = Calc.Evaluate(ctx, item)
    local node = res.best.parts[1]
    eq(node.crafts, 2, "5 zwei Herstellungen fuer 3 Stueck")
    eq(node.made, 4, "5 vier hergestellt")
    eq(node.surplus, 1, "5 ein Stueck Ueberschuss")
    eq(res.best.cost, 600, "5 Kosten fuer 6 Erz")
    eq(res.profitBuy, nil, "5 Kauf nicht moeglich (Stange nicht im AH)")
    eq(res.buy.missing[1], ROD, "5 fehlender Preis benannt")
    eq(res.profitBest, 4400, "5 Gewinn nur ueber Herstellung")
end

---------------------------------------------------------------------------
-- 6. Rezept mit mehreren hergestellten Gegenstaenden
---------------------------------------------------------------------------
do
    local r = R(1, "Wetzsteine", GLOVE, 5, { ORE, 2 })
    local res = Calc.Evaluate(Ctx({ [ORE] = 100 }, { [GLOVE] = 30 }, { r }), r)
    eq(res.revenue, 150, "6 Erloes = 5 x 30")
    eq(res.profitBuy, -50, "6 Verlust wird als negativer Gewinn gezeigt")
end

---------------------------------------------------------------------------
-- 7. Fehlende Daten: es wird nichts erfunden
---------------------------------------------------------------------------
do
    local r = R(1, "Handschuh", GLOVE, 1, { BAR, 10 }, { FLUX, 1 })
    local res = Calc.Evaluate(Ctx({ [BAR] = 600 }, { [GLOVE] = 10000 }, { r }), r)
    eq(res.buy.cost, nil, "7 Kosten unbekannt")
    eq(res.profitBuy, nil, "7 Gewinn unbekannt")
    eq(res.profitBest, nil, "7 Gewinn guenstigster Weg unbekannt")
    eq(res.buy.missing[1], FLUX, "7 fehlende Zutat")

    local res2 = Calc.Evaluate(Ctx({ [BAR] = 600, [FLUX] = 10 }, {}, { r }), r)
    eq(res2.sellUnknown, true, "7 Haendlerpreis unbekannt")
    eq(res2.profitBuy, nil, "7 kein Gewinn ohne Haendlerpreis")
    eq(res2.buy.cost, 6010, "7 Kosten trotzdem berechnet")

    local res3 = Calc.Evaluate(Ctx({ [BAR] = 600, [FLUX] = 10 }, { [GLOVE] = 0 }, { r }), r)
    eq(res3.unsellable, true, "7 nicht verkaufbar")
    eq(res3.revenue, nil, "7 kein Erloes")

    local ench = { id = 9, name = "Verzauberung", reagents = { { ids = { ORE }, qty = 1 } } }
    eq(Calc.Evaluate(Ctx({ [ORE] = 1 }, {}, { ench }), ench).noItem, true, "7 Rezept ohne Gegenstand")

    local odd = R(10, "Seltsam", GLOVE, 1, { BAR, 1 })
    odd.odd = true
    local res4 = Calc.Evaluate(Ctx({ [BAR] = 600 }, { [GLOVE] = 10000 }, { odd }), odd)
    eq(res4.profitBuy, nil, "7 Zutat ohne Gegenstand -> unvollstaendig")
end

---------------------------------------------------------------------------
-- 8. Kreis (A aus B, B aus A): keine Endlosschleife, Kauf zaehlt
---------------------------------------------------------------------------
do
    local a = R(1, "A aus B", 1, 1, { 2, 1 })
    local b = R(2, "B aus A", 2, 1, { 1, 1 })
    local item = R(3, "Teil", SWORD, 1, { 1, 1 })
    local res = Calc.Evaluate(Ctx({ [2] = 300 }, { [SWORD] = 1000 }, { a, b, item }), item)
    eq(res.best.cost, 300, "8 A wird aus gekauftem B hergestellt")
    local res2 = Calc.Evaluate(Ctx({}, { [SWORD] = 1000 }, { a, b, item }), item)
    eq(res2.best.cost, nil, "8 ohne Preise kein Ergebnis und keine Schleife")
    -- ein Rezept, das sein eigenes Produkt als Zutat braucht
    local self = R(4, "Selbst", SWORD, 1, { SWORD, 1 })
    eq(Calc.Evaluate(Ctx({}, { [SWORD] = 1000 }, { self }), self).best.cost, nil, "8 Produkt ist nie eigene Zutat")
end

---------------------------------------------------------------------------
-- 9. Gleichwertige Alternativen und mehrere Rezepte fuer dasselbe Zwischenprodukt
---------------------------------------------------------------------------
do
    local r = R(1, "Teil", SWORD, 1, { { 11, 12 }, 2 })
    local res = Calc.Evaluate(Ctx({ [11] = 500, [12] = 300 }, { [SWORD] = 1000 }, { r }), r)
    eq(res.buy.cost, 600, "9 guenstigere Alternative")
    eq(res.buy.parts[1].itemID, 12, "9 gewaehlte Alternative")
    local res2 = Calc.Evaluate(Ctx({ [11] = 500 }, { [SWORD] = 1000 }, { r }), r)
    eq(res2.buy.cost, 1000, "9 nur eine Alternative hat einen Preis")

    local viaOre = R(2, "Barren aus Erz", BAR, 1, { ORE, 2 })
    local viaScrap = R(3, "Barren aus Schrott", BAR, 1, { 77, 1 })
    local item = R(4, "Teil", GLOVE, 1, { BAR, 1 })
    local res3 = Calc.Evaluate(Ctx({ [ORE] = 100, [77] = 150 }, { [GLOVE] = 1000 }, { viaOre, viaScrap, item }), item)
    eq(res3.best.cost, 150, "9 guenstigeres Rezept")
    eq(res3.best.parts[1].recipe.id, 3, "9 gewaehltes Rezept")
end

---------------------------------------------------------------------------
-- 10. Hinweise: zu wenig gelistet, Haendlerware, Alter der Preise
---------------------------------------------------------------------------
do
    local r = R(1, "Handschuh", GLOVE, 1, { BAR, 10 }, { FLUX, 1 })
    local ctx = Ctx({ [BAR] = { unit = 600, avail = 4, src = "ah", age = 7200 }, [FLUX] = { unit = 10, src = "vendor" } },
        { [GLOVE] = 10000 }, { r })
    local res = Calc.Evaluate(ctx, r)
    eq(res.buy.short, true, "10 zu wenig im AH")
    eq(res.buy.parts[1].short, true, "10 betroffene Zutat")
    eq(res.buy.vendor, true, "10 Haendlerware dabei")
    eq(res.buy.maxAge, 7200, "10 aeltester Preis")
    eq(res.buy.cost, 6010, "10 Kosten")
end

---------------------------------------------------------------------------
-- 11. Tiefenbegrenzung
---------------------------------------------------------------------------
do
    local recipes = {}
    for i = 1, 10 do recipes[i] = R(i, "Stufe " .. i, 1000 + i, 1, { 1000 + i + 1, 1 }) end
    local item = R(99, "Teil", SWORD, 1, { 1001, 1 })
    recipes[#recipes + 1] = item
    local res = Calc.Evaluate(Ctx({ [1011] = 5 }, { [SWORD] = 1000 }, recipes), item)
    eq(res.best.cost, nil, "11 Kette laenger als MAX_DEPTH wird nicht verfolgt")
    local res2 = Calc.Evaluate(Ctx({ [1006] = 5 }, { [SWORD] = 1000 }, recipes), item)
    eq(res2.best.cost, 5, "11 Kette innerhalb der Grenze")
end

---------------------------------------------------------------------------
-- 12. Sortierung
---------------------------------------------------------------------------
do
    local function Row(name, profit) return { recipe = { name = name, id = #name }, profitBest = profit } end
    local list = Calc.Sort({ Row("c", nil), Row("a", 100), Row("b", 500), Row("d", -20), Row("aa", nil) })
    eq(list[1].recipe.name, "b", "12 hoechster Gewinn zuerst")
    eq(list[2].recipe.name, "a", "12 zweiter")
    eq(list[3].recipe.name, "d", "12 Verlust vor unvollstaendig")
    eq(list[4].recipe.name, "aa", "12 unvollstaendige nach Name")
    eq(list[5].recipe.name, "c", "12 letzter")
end

---------------------------------------------------------------------------
-- 13. Geldformat und Schnappschuss-Text
---------------------------------------------------------------------------
do
    eq(Calc.FormatMoney(12345), "1g 23s 45c", "13 Gold")
    eq(Calc.FormatMoney(4000), "40s 0c", "13 Silber")
    eq(Calc.FormatMoney(7), "7c", "13 Kupfer")
    eq(Calc.FormatMoney(-150), "-1s 50c", "13 negativ")
    eq(Calc.FormatMoney(nil), "?", "13 unbekannt")

    local text, count = Codec.Encode({ [2840] = { p = 600, n = 120 }, [2770] = { p = 500, n = 31 } })
    eq(text, "2770:500:31;2840:600:120", "13 Schnappschuss sortiert")
    eq(count, 2, "13 Anzahl")
    local back = Codec.Decode(text)
    eq(back[2840].p, 600, "13 zuruecklesen Preis")
    eq(back[2770].n, 31, "13 zuruecklesen Menge")
    eq(next(Codec.Decode("")), nil, "13 leerer Text")
end

---------------------------------------------------------------------------
-- 14. Ueberblick und Auswahl
---------------------------------------------------------------------------
do
    local rows = {
        { profitBest = 500, best = { missing = {} } },
        { profitBest = 0, best = { missing = {} } },
        { profitBest = -20, best = { missing = {} } },
        { best = { missing = { FLUX, 77 } } },
        { best = { missing = { FLUX, FLUX } } },
        { sellUnknown = true, best = { missing = {} } },
    }
    local sum = Calc.Summarize(rows)
    eq(sum.profit, 1, "14 mit Gewinn")
    eq(sum.loss, 2, "14 ohne Gewinn (auch genau 0)")
    eq(sum.incomplete, 3, "14 unvollstaendig")
    eq(sum.noSell, 1, "14 Haendlerpreis fehlt")
    eq(sum.missing[1].itemID, FLUX, "14 haeufigste fehlende Zutat")
    eq(sum.missing[1].count, 2, "14 je Rezept nur einmal gezaehlt")
    eq(sum.missing[2].itemID, 77, "14 zweite fehlende Zutat")
    eq(#Calc.Filter(rows, "all"), 6, "14 Auswahl alle")
    eq(#Calc.Filter(rows, "profit"), 1, "14 Auswahl nur Gewinn")
    eq(#Calc.Filter(rows, "incomplete"), 3, "14 Auswahl unvollstaendig")
    eq(Calc.Summarize({}).incomplete, 0, "14 leere Liste")
end

---------------------------------------------------------------------------
-- 15. Preisstufen (dieselben Zahlen wie in tests\test_report.py)
---------------------------------------------------------------------------
do
    local tiers = { { 500, 25 }, { 700, 100 } }
    local cost, enough = Calc.TierCost(tiers, 10)
    eq(cost, 5000, "15 erste Stufe")
    eq(enough, true, "15 reicht")
    eq((Calc.TierCost(tiers, 30)), 12500 + 5 * 700, "15 ueber zwei Stufen")
    cost, enough = Calc.TierCost(tiers, 130)
    eq(cost, 12500 + 70000 + 5 * 700, "15 mehr als gelistet: Rest zum teuersten Preis")
    eq(enough, false, "15 reicht nicht")
    eq((Calc.TierCost({}, 5)), nil, "15 keine Stufen")

    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local function TierCtx(sell, oreTiers, barTiers)
        local prices = {}
        if oreTiers then prices[ORE] = { unit = oreTiers[1][1], avail = 125, src = "ah", tiers = oreTiers } end
        if barTiers then prices[BAR] = { unit = barTiers[1][1], avail = 1000, src = "ah", tiers = barTiers } end
        return Ctx(prices, { [GLOVE] = sell }, { smelt, glove })
    end

    -- 25 Erz zu 5s, danach 7s; Barren 6s; Erloes 58s je Handschuh
    local res = Calc.Evaluate(TierCtx(5800, tiers, { { 600, 1000 } }), glove)
    eq(res.best.cost, 5000, "15 eine Herstellung nutzt die erste Stufe")
    eq(res.profitBest, 800, "15 Gewinn einer Herstellung")
    eq(res.best.inexact, nil, "15 Kosten stammen aus Preisstufen")
    eq(res.batch.crafts, 2, "15 lohnt sich fuer zwei Herstellungen")
    eq(res.batch.profit, 1600, "15 Gesamtgewinn")
    eq(res.batch.cost, 10000, "15 Einsatz")
    eq(res.batch.limit, "price", "15 Grenze: Material wird teurer")

    -- nur 25 Erz gelistet, keine Barren
    res = Calc.Evaluate(TierCtx(5800, { { 500, 25 } }, nil), glove)
    eq(res.batch.crafts, 2, "15 Menge reicht fuer zwei")
    eq(res.batch.limit, "stock", "15 Grenze: nicht mehr gelistet")

    -- Rechengrenze
    local batch = Calc.Batch(TierCtx(5800, { { 500, 100000 } }, nil), glove, 5800, 7)
    eq(batch.crafts, 7, "15 Rechengrenze erreicht")
    eq(batch.limit, "cap", "15 Grenze: mindestens")

    -- kein Gewinn, zu wenig Material, keine Preisstufen: keine Stueckzahl
    eq(Calc.Evaluate(TierCtx(4000, { { 500, 100 } }, nil), glove).batch, nil, "15 kein Gewinn")
    res = Calc.Evaluate(TierCtx(5800, { { 500, 4 } }, nil), glove)
    eq(res.best.short, true, "15 zu wenig fuer eine Herstellung")
    eq(res.batch, nil, "15 keine Stueckzahl bei zu wenig Material")
    res = Calc.Evaluate(Ctx({ [BAR] = 600, [ORE] = 500 }, { [GLOVE] = 10000 }, { smelt, glove }), glove)
    eq(res.best.inexact, true, "15 ohne Preisstufen ungenau")
    eq(res.batch, nil, "15 ohne Preisstufen keine Stueckzahl")

    -- Haendlerware ist genau und unbegrenzt
    local withFlux = R(3, "Handschuhe", GLOVE, 1, { BAR, 10 }, { FLUX, 2 })
    local ctx = Ctx({ [BAR] = { unit = 600, avail = 30, src = "ah", tiers = { { 600, 30 } } },
        [FLUX] = { unit = 25, src = "vendor" } }, { [GLOVE] = 7000 }, { withFlux })
    res = Calc.Evaluate(ctx, withFlux)
    eq(res.best.cost, 6050, "15 Kosten mit Haendlerware")
    eq(res.best.inexact, nil, "15 Haendlerware gilt als genau")
    eq(res.batch.crafts, 3, "15 dreissig Barren reichen fuer drei")

    -- Preisstufen zusammenfassen und als Text ablegen
    local merged, truncated = Codec.MergeTiers({ { 700, 5 }, { 500, 10 }, { 500, 15 }, { 600, 1 } }, 40)
    eq(#merged, 3, "15 drei Stufen")
    eq(merged[1][1], 500, "15 guenstigste zuerst")
    eq(merged[1][2], 25, "15 gleiche Preise addiert")
    eq(truncated, false, "15 nichts abgeschnitten")
    merged, truncated = Codec.MergeTiers({ { 1, 1 }, { 2, 1 }, { 3, 1 } }, 2)
    eq(#merged, 2, "15 Obergrenze der Stufen")
    eq(truncated, true, "15 abgeschnitten gemeldet")
    local partial = { { 600, 20 } }
    partial.partial = true
    local text, count = Codec.EncodeTiers({ [2840] = partial, [2770] = { { 500, 100 }, { 520, 200 } } })
    eq(text, "2770=500*100,520*200;2840=600*20+", "15 Preisstufen-Text")
    eq(count, 2, "15 Anzahl Gegenstaende")
end

---------------------------------------------------------------------------
-- 16. Herstellen aus dem Bestand (dieselben Zahlen wie in tests\test_report.py)
---------------------------------------------------------------------------
do
    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local function StockCtx(owned, recipes, ahPrices)
        local ctx = Ctx({ [BAR] = 600, [ORE] = 500 }, { [GLOVE] = 10000 }, recipes or { smelt, glove })
        ctx.owned = function(id) return owned[id] or 0 end
        ahPrices = ahPrices or { [BAR] = 600, [ORE] = 500 }
        ctx.ahPrice = function(id) return ahPrices[id] end
        return ctx
    end

    eq(Calc.FromStock(StockCtx({}), glove), nil, "16 nichts im Bestand")
    eq(Calc.FromStock(StockCtx({ [BAR] = 9 }), glove), nil, "16 zu wenig fuer eine Herstellung")

    local stock = Calc.FromStock(StockCtx({ [BAR] = 37 }), glove)
    eq(stock.crafts, 3, "16 drei Handschuhe aus 37 Barren")
    eq(stock.used[1].itemID, BAR, "16 verbraucht Barren")
    eq(stock.used[1].qty, 30, "16 dreissig Barren")
    eq(stock.value, 18000, "16 Materialwert im AH")
    eq(stock.unpriced, 0, "16 alle Materialien haben einen AH-Preis")

    -- 7 Barren und 25 Erz: 30 Barren = 7 vorhandene + 23 verhuettete
    stock = Calc.FromStock(StockCtx({ [BAR] = 7, [ORE] = 25 }), glove)
    eq(stock.crafts, 3, "16 Zwischenprodukt aus eigenem Erz")
    eq(stock.used[1].itemID, ORE, "16 nach Item-ID sortiert: Erz zuerst")
    eq(stock.used[1].qty, 23, "16 Erz verbraucht")
    eq(stock.used[2].qty, 7, "16 Barren verbraucht")
    eq(stock.value, 7 * 600 + 23 * 500, "16 Materialwert gemischt")

    -- dasselbe Material in zwei Zutaten wird nicht doppelt gezaehlt
    local double = R(6, "Doppelt", GLOVE, 1, { BAR, 10 }, { BAR, 5 })
    stock = Calc.FromStock(StockCtx({ [BAR] = 29 }, { double }), double)
    eq(stock.crafts, 1, "16 fuenfzehn je Herstellung: 29 reichen fuer eine")
    eq(stock.used[1].qty, 15, "16 fuenfzehn verbraucht")

    -- Ausbeute 2 beim Zwischenprodukt, kein AH-Preis fuer das Erz
    local rods = R(4, "Stangen", ROD, 2, { ORE, 3 })
    local part = R(5, "Teil", GLOVE, 1, { ROD, 3 })
    stock = Calc.FromStock(StockCtx({ [ORE] = 9 }, { rods, part }, {}), part)
    eq(stock.crafts, 2, "16 zwei Teile aus neun Erz")
    eq(stock.used[1].qty, 9, "16 neun Erz verbraucht")
    eq(stock.value, 0, "16 kein AH-Preis: kein Wert")
    eq(stock.unpriced, 1, "16 ein Material ohne Preis")

    eq(Calc.FromStock(StockCtx({ [BAR] = 100000 }), glove, 4).crafts, 4, "16 Rechengrenze")

    -- Vergleich mit dem Verkauf des Materials
    local res = Calc.Evaluate(StockCtx({ [BAR] = 37 }), glove)
    eq(res.stock.revenue, 30000, "16 Haendlererloes fuer drei")
    eq(res.stock.material, 17100, "16 Material im AH nach 5 % Gebuehr")
    eq(res.stock.advantage, 12900, "16 Herstellen bringt mehr")
    eq(Calc.Summarize({ res }).stock, 1, "16 im Ueberblick gezaehlt")
    eq(#Calc.Filter({ res, { profitBest = 1 } }, "stock"), 1, "16 Auswahl aus Bestand")
end

---------------------------------------------------------------------------
-- 17. Verkauf im AH, noch nicht gelernte Rezepte, Farm und Abgang (Zahlen wie in den Python-Tests)
---------------------------------------------------------------------------
do
    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local ahPrices = { [BAR] = 600, [ORE] = 500, [GLOVE] = 9000 }
    local ctx = Ctx({ [BAR] = 600, [ORE] = 500 }, { [GLOVE] = 4000 }, { smelt, glove })
    ctx.ahPrice = function(id) return ahPrices[id] end
    ctx.ahListed = function(id) return id == GLOVE and 12 or 300 end

    -- beim Haendler ein Verlust, im AH rechnerisch ein Gewinn
    local res = Calc.Evaluate(ctx, glove)
    eq(res.profitBest, -1000, "17 Verlust beim Haendler")
    eq(res.ahUnit, 9000, "17 niedrigster AH-Preis")
    eq(res.ahListed, 12, "17 gelistete Menge")
    eq(res.ahRevenue, 8550, "17 AH-Erloes nach 5 % Gebuehr")
    eq(res.ahProfitBest, 3550, "17 AH-Gewinn ueber Erz")
    eq(res.ahProfitBuy, 2550, "17 AH-Gewinn mit gekauften Barren")

    -- Aufteilung nach Verkaufsweg
    local unlearnedRecipe = R(3, "Neu", ROD, 1, { BAR, 1 })
    unlearnedRecipe.unlearned = true
    local unsellable = R(4, "Unverkaeuflich", SWORD, 1, { BAR, 1 })
    local ctx2 = Ctx({ [BAR] = 600 }, { [GLOVE] = 4000, [ROD] = 100, [SWORD] = 0 }, { glove })
    ctx2.ahPrice = function(id) return ({ [SWORD] = 5000 })[id] end
    local all = { Calc.Evaluate(ctx2, glove), Calc.Evaluate(ctx2, unlearnedRecipe), Calc.Evaluate(ctx2, unsellable) }
    local known, unlearned, hidden = Calc.Split(all, "vendor")
    eq(#known, 1, "17 Haendler: ein gelerntes Rezept")
    eq(#unlearned, 1, "17 Haendler: ein noch nicht gelerntes")
    eq(hidden, 1, "17 Haendler: eines ohne Haendlerwert")
    known, unlearned, hidden = Calc.Split(all, "ah")
    eq(#known, 1, "17 AH: nur das gelistete Produkt")
    eq(known[1].recipe.id, 4, "17 AH: das beim Haendler Unverkaeufliche")
    eq(hidden, 2, "17 AH: zwei nicht gelistet")
    eq(Calc.Evaluate(ctx2, unlearnedRecipe).stock, nil, "17 ungelernt: nichts aus dem Bestand")

    -- aus dem Bestand: Vergleich mit dem Rohverkauf auf beiden Verkaufswegen
    ctx.owned = function(id) return id == BAR and 20 or 0 end
    local stocked = Calc.Evaluate(ctx, glove)
    eq(stocked.stock.crafts, 2, "17 zwei Handschuhe aus 20 Barren")
    eq(stocked.stock.material, 11400, "17 20 Barren roh im AH nach Gebuehr")
    eq(stocked.stock.advantage, 8000 - 11400, "17 beim Haendler bringt der Rohverkauf mehr")
    eq(stocked.stock.ahRevenue, 17100, "17 zwei Handschuhe im AH nach Gebuehr")
    eq(stocked.stock.ahAdvantage, 5700, "17 im AH bringt Herstellen mehr")
    local other = { recipe = { id = 9 }, stock = { advantage = 500, ahAdvantage = -50 }, profitBest = 1, ahProfitBest = 1 }
    eq(Calc.Filter({ stocked, other }, "stock")[1], other, "17 Ansicht aus Bestand: sortiert nach Haendler-Vorteil")
    eq(Calc.Filter({ stocked, other }, "stock", "ahProfitBest")[1], stocked, "17 Ansicht aus Bestand: sortiert nach AH-Vorteil")
    ctx.owned = nil

    -- Sortierung und Ueberblick nach dem Gewinnfeld des Verkaufswegs
    local a, b = { recipe = { id = 1 }, profitBest = 5, ahProfitBest = -3 }, { recipe = { id = 2 }, profitBest = 1, ahProfitBest = 9 }
    eq(Calc.Sort({ a, b }, "ahProfitBest")[1], b, "17 Sortierung nach AH-Gewinn")
    eq(Calc.Sort({ a, b })[1], a, "17 Sortierung nach Haendler-Gewinn")
    eq(Calc.Summarize({ a, b }, "ahProfitBest").profit, 1, "17 Ueberblick AH")
    eq(#Calc.Filter({ a, b }, "profit", "ahProfitBest"), 1, "17 Auswahl AH")

    -- Farm: 2 Erz -> 1 Barren; 2 Fisch + 1 Gewuerz -> 5 Gerichte
    local FISH, SPICE, MEAL = 6000, 6001, 6002
    local smelt2 = R(1, "Verhuetten", BAR, 1, { ORE, 2 })
    local cook = R(2, "Kochen", MEAL, 5, { SPICE, 1 }, { FISH, 2 })
    local rods = R(3, "Stange", ROD, 1, { BAR, 3 })
    local prices = { [ORE] = 500, [BAR] = 1200, [FISH] = 100, [SPICE] = 5, [MEAL] = 80, [ROD] = 9000 }
    local listed = { [ORE] = 1000, [BAR] = 40, [FISH] = 300, [MEAL] = 250 }
    local fctx = Ctx({}, { [BAR] = 400, [MEAL] = 30, [FISH] = 20 }, { smelt2, cook, rods })
    fctx.ahPrice = function(id) return prices[id] end
    fctx.ahListed = function(id) return listed[id] end
    local farm = Calc.Farm(fctx, { smelt2, cook, rods })
    eq(#farm, 2, "17 zwei Rohstoffe (Barren sind ein Zwischenprodukt)")
    eq(farm[1].itemID, ORE, "17 wertvollster zuerst")
    eq(farm[1].raw, 475, "17 Erz roh nach Gebuehr")
    eq(farm[1].best, 570, "17 Erz als Barren im AH")
    eq(farm[1].how, "craft", "17 verarbeiten lohnt sich")
    eq(farm[1].routes[2].value, 200, "17 Erz als Barren beim Haendler")
    eq(farm[2].itemID, FISH, "17 Fisch")
    eq(farm[2].routes[1].value, 187.5, "17 Fisch als Gericht im AH")
    eq(farm[2].routes[1].other, 5, "17 Gewuerz abgezogen")
    eq(farm[2].vendor, 20, "17 Fisch beim Haendler")

    -- Abgang aus den Preisstufen
    local prev = { { 10, 193 }, { 11, 233 }, { 12, 294 } }
    eq(Codec.TierDrop(prev, { { 9, 100 }, { 10, 50 }, { 11, 233 }, { 12, 300 } }), 143, "17 Abgang bei der billigsten Stufe")
    eq(Codec.TierDrop(prev, { { 11, 200 }, { 12, 294 } }), 226, "17 ganze Stufe verschwunden")
    local cut = { { 10, 40 }, { 11, 233 } }
    cut.partial = true
    eq(Codec.TierDrop(prev, cut), 153, "17 nur bis zur abgedeckten Preisstufe")
    eq(Codec.TierDrop({}, prev), nil, "17 kein Vergleich")
end

---------------------------------------------------------------------------
-- 18. Einkaufszettel (dieselben Zahlen wie in tests\test_report.py)
---------------------------------------------------------------------------
do
    local smelt = R(1, "Kupfer verhuetten", BAR, 1, { ORE, 1 })
    local glove = R(2, "Kupferhandschuhe", GLOVE, 1, { BAR, 10 })
    local function Offer(tiers)
        local total = 0
        for _, tier in ipairs(tiers) do total = total + tier[2] end
        return { unit = tiers[1][1], avail = total, src = "ah", tiers = tiers }
    end

    eq(Calc.TierTop({ { 500, 25 }, { 700, 100 } }, 25), 500, "18 kaufen bis: erste Stufe reicht")
    eq(Calc.TierTop({ { 500, 25 }, { 700, 100 } }, 26), 700, "18 kaufen bis: zweite Stufe noetig")
    eq(Calc.TierTop({}, 5), nil, "18 keine Stufen")

    -- drei Handschuhe = 30 Barren: Erz kaufen und verhuetten
    local ctx = Ctx({ [ORE] = Offer({ { 500, 25 }, { 700, 100 } }), [BAR] = Offer({ { 600, 1000 } }) }, {}, { smelt, glove })
    local s = Calc.Shopping(ctx, glove, 3, 5800)
    eq(s.cost, 16000, "18 Kosten fuer 30 Erz")
    eq(s.revenue, 17400, "18 Erloes fuer drei")
    eq(s.profit, 1400, "18 Gewinn fuer drei")
    eq(#s.items, 1, "18 ein Posten")
    eq(s.items[1].itemID, ORE, "18 Erz kaufen")
    eq(s.items[1].qty, 30, "18 dreissig Erz")
    eq(s.items[1].upTo, 700, "18 kaufen bis 7s")
    eq(s.items[1].limit, 580, "18 lohnt bis 5s 80c im Schnitt")
    eq(s.steps[1].recipe.id, 1, "18 erst verhuetten")
    eq(s.steps[1].crafts, 30, "18 dreissigmal verhuetten")
    eq(s.steps[2].recipe.id, 2, "18 dann die Handschuhe")
    eq(s.steps[2].crafts, 3, "18 drei Handschuhe")

    -- dasselbe Material aus zwei Zweigen zaehlt als eine Menge
    local rod = R(4, "Stange", ROD, 1, { BAR, 3 })
    local part = R(5, "Teil", GLOVE, 1, { ROD, 2 }, { BAR, 4 })
    local ctx2 = Ctx({ [BAR] = Offer({ { 100, 8 }, { 200, 100 } }) }, {}, { rod, part })
    s = Calc.Shopping(ctx2, part, 1, 3000)
    eq(s.items[1].qty, 10, "18 sechs Barren fuer die Stangen und vier direkt")
    eq(s.items[1].cost, 1200, "18 als eine Menge: nur acht sind billig")
    eq(s.cost, 1200, "18 Gesamtkosten")

    -- Haendlerware, zu wenig gelistet, kein Erloes, fehlender Preis
    local withFlux = R(3, "Handschuhe", GLOVE, 1, { BAR, 10 }, { FLUX, 2 })
    local ctx3 = Ctx({ [BAR] = Offer({ { 600, 15 } }), [FLUX] = { unit = 25, src = "vendor" } }, {}, { withFlux })
    s = Calc.Shopping(ctx3, withFlux, 2)
    eq(s.items[1].itemID, BAR, "18 teuerster Posten zuerst")
    eq(s.items[1].short, true, "18 zwanzig gebraucht, fuenfzehn gelistet")
    eq(s.items[2].src, "vendor", "18 Flussmittel vom Haendler")
    eq(s.items[2].cost, 100, "18 vier Flussmittel")
    eq(s.profit, nil, "18 ohne Erloes kein Gewinn")
    eq(s.items[1].limit, nil, "18 ohne Erloes keine Preisgrenze")
    eq(Calc.Shopping(Ctx({ [BAR] = Offer({ { 600, 15 } }) }, {}, { withFlux }), withFlux, 1), nil, "18 fehlender Preis")
end

---------------------------------------------------------------------------
-- 19. Vermaechtnis-Bonus Meisterkoch (dieselben Zahlen wie in tests\test_report.py und tests\test_farm.py)
---------------------------------------------------------------------------
do
    eq(Calc.Revenue(100, 1), 100, "19 Erloes ohne Bonus")
    eq(Calc.Revenue(25, 1, 50), 37, "19 halbes Stueck mehr, abgerundet")
    eq(Calc.Revenue(25, 2, 50), 62, "19 ein Stueck mehr, nicht die doppelte Ausbeute")
    eq(Calc.Revenue(33, 1, 30), 42, "19 Rang 3")

    local FISH, SPICE, MEAL, FEAST = 6000, 6001, 6002, 6010
    local function Offer(tiers)
        local total = 0
        for _, tier in ipairs(tiers) do total = total + tier[2] end
        return { unit = tiers[1][1], avail = total, src = "ah", tiers = tiers }
    end
    local cook = R(2, "Kochen", MEAL, 1, { FISH, 1 })
    local ctx = Ctx({ [FISH] = Offer({ { 100, 10 }, { 170, 100 } }) }, { [MEAL] = 120, [FEAST] = 1000 }, { cook })
    ctx.ahPrice = function(id) return id == MEAL and 200 or nil end
    ctx.ahListed = function(id) return id == MEAL and 40 or nil end
    local res = Calc.Evaluate(ctx, cook)
    eq(res.bonusPct, nil, "19 ohne Bonus kein Vermerk")
    eq(res.revenue, 120, "19 Haendlererloes ohne Bonus")
    eq(res.profitBest, 20, "19 Gewinn ohne Bonus")
    eq(res.ahRevenue, 190, "19 AH-Erloes ohne Bonus")
    eq(res.batch.crafts, 10, "19 ohne Bonus nur die zehn billigen Fische")
    eq(res.batch.profit, 200, "19 Gesamtgewinn ohne Bonus")

    ctx.bonus = function(r) return r.id == 2 and 50 or 0 end
    res = Calc.Evaluate(ctx, cook)
    eq(res.bonusPct, 50, "19 Bonus vermerkt")
    eq(res.revenue, 180, "19 Haendlererloes im Schnitt")
    eq(res.revenueBase, 120, "19 Haendlererloes ohne Bonus bleibt sichtbar")
    eq(res.profitBest, 80, "19 Gewinn im Schnitt")
    eq(res.ahRevenue, 285, "19 AH-Erloes im Schnitt (190 + 95)")
    eq(res.ahRevenueBase, 190, "19 AH-Erloes ohne Bonus bleibt sichtbar")
    eq(res.ahProfitBest, 185, "19 AH-Gewinn im Schnitt")
    eq(res.batch.crafts, 110, "19 mit Bonus lohnen alle gelisteten Fische")
    eq(res.batch.profit, 1800, "19 Gesamtgewinn mit Bonus")
    eq(res.batch.cost, 18000, "19 Einsatz mit Bonus")
    eq(res.batch.limit, "stock", "19 mehr ist nicht gelistet")

    -- als Zwischenprodukt zaehlt nur die sichere Ausbeute: zwei Gerichte = zwei Herstellungen
    local feast = R(3, "Festmahl", FEAST, 1, { MEAL, 2 })
    local ctx2 = Ctx({ [FISH] = Offer({ { 100, 1000 } }) }, { [MEAL] = 120, [FEAST] = 1000 }, { cook, feast })
    ctx2.bonus = function() return 50 end
    res = Calc.Evaluate(ctx2, feast)
    eq(res.best.cost, 200, "19 zwei Fische fuer zwei Gerichte")
    eq(res.best.parts[1].crafts, 2, "19 zwei Herstellungen, nicht 1,33")
    eq(res.revenue, 1500, "19 das Festmahl selbst bekommt den Bonus")

    -- Farm: 2 Fisch + 1 Gewuerz -> 5 Gerichte; "mit Meisterkoch" als Vorschau, dann eingestellt
    local smelt2 = R(1, "Verhuetten", BAR, 1, { ORE, 2 })
    local cook5 = R(2, "Kochen", MEAL, 5, { SPICE, 1 }, { FISH, 2 })
    local prices = { [ORE] = 500, [BAR] = 1200, [FISH] = 100, [SPICE] = 5, [MEAL] = 80 }
    local fctx = Ctx({}, { [BAR] = 400, [MEAL] = 30, [FISH] = 20 }, { smelt2, cook5 })
    fctx.ahPrice = function(id) return prices[id] end
    fctx.ahListed = function() return 100 end
    fctx.bonusPreview = function(r) return r.id == 2 and 50 or nil end
    local farm = Calc.Farm(fctx, { smelt2, cook5 })
    eq(farm[1].itemID, ORE, "19 Erz zuerst")
    eq(farm[1].plain, 570, "19 Erz verarbeitet")
    eq(farm[1].chef, nil, "19 Verhuetten ist kein Kochrezept")
    eq(farm[2].routes[1].value, 187.5, "19 Vorschau zaehlt nicht zum Wert")
    eq(farm[2].routes[1].chef, 206.5, "19 Fisch mit Meisterkoch im AH (413 / 2)")
    eq(farm[2].routes[2].chef, 80, "19 Fisch mit Meisterkoch beim Haendler (160 / 2)")
    eq(farm[2].best, 187.5, "19 bester Wert ohne eingestellten Bonus")
    eq(farm[2].plain, 187.5, "19 Spalte verarbeitet")
    eq(farm[2].chef, 206.5, "19 Spalte mit Meisterkoch")
    eq(farm[2].locked, nil, "19 gelerntes Rezept")
    fctx.bonus = function(r) return r.id == 2 and 50 or 0 end
    farm = Calc.Farm(fctx, { smelt2, cook5 })
    eq(farm[2].best, 206.5, "19 eingestellter Bonus zaehlt zum besten Wert")
    eq(farm[2].routes[1].base, 187.5, "19 Wert ohne Bonus bleibt sichtbar")

    -- ein noch nicht gelerntes Rezept wird aufgefuehrt, ist aber nicht der beste Wert
    local steak = R(4, "Steak", MEAL, 1, { FISH, 1 })
    steak.unlearned = true
    local soup = R(5, "Suppe", ROD, 1, { FISH, 1 })
    local uprices = { [FISH] = 100, [MEAL] = 300 }
    local uctx = Ctx({}, {}, {})
    uctx.ahPrice = function(id) return uprices[id] end
    uctx.bonusPreview = function() return 50 end
    farm = Calc.Farm(uctx, { steak })
    eq(farm[1].best, 95, "19 heute geht nur der Rohverkauf")
    eq(farm[1].how, "raw", "19 roh verkaufen")
    eq(farm[1].top, nil, "19 keine gelernte Verwertung")
    eq(farm[1].plain, 285, "19 Spalte zeigt das ungelernte Rezept")
    eq(farm[1].chef, 427, "19 mit Meisterkoch (285 + 142)")
    eq(farm[1].locked, true, "19 als nicht gelernt markiert")
    eq(farm[1].wish, farm[1].routes[1], "19 das Rezept wuerde mehr bringen")
    uprices[ROD] = 200
    uctx.bonusPreview = nil
    farm = Calc.Farm(uctx, { steak, soup })
    eq(farm[1].best, 190, "19 das gelernte Rezept zaehlt")
    eq(farm[1].how, "craft", "19 verarbeiten")
    eq(farm[1].top.recipe.id, 5, "19 die Suppe ist die beste gelernte Verwertung")
    eq(farm[1].plain, 190, "19 Spalte zeigt das gelernte Rezept")
    eq(farm[1].locked, nil, "19 nicht markiert")
    eq(farm[1].wish.recipe.id, 4, "19 das Steak bleibt der Wunsch")
    uprices[MEAL] = 90
    farm = Calc.Farm(uctx, { steak })
    eq(farm[1].wish, nil, "19 kein Wunsch, wenn roh mehr bringt")
end

---------------------------------------------------------------------------
-- 20. Angeln: Wert eines Fangs je Gebiet (dieselben Zahlen wie in tests\test_farm.py, Klasse Fishing)
---------------------------------------------------------------------------
do
    local FISH, MEAL = 6000, 6002
    local values = { [FISH] = 100, [MEAL] = 400 } -- die Stange (ROD) hat keinen bekannten Wert
    local function worth(id) return values[id] end

    local r = Calc.Fishing({ n = 40, q = 0, items = { [FISH] = 30, [MEAL] = 10, [ROD] = 10 }, secs = 1800, nt = 36 }, worth)
    eq(r.catches, 40, "20 Faenge")
    eq(r.pieces, 50, "20 Stueck")
    eq(r.value, 7000, "20 Wert aller Stuecke mit Preis")
    eq(r.unpriced, 10, "20 Stueck ohne Wert")
    eq(r.rows[1].itemID, MEAL, "20 groesster Wertbeitrag zuerst")
    eq(r.rows[1].sum, 4000, "20 zehn Gerichte")
    eq(r.rows[2].itemID, FISH, "20 dann der Fisch")
    eq(r.rows[2].share, 0.6, "20 Anteil des Fischs")
    eq(r.rows[3].sum, nil, "20 ohne Wert zuletzt")
    eq(r.perCatch, 175, "20 Wert je Fang")
    eq(r.base, 175, "20 ohne Koedermeister derselbe Wert")
    eq(r.perHour, 72, "20 36 Faenge in 30 Minuten")
    eq(Calc.WithLuremaster(r, 2), 262.5, "20 mit Koedermeister Rang 2")

    -- 16 der 40 Faenge mit Koedermeister Rang 2 (q = 32): gerechnet wie 48 Faenge ohne Bonus
    r = Calc.Fishing({ n = 40, q = 32, items = { [FISH] = 48 } }, worth)
    eq(r.perCatch, 120, "20 Wert je Fang wie gezaehlt")
    eq(r.base, 100, "20 Wert je Fang ohne Bonus")
    eq(Calc.WithLuremaster(r, 1), 125, "20 mit Rang 1")
    eq(r.perHour, nil, "20 keine Zeit gemessen")

    r = Calc.Fishing({ n = 4, items = { [FISH] = 4 }, secs = 200, nt = 4 }, worth)
    eq(r.perHour, nil, "20 zu wenig Zeit gemessen")
    r = Calc.Fishing({ n = 0, items = {} }, worth)
    eq(r.perCatch, nil, "20 ohne Faenge kein Wert")
    eq(Calc.WithLuremaster(r, 2), nil, "20 ohne Faenge keine Hochrechnung")

    local m = Calc.MergeCatches({
        { n = 10, q = 4, lure = 5, secs = 600, nt = 9, items = { [FISH] = 12 } },
        { n = 30, items = { [FISH] = 18, [MEAL] = 10 } },
    })
    eq(m.n, 40, "20 Faenge zusammen")
    eq(m.q, 4, "20 Bonus-Summe zusammen")
    eq(m.secs, 600, "20 Zeit zusammen")
    eq(m.items[FISH], 30, "20 Fisch zusammen")
    eq(m.items[MEAL], 10, "20 Gericht zusammen")

    -- Beifang ohne Rezept: nur roh im AH oder beim Haendler
    local ctx = { ahPrice = function(id) return id == FISH and 200 or nil end, sell = function(id) return id == MEAL and 50 or (id == FISH and 20 or nil) end }
    eq(Calc.RawWorth(ctx, FISH).best, 190, "20 roh im AH nach Gebuehr")
    eq(Calc.RawWorth(ctx, FISH).how, "raw", "20 im AH verkaufen")
    eq(Calc.RawWorth(ctx, MEAL).best, 50, "20 nur der Haendler nimmt es")
    eq(Calc.RawWorth(ctx, MEAL).how, "vendor", "20 beim Haendler verkaufen")
    eq(Calc.RawWorth(ctx, ROD), nil, "20 ohne jeden Wert")
end

---------------------------------------------------------------------------
-- 21. Kochen und Angeln zusammen: Fundorte und Hauptzutat (dieselben Zahlen wie in tests\test_farm.py,
--     Klasse Cooking)
---------------------------------------------------------------------------
do
    local FISH, SPICE, MEAL = 6000, 6001, 6002
    local places = Calc.CatchPlaces({
        ["Tanaris|Pier"] = { zone = "Tanaris", sub = "Pier", n = 40, items = { [FISH] = 30, [ROD] = 10 } },
        ["Feralas|"] = { zone = "Feralas", sub = "", n = 20, items = { [FISH] = 15, [MEAL] = 5 } },
        ["Azshara|Bucht"] = { zone = "Azshara", sub = "Bucht", n = 4, items = { [FISH] = 4 } },
    })
    eq(#places[FISH], 3, "21 drei Fundorte fuer den Fisch")
    eq(places[FISH][1].key, "Tanaris|Pier", "21 gleicher Anteil: mehr Stueck zuerst")
    eq(places[FISH][1].share, 0.75, "21 Anteil in Tanaris")
    eq(places[FISH][2].key, "Feralas|", "21 dann Feralas")
    eq(places[FISH][3].key, "Azshara|Bucht", "21 das unsichere Gebiet ans Ende")
    eq(places[FISH][3].sure, false, "21 erst vier Stueck gezaehlt")
    eq(places[MEAL][1].share, 0.25, "21 Anteil des Beifangs")
    eq(next(Calc.CatchPlaces({ ["X|"] = { zone = "X", items = { [FISH] = 0 } } })), nil, "21 null Stueck zaehlen nicht")

    local cook = { reagents = { { ids = { SPICE }, qty = 3 }, { ids = { FISH }, qty = 2 } } }
    local function C(prices, vendor)
        return {
            ahPrice = function(id) return prices[id] end,
            vendorBuy = function(id) return vendor and vendor[id] or nil end,
        }
    end
    local id, qty, others = Calc.MainIngredient(C({ [FISH] = 60, [SPICE] = 50 }), cook)
    eq(id, SPICE, "21 ohne weiteres Wissen: der hoechste Wert")
    eq(qty, 3, "21 Menge der Hauptzutat")
    eq(others, 1, "21 eine weitere Zutat")
    eq((Calc.MainIngredient(C({ [FISH] = 60 }, { [SPICE] = 50 }), cook)), FISH, "21 Haendlerware scheidet aus")
    eq((Calc.MainIngredient(C({}, { [SPICE] = 50 }), cook)), FISH, "21 auch ohne Preis fuer den Fisch")
    eq((Calc.MainIngredient(C({ [FISH] = 1, [SPICE] = 50 }), cook, { [FISH] = {} })), FISH, "21 selbst gefangen hat Vorrang")
    eq((Calc.MainIngredient(C({}), cook)), SPICE, "21 Gleichstand: die zuerst genannte")
    eq((Calc.MainIngredient(C({}), { reagents = {} })), nil, "21 Rezept ohne Zutaten")
end

print(("%d Pruefungen bestanden, %d fehlgeschlagen"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
