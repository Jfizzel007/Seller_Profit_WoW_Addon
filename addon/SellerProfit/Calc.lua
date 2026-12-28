-- SellerProfit - Calc.lua
-- Reine Rechenlogik ohne WoW-API. Läuft im Spiel und ausserhalb (tests/test_calc.lua).
-- Alle Geldwerte sind ganzzahlige Kupferwerte.
local ADDON, ns = ...
ns = ns or {}

local Calc = {}
ns.Calc = Calc

-- Wie viele Herstellungsstufen hintereinander geprüft werden (Erz -> Barren -> Teil -> Waffe ...)
Calc.MAX_DEPTH = 6

local floor = math.floor

---------------------------------------------------------------------------
-- Datenformate
--
-- recipe = {
--   id       = Rezept-ID,
--   name     = Anzeigename,
--   out      = Item-ID des hergestellten Gegenstands (nil: kein Gegenstand),
--   yield    = sichere Mindestausbeute pro Herstellung,
--   reagents = { { ids = { itemID, ... }, qty = Menge }, ... }   (ids: gleichwertige Alternativen),
--   odd      = true, wenn eine Pflichtzutat kein Gegenstand ist (Kosten unbekannt),
-- }
--
-- ctx = {
--   buy(itemID)  -> nil (nicht kaufbar / Preis unbekannt) oder
--                   { unit = Kupfer pro Stück, avail = gelistete Menge oder nil, src = "ah" | "vendor", age = Sekunden,
--                     tiers = { { Stückpreis, Menge }, ... } Preisstufen, günstigste zuerst (nil: nicht erfasst) },
--   sell(itemID) -> Händler-Verkaufspreis pro Stück; 0 = nicht verkaufbar; nil = unbekannt,
--   makers       = { [itemID] = { recipe, ... } }  Rezepte, die diesen Gegenstand herstellen,
--   bonus(recipe)        -> Chance in Prozent (0-100) auf ein zusätzliches Stück je Herstellung, mit dem
--                           eingestellten Rang (Vermächtnis-Bonus "Meisterkoch"); fehlt die Funktion: 0,
--   bonusPreview(recipe) -> dieselbe Chance für die Spalte "mit Meisterkoch" im Farm-Fenster: der eingestellte
--                           Rang, ohne Einstellung der höchste; nil, wenn der Bonus für das Rezept nicht gilt,
-- }
---------------------------------------------------------------------------

-- Erlös einer Herstellung: `unit` Kupfer je Stück, `yield` sichere Stück, dazu mit `pct` Prozent Chance ein
-- weiteres Stück. Mit Bonus ist das ein Durchschnittswert über viele Herstellungen, kein sicherer Erlös.
-- Annahme (vorsichtige Lesart): der Bonus bringt EIN Stück mehr, auch wenn das Rezept mehrere herstellt.
function Calc.Revenue(unit, yield, pct)
    return unit * yield + floor(unit * (pct or 0) / 100)
end

-- Ganze Herstellungen, die für `qty` Stück nötig sind
local function CraftsNeeded(qty, yield)
    return floor((qty + yield - 1) / yield)
end

-- Was `qty` Stück kosten, wenn man die Preisstufen von der günstigsten an aufkauft.
-- Rückgabe: Kosten, enough (false: es ist weniger gelistet; der Rest zählt dann zum teuersten bekannten
-- Preis und die Kosten sind nur eine Untergrenze). nil, wenn es keine Stufe gibt.
function Calc.TierCost(tiers, qty)
    local left, cost, last = qty, 0, nil
    for _, tier in ipairs(tiers) do
        if left <= 0 then break end
        local take = left < tier[2] and left or tier[2]
        cost = cost + take * tier[1]
        left = left - take
        last = tier[1]
    end
    if not last then return nil, false end
    if left > 0 then return cost + left * last, false end
    return cost, true
end

local function BuyNode(ctx, itemID, qty)
    local offer = ctx.buy(itemID)
    if not offer or type(offer.unit) ~= "number" or offer.unit <= 0 then return nil end
    local cost, short, exact
    if offer.tiers and #offer.tiers > 0 then
        local enough
        cost, enough = Calc.TierCost(offer.tiers, qty)
        short = not enough
        exact = true
    end
    if not cost then
        -- ohne Preisstufen: alles zum niedrigsten Preis. Das stimmt sicher nur für Händlerware.
        cost = offer.unit * qty
        short = offer.avail ~= nil and offer.avail < qty
        exact = offer.src == "vendor"
    end
    return {
        itemID = itemID, qty = qty, how = "buy",
        unit = offer.unit, cost = cost,
        src = offer.src or "ah", avail = offer.avail, age = offer.age,
        -- weniger gelistet als benötigt: der Preis ist dann nur eine Untergrenze
        short = short or nil,
        -- exact: die Kosten stammen aus Preisstufen (oder vom Händler), nicht nur aus dem niedrigsten Preis
        exact = exact or nil,
    }
end

local Acquire -- (unten definiert)

-- Die günstigste der gleichwertigen Alternativen einer Zutat
local function BestAlternative(ctx, ids, qty, allowCraft, visiting, depth)
    local best
    for _, id in ipairs(ids or {}) do
        local node = Acquire(ctx, id, qty, allowCraft, visiting, depth)
        if not best then
            best = node
        elseif node.cost and (not best.cost or node.cost < best.cost) then
            best = node
        end
    end
    return best
end

-- `qty` Stück selbst herstellen: das günstigste bekannte Rezept, nur ganze Herstellungen.
-- nil, wenn es kein Rezept gibt oder eine Zutat nicht beschaffbar ist.
local function CraftNode(ctx, itemID, qty, visiting, depth)
    local makers = ctx.makers and ctx.makers[itemID]
    if not makers or depth >= Calc.MAX_DEPTH or visiting[itemID] then return nil end
    visiting[itemID] = true -- Schutz vor Kreisen (A aus B, B aus A)
    local best
    for _, recipe in ipairs(makers) do
        local yield = recipe.yield or 1
        if yield > 0 and not recipe.odd and recipe.reagents and #recipe.reagents > 0 then
            local crafts = CraftsNeeded(qty, yield)
            local total, parts = 0, {}
            for _, rg in ipairs(recipe.reagents) do
                local part = BestAlternative(ctx, rg.ids, rg.qty * crafts, true, visiting, depth + 1)
                if not part or not part.cost then total = nil break end
                total = total + part.cost
                parts[#parts + 1] = part
            end
            if total and (not best or total < best.cost) then
                best = {
                    itemID = itemID, qty = qty, how = "craft", cost = total,
                    recipe = recipe, crafts = crafts, made = crafts * yield, surplus = crafts * yield - qty,
                    parts = parts,
                }
            end
        end
    end
    visiting[itemID] = nil
    return best
end

-- `qty` Stück beschaffen: kaufen oder (wenn erlaubt und günstiger) herstellen.
-- Bei gleichen Kosten wird gekauft (weniger Arbeitsschritte).
function Acquire(ctx, itemID, qty, allowCraft, visiting, depth)
    local buy = BuyNode(ctx, itemID, qty)
    local craft = allowCraft and CraftNode(ctx, itemID, qty, visiting, depth) or nil
    if craft and (not buy or craft.cost < buy.cost) then
        craft.buyCost = buy and buy.cost or nil -- was Kaufen gekostet hätte (zum Vergleich)
        return craft
    end
    if buy then
        buy.craftCost = craft and craft.cost or nil
        return buy
    end
    return { itemID = itemID, qty = qty, missing = true }
end

-- Hinweise aus dem ganzen Baum einsammeln
local function Collect(parts, plan)
    for _, p in ipairs(parts) do
        if p.how == "buy" then
            if p.short then plan.short = true end
            if not p.exact then plan.inexact = true end
            if p.src == "vendor" then plan.vendor = true end
            if p.age and (not plan.maxAge or p.age > plan.maxAge) then plan.maxAge = p.age end
        elseif p.how == "craft" then
            plan.crafted = plan.crafted or {}
            plan.crafted[#plan.crafted + 1] = p.itemID
            Collect(p.parts, plan)
        end
    end
end

-- Materialkosten für `times` Herstellungen (Standard: eine).
-- allowCraft = false: alle direkten Zutaten kaufen. true: je Zutat der günstigere Weg (kaufen / herstellen).
local function Plan(ctx, recipe, allowCraft, times)
    times = times or 1
    local plan = { parts = {}, missing = {}, cost = 0 }
    local visiting = {}
    if recipe.out then visiting[recipe.out] = true end -- das Produkt ist nie seine eigene Zutat
    for _, rg in ipairs(recipe.reagents or {}) do
        local part = BestAlternative(ctx, rg.ids, rg.qty * times, allowCraft, visiting, 1)
        if not part then part = { itemID = rg.ids and rg.ids[1], qty = rg.qty * times, missing = true } end
        plan.parts[#plan.parts + 1] = part
        if part.cost then
            if plan.cost then plan.cost = plan.cost + part.cost end
        else
            plan.cost = nil
            plan.missing[#plan.missing + 1] = part.itemID
        end
    end
    if recipe.odd then
        plan.cost = nil
        plan.odd = true
    end
    Collect(plan.parts, plan)
    return plan
end

Calc.BATCH_CAP = 2000     -- so viele Herstellungen werden höchstens durchgerechnet
Calc.BATCH_PATIENCE = 5   -- so viele Schritte ohne neuen Bestwert, bevor abgebrochen wird

-- Für wie viele Herstellungen lohnt sich ein Rezept? Mit jeder weiteren Herstellung müssen teurere
-- Preisstufen gekauft werden. Gesucht ist die Anzahl mit dem höchsten Gesamtgewinn.
-- `revenue` = Händlererlös einer Herstellung. Jedes Rezept wird für sich gerechnet: dass zwei Rezepte
-- dasselbe günstige Material brauchen, bleibt unberücksichtigt.
-- Rückgabe: { crafts, profit (Gesamtgewinn), cost (Gesamtkosten), limit } oder nil (kein Gewinn, oder ein
-- Preis stammt nicht aus Preisstufen). limit: "price" (danach wird Material zu teuer), "stock" (mehr ist
-- nicht gelistet), "cap" (Rechengrenze erreicht - es lohnt sich für mindestens so viele).
function Calc.Batch(ctx, recipe, revenue, cap)
    cap = cap or Calc.BATCH_CAP
    local best, misses, limit = nil, 0, "cap"
    for n = 1, cap do
        local plan = Plan(ctx, recipe, true, n)
        if not plan.cost or plan.inexact then return nil end
        if plan.short then
            limit = "stock"
            break
        end
        local profit = revenue * n - plan.cost
        if not best or profit > best.profit then
            best = { crafts = n, profit = profit, cost = plan.cost }
            misses = 0
        else
            misses = misses + 1
            if misses >= Calc.BATCH_PATIENCE then
                limit = "price"
                break
            end
        end
    end
    if not best or best.profit <= 0 then return nil end
    if limit == "cap" and best.crafts < cap then limit = "price" end
    best.limit = limit
    return best
end

-- Der Preis der teuersten Stufe, die man für `qty` Stück noch kaufen muss ("kaufen bis"); nil ohne Stufen
function Calc.TierTop(tiers, qty)
    local left, last = qty, nil
    for _, tier in ipairs(tiers) do
        if left <= 0 then break end
        left = left - (left < tier[2] and left or tier[2])
        last = tier[1]
    end
    return last
end

-- Einkaufszettel für `crafts` Herstellungen über den günstigsten Weg (dieselbe Rechnung wie
-- Pricing.shopping in tools\sp_report.py). revenueEach = Erlös einer Herstellung auf dem gewählten
-- Verkaufsweg (nil: unbekannt). Rückgabe: nil (ein Preis fehlt) oder
--   { crafts, cost, revenue, profit,
--     items = { { itemID, qty, cost, upTo, short, exact, src, limit }, ... }  teuerster Posten zuerst
--     steps = { { recipe, crafts }, ... }  was herzustellen ist, Zwischenprodukte zuerst }
--   upTo   bis zu diesem Stückpreis muss gekauft werden
--   limit  höchster Durchschnittspreis, bei dem die ganze Menge noch keinen Verlust bringt
-- Dasselbe Material aus mehreren Zweigen wird zusammengezählt und als eine Menge über die Preisstufen
-- gerechnet - die Kosten können deshalb etwas über der Summe der Einzelrechnungen liegen.
function Calc.Shopping(ctx, recipe, crafts, revenueEach)
    local plan = Plan(ctx, recipe, true, crafts)
    if not plan.cost then return nil end
    local buys, items, steps, stepList = {}, {}, {}, {}
    local function Walk(parts)
        for _, p in ipairs(parts) do
            if p.how == "buy" then
                local b = buys[p.itemID]
                if not b then
                    b = { itemID = p.itemID, qty = 0 }
                    buys[p.itemID] = b
                    items[#items + 1] = b
                end
                b.qty = b.qty + p.qty
            elseif p.how == "craft" then
                Walk(p.parts) -- erst die Zutaten, dann der Schritt selbst
                local s = steps[p.recipe.id]
                if not s then
                    s = { recipe = p.recipe, crafts = 0 }
                    steps[p.recipe.id] = s
                    stepList[#stepList + 1] = s
                end
                s.crafts = s.crafts + p.crafts
            end
        end
    end
    Walk(plan.parts)
    local total = 0
    for _, b in ipairs(items) do
        local node = BuyNode(ctx, b.itemID, b.qty)
        if not node then return nil end
        local offer = ctx.buy(b.itemID)
        b.cost, b.short, b.exact, b.src = node.cost, node.short, node.exact, node.src
        b.upTo = (offer.tiers and #offer.tiers > 0) and Calc.TierTop(offer.tiers, b.qty) or node.unit
        total = total + b.cost
    end
    local revenue = revenueEach and revenueEach * crafts or nil
    if revenue then
        for _, b in ipairs(items) do
            b.limit = floor((revenue - (total - b.cost)) / b.qty)
        end
    end
    table.sort(items, function(a, b)
        if a.cost ~= b.cost then return a.cost > b.cost end
        return a.itemID < b.itemID
    end)
    stepList[#stepList + 1] = { recipe = recipe, crafts = crafts }
    return {
        crafts = crafts, cost = total, revenue = revenue, profit = revenue and (revenue - total) or nil,
        items = items, steps = stepList,
    }
end

---------------------------------------------------------------------------
-- Herstellen aus dem Bestand (ohne Zukauf)
---------------------------------------------------------------------------
Calc.STOCK_CAP = 500   -- so viele Herstellungen aus dem Bestand werden höchstens durchgerechnet
Calc.AH_CUT = 0.95     -- was nach der Auktionshaus-Gebühr von 5 % bleibt

local function CopyTable(t)
    local copy = {}
    for k, v in pairs(t) do copy[k] = v end
    return copy
end

local Take -- (unten definiert)

-- Die erste gleichwertige Alternative, die sich aus dem Bestand decken lässt.
-- Rückgabe: der fortgeschriebene Verbrauch (neue Tabelle) oder nil
local function TakeAny(ctx, ids, qty, used, visiting, depth)
    for _, id in ipairs(ids or {}) do
        local trial = CopyTable(used)
        if Take(ctx, id, qty, trial, visiting, depth) then return trial end
    end
    return nil
end

-- `qty` Stück aus dem Bestand decken: erst direkt, den Rest durch Herstellen aus Bestand.
-- used = { [itemID] = verbraucht } wird fortgeschrieben (negativ: Überschuss einer Herstellung).
-- Bei false ist `used` unbrauchbar - der Aufrufer arbeitet deshalb immer auf einer Kopie.
function Take(ctx, itemID, qty, used, visiting, depth)
    local have = (ctx.owned(itemID) or 0) - (used[itemID] or 0)
    local direct = 0
    if have > 0 then direct = have < qty and have or qty end
    if direct > 0 then used[itemID] = (used[itemID] or 0) + direct end
    local rest = qty - direct
    if rest == 0 then return true end
    local makers = ctx.makers and ctx.makers[itemID]
    if not makers or depth >= Calc.MAX_DEPTH or visiting[itemID] then return false end
    visiting[itemID] = true
    for _, recipe in ipairs(makers) do
        local yield = recipe.yield or 1
        if yield > 0 and not recipe.odd and recipe.reagents and #recipe.reagents > 0 then
            local crafts = CraftsNeeded(rest, yield)
            local trial = CopyTable(used)
            for _, rg in ipairs(recipe.reagents) do
                trial = TakeAny(ctx, rg.ids, rg.qty * crafts, trial, visiting, depth + 1)
                if not trial then break end
            end
            if trial then
                local surplus = crafts * yield - rest
                if surplus > 0 then trial[itemID] = (trial[itemID] or 0) - surplus end
                for k in pairs(used) do used[k] = nil end
                for k, v in pairs(trial) do used[k] = v end
                visiting[itemID] = nil
                return true
            end
        end
    end
    visiting[itemID] = nil
    return false
end

-- Wie oft lässt sich ein Rezept ganz ohne Zukauf herstellen, und was wird dabei verbraucht?
-- Braucht ctx.owned(itemID) -> Stück im Besitz und ctx.ahPrice(itemID) -> niedrigster AH-Preis oder nil.
-- Rückgabe: nil oder { crafts, used = { { itemID, qty }, ... }, value, unpriced }
--   value     was das verbrauchte Material zum niedrigsten AH-Preis wert wäre (vor Gebühr)
--   unpriced  Anzahl verbrauchter Materialien ohne AH-Preis (value ist dann nur eine Untergrenze)
-- Jedes Rezept wird für sich gerechnet.
function Calc.FromStock(ctx, recipe, cap)
    if not ctx.owned or recipe.odd or not recipe.reagents or #recipe.reagents == 0 then return nil end
    cap = cap or Calc.STOCK_CAP
    local best, bestUsed
    for n = 1, cap do
        local used = {}
        for _, rg in ipairs(recipe.reagents) do
            local visiting = {}
            if recipe.out then visiting[recipe.out] = true end
            used = TakeAny(ctx, rg.ids, rg.qty * n, used, visiting, 1)
            if not used then break end
        end
        if not used then break end
        best, bestUsed = n, used
    end
    if not best then return nil end
    local stock = { crafts = best, used = {}, value = 0, unpriced = 0 }
    for itemID, qty in pairs(bestUsed) do
        if qty > 0 then
            stock.used[#stock.used + 1] = { itemID = itemID, qty = qty }
            local unit = ctx.ahPrice and ctx.ahPrice(itemID)
            if unit and unit > 0 then
                stock.value = stock.value + unit * qty
            else
                stock.unpriced = stock.unpriced + 1
            end
        end
    end
    table.sort(stock.used, function(a, b) return a.itemID < b.itemID end)
    return stock
end

-- Ein Rezept bewerten (eine Herstellung).
-- Ergebnis:
--   revenue     Händlererlös = yield x Händlerpreis (nil: unbekannt / nicht verkaufbar)
--   bonusPct    Chance in Prozent auf ein zusätzliches Stück (nur gesetzt, wenn ein Bonus gilt). revenue und
--               ahRevenue sind dann Durchschnittswerte; revenueBase / ahRevenueBase sind die Erlöse ohne Bonus.
--               Als Zwischenprodukt zählt weiter nur die sichere Ausbeute.
--   sellUnknown Händlerpreis noch nicht bekannt      unsellable  kein Händler kauft es      noItem  kein Gegenstand
--   buy         Plan "alle Zutaten kaufen"            best        Plan "günstigster Weg"
--   profitBuy / profitBest   Gewinn je Variante (nil: unvollständig - es wird kein Preis erfunden)
--   roiBest     Gewinn pro investiertem Kupfer (günstigster Weg)
--   batch       für wie viele Herstellungen es sich lohnt (siehe Calc.Batch; nil ohne Preisstufen)
--   stock       was sich aus dem Bestand ohne Zukauf herstellen lässt (siehe Calc.FromStock), dazu
--               stock.material (Wert des verbrauchten Materials roh im AH nach Gebühr), stock.revenue /
--               stock.ahRevenue (Erlös des Hergestellten beim Händler / im AH) und stock.advantage /
--               stock.ahAdvantage (Erlös - material: so viel bringt Herstellen mehr als der Rohverkauf)
function Calc.Evaluate(ctx, recipe)
    local res = { recipe = recipe, yield = recipe.yield or 1 }
    local pct = ctx.bonus and ctx.bonus(recipe) or 0
    if pct > 0 then res.bonusPct = pct end
    if not recipe.out then
        res.noItem = true
    else
        local sell = ctx.sell(recipe.out)
        if sell == nil then
            res.sellUnknown = true
        elseif sell <= 0 then
            res.unsellable = true
        else
            res.sellUnit = sell
            res.revenueBase = sell * res.yield
            res.revenue = Calc.Revenue(sell, res.yield, pct)
        end
    end
    res.buy = Plan(ctx, recipe, false)
    res.best = Plan(ctx, recipe, true)
    if res.revenue then
        if res.buy.cost then
            res.profitBuy = res.revenue - res.buy.cost
            -- höchster Stückpreis je Zutat, bei dem (alle anderen Preise unverändert) noch kein Verlust entsteht
            for _, part in ipairs(res.buy.parts) do
                part.maxUnit = floor((res.revenue - (res.buy.cost - part.cost)) / part.qty)
            end
        end
        if res.best.cost then
            res.profitBest = res.revenue - res.best.cost
            if res.best.cost > 0 then res.roiBest = res.profitBest / res.best.cost end
            if res.profitBest > 0 and not res.best.inexact and not res.best.short then
                res.batch = Calc.Batch(ctx, recipe, res.revenue)
            end
        end
    end
    -- Zweiter Verkaufsweg: das Produkt im Auktionshaus verkaufen. Gerechnet mit dem niedrigsten gelisteten
    -- Preis nach Gebühr - das ist der Preis, den man unterbieten müsste, kein sicherer Erlös.
    local ahUnit = recipe.out and ctx.ahPrice and ctx.ahPrice(recipe.out)
    if ahUnit and ahUnit > 0 then
        res.ahUnit = ahUnit
        res.ahListed = ctx.ahListed and ctx.ahListed(recipe.out) or nil
        local net = floor(ahUnit * Calc.AH_CUT)
        res.ahRevenueBase = net * res.yield
        res.ahRevenue = Calc.Revenue(net, res.yield, pct)
        if res.buy.cost then res.ahProfitBuy = res.ahRevenue - res.buy.cost end
        if res.best.cost then res.ahProfitBest = res.ahRevenue - res.best.cost end
    end
    -- Aus dem Bestand: was das verbrauchte Material roh im AH brächte, verglichen mit dem Erlös des
    -- Hergestellten auf beiden Verkaufswegen. advantage / ahAdvantage: so viel bringt Herstellen mehr.
    -- (Ein Rezept, das noch niemand gelernt hat, lässt sich auch aus dem Bestand nicht herstellen.)
    local stock = not recipe.unlearned and Calc.FromStock(ctx, recipe) or nil
    if stock then
        stock.material = floor(stock.value * Calc.AH_CUT)
        if res.revenue then
            stock.revenue = res.revenue * stock.crafts
            stock.advantage = stock.revenue - stock.material
        end
        if res.ahRevenue then
            stock.ahRevenue = res.ahRevenue * stock.crafts
            stock.ahAdvantage = stock.ahRevenue - stock.material
        end
        res.stock = stock
    end
    return res
end

-- Die Felder eines Ergebnisses je Verkaufsweg ("vendor": beim Händler, "ah": im Auktionshaus)
Calc.ROUTES = {
    vendor = { revenue = "revenue", profitBuy = "profitBuy", profitBest = "profitBest" },
    ah = { revenue = "ahRevenue", profitBuy = "ahProfitBuy", profitBest = "ahProfitBest" },
}

-- Die Ergebnisse für einen Verkaufsweg aufteilen:
--   known      gelernte Rezepte, die auf diesem Weg etwas einbringen können
--   unlearned  dasselbe für Rezepte, die noch kein Charakter gelernt hat
--   hidden     Anzahl ohne Erlös auf diesem Weg (kein Händler kauft es / nicht im AH gelistet)
function Calc.Split(results, route)
    local known, unlearned, hidden = {}, {}, 0
    for _, res in ipairs(results) do
        local visible
        if route == "ah" then
            visible = res.ahUnit ~= nil
        else
            visible = not res.unsellable and not res.noItem
        end
        if not visible then
            hidden = hidden + 1
        elseif res.recipe.unlearned then
            unlearned[#unlearned + 1] = res
        else
            known[#known + 1] = res
        end
    end
    return known, unlearned, hidden
end

-- Beste zuerst: nach Gewinn (günstigster Weg), unvollständige ans Ende.
-- key: das Gewinnfeld des Verkaufswegs (Standard "profitBest", fürs Auktionshaus "ahProfitBest")
function Calc.Sort(results, key)
    key = key or "profitBest"
    table.sort(results, function(a, b)
        local pa, pb = a[key], b[key]
        if (pa ~= nil) ~= (pb ~= nil) then return pa ~= nil end
        if pa and pb and pa ~= pb then return pa > pb end
        local na, nb = a.recipe.name or "", b.recipe.name or ""
        if na ~= nb then return na < nb end
        return (a.recipe.id or 0) < (b.recipe.id or 0)
    end)
    return results
end

-- Überblick über bewertete Rezepte:
--   profit      Anzahl mit Gewinn > 0 (günstigster Weg)
--   loss        Anzahl ohne Gewinn (0 oder Verlust)
--   incomplete  Anzahl ohne Ergebnis (ein Preis fehlt)
--   noSell      davon: Händlerpreis noch unbekannt
--   missing     { { itemID, count }, ... } welche Zutat bei wie vielen Rezepten fehlt, häufigste zuerst
--   stock       Anzahl, die sich aus dem Bestand ohne Zukauf herstellen lässt
function Calc.Summarize(results, key)
    key = key or "profitBest"
    local sum = { profit = 0, loss = 0, incomplete = 0, noSell = 0, missing = {}, stock = 0 }
    local counts = {}
    for _, res in ipairs(results) do
        if res.stock then sum.stock = sum.stock + 1 end
        if res[key] == nil then
            sum.incomplete = sum.incomplete + 1
            if res.sellUnknown then sum.noSell = sum.noSell + 1 end
            local seen = {}
            for _, id in ipairs(res.best and res.best.missing or {}) do
                if id and not seen[id] then
                    seen[id] = true
                    counts[id] = (counts[id] or 0) + 1
                end
            end
        elseif res[key] > 0 then
            sum.profit = sum.profit + 1
        else
            sum.loss = sum.loss + 1
        end
    end
    for id, n in pairs(counts) do sum.missing[#sum.missing + 1] = { itemID = id, count = n } end
    table.sort(sum.missing, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.itemID < b.itemID
    end)
    return sum
end

-- Auswahl für die Anzeige: "all", "profit" (Gewinn > 0), "incomplete" (ein Preis fehlt) oder
-- "stock" (aus dem Bestand herstellbar; sortiert danach, wie viel Herstellen mehr bringt als das
-- Material im AH zu verkaufen)
function Calc.Filter(results, mode, key)
    key = key or "profitBest"
    if mode ~= "profit" and mode ~= "incomplete" and mode ~= "stock" then return results end
    local out = {}
    for _, res in ipairs(results) do
        local keep
        if mode == "profit" then
            keep = res[key] ~= nil and res[key] > 0
        elseif mode == "stock" then
            keep = res.stock ~= nil
        else
            keep = res[key] == nil
        end
        if keep then out[#out + 1] = res end
    end
    if mode == "stock" then
        -- der Vorteil gegenüber dem Rohverkauf, auf dem gewählten Verkaufsweg
        local adv = key == "ahProfitBest" and "ahAdvantage" or "advantage"
        table.sort(out, function(a, b)
            local va, vb = a.stock[adv] or -math.huge, b.stock[adv] or -math.huge
            if va ~= vb then return va > vb end
            return (a.recipe.id or 0) < (b.recipe.id or 0)
        end)
    end
    return out
end

-- 12345 -> false, 1, 23, 45   (negativ, Gold, Silber, Kupfer)
function Calc.SplitMoney(copper)
    local neg = copper < 0
    if neg then copper = -copper end
    copper = floor(copper + 0.5)
    return neg, floor(copper / 10000), floor(copper % 10000 / 100), copper % 100
end

-- 12345 -> "1g 23s 45c"
function Calc.FormatMoney(copper)
    if copper == nil then return "?" end
    local neg, g, s, c = Calc.SplitMoney(copper)
    local text
    if g > 0 then
        text = g .. "g " .. s .. "s " .. c .. "c"
    elseif s > 0 then
        text = s .. "s " .. c .. "c"
    else
        text = c .. "c"
    end
    return neg and ("-" .. text) or text
end

---------------------------------------------------------------------------
-- Farm: was ist ein gesammelter Rohstoff wert - roh verkauft oder verarbeitet?
-- Ein Rohstoff ist die Hauptzutat eines Rezepts (die wertvollste Zutat), die sich nicht selbst herstellen
-- lässt. AH-Werte sind der niedrigste gelistete Preis nach Gebühr; die übrigen Zutaten werden zum
-- günstigsten Preis abgezogen. Dieselbe Rechnung wie tools\sp_farm.py.
-- Braucht ctx.ahPrice(itemID), ctx.ahListed(itemID), ctx.sell(itemID), ctx.vendorBuy(itemID), ctx.makers.
---------------------------------------------------------------------------
-- Günstigster Stückpreis einer Zutat (AH oder Händler); nil, wenn unbekannt
local function UnitCost(ctx, ids)
    local best
    for _, id in ipairs(ids or {}) do
        local p = ctx.ahPrice(id)
        if p and (not best or p < best) then best = p end
        local v = ctx.vendorBuy and ctx.vendorBuy(id)
        if v and (not best or v < best) then best = v end
    end
    return best
end

-- Die wertvollste Zutat eines Rezepts: itemID, Menge, Kosten der übrigen Zutaten.
-- nil, wenn der Preis einer übrigen Zutat fehlt - dann lässt sich der Wert nicht zuordnen.
local function MainInput(ctx, recipe)
    local bestID, bestQty, bestValue, total = nil, nil, nil, 0
    for _, rg in ipairs(recipe.reagents or {}) do
        local cost = UnitCost(ctx, rg.ids)
        if not cost then
            -- eine Zutat ohne Preis kann nur dann die Hauptzutat sein, wenn sie die einzige ist
            if #recipe.reagents > 1 then return nil end
            cost = 0
        end
        local value = cost * rg.qty
        total = total + value
        if not bestValue or value > bestValue then
            bestID, bestQty, bestValue = rg.ids[1], rg.qty, value
        end
    end
    if not bestID then return nil end
    return bestID, bestQty, total - bestValue
end

-- Rückgabe: { { itemID, raw (Wert roh im AH nach Gebühr oder nil), rawPrice, listed, vendor (Händlerwert oder
-- nil), routes = { { value, base, chef, where = "ah" | "vendor", recipe, other, listed, unlearned }, ... }
-- bester zuerst, best (höchster Wert je Stück), how = "raw" | "vendor" | "craft", top, plain, chef, locked,
-- wish }, ... } - der wertvollste zuerst
--   Je Verwertung: base = Wert ohne Bonus, value = mit dem eingestellten Bonus, chef = Wert für die Spalte
--   "mit Meisterkoch" (siehe ctx.bonusPreview; nil, wenn der Bonus für das Rezept nicht gilt),
--   unlearned = das Rezept hat noch niemand gelernt.
--   Je Rohstoff: best / how / top (die beste Verwertung) zählen nur, was sich heute machen lässt - also nur
--   gelernte Rezepte, mit dem eingestellten Bonus. plain / chef = der höchste base- bzw. chef-Wert der
--   gelernten Rezepte; gibt es keines, der der noch nicht gelernten (dann locked = true).
--   wish = die beste Verwertung über ein noch nicht gelerntes Rezept, wenn sie mehr brächte als best.
function Calc.Farm(ctx, recipes)
    local byItem, list = {}, {}
    for _, r in ipairs(recipes) do
        if not r.odd and r.out then
            local item, qty, other = MainInput(ctx, r)
            if item and not (ctx.makers and ctx.makers[item]) then
                local e = byItem[item]
                if not e then
                    local p = ctx.ahPrice(item)
                    local sell = ctx.sell(item)
                    e = {
                        itemID = item, rawPrice = p, raw = p and floor(p * Calc.AH_CUT) or nil,
                        listed = p and ctx.ahListed and ctx.ahListed(item) or 0,
                        vendor = (sell and sell > 0) and sell or nil, routes = {},
                    }
                    byItem[item] = e
                    list[#list + 1] = e
                end
                local yield = r.yield or 1
                local pct = ctx.bonus and ctx.bonus(r) or 0
                local preview = ctx.bonusPreview and ctx.bonusPreview(r) or nil
                local outPrice, outSell = ctx.ahPrice(r.out), ctx.sell(r.out)
                -- unit: was ein Stück des Produkts auf diesem Verkaufsweg einbringt
                local function AddRoute(unit, where, listed)
                    e.routes[#e.routes + 1] = {
                        value = (Calc.Revenue(unit, yield, pct) - other) / qty,
                        base = (unit * yield - other) / qty,
                        chef = preview and (Calc.Revenue(unit, yield, preview) - other) / qty or nil,
                        where = where, recipe = r, other = other, listed = listed,
                        unlearned = r.unlearned and true or nil,
                    }
                end
                if outPrice then
                    AddRoute(floor(outPrice * Calc.AH_CUT), "ah", ctx.ahListed and ctx.ahListed(r.out) or nil)
                end
                if outSell and outSell > 0 then AddRoute(outSell, "vendor", nil) end
            end
        end
    end
    local out = {}
    for _, e in ipairs(list) do
        table.sort(e.routes, function(a, b) return a.value > b.value end)
        local best, how = e.raw, e.raw and "raw" or nil
        if e.vendor and (not best or e.vendor > best) then best, how = e.vendor, "vendor" end
        -- die beste Verwertung über ein gelerntes Rezept
        local top
        for _, f in ipairs(e.routes) do
            if not f.unlearned then
                top = f
                break
            end
        end
        if top and (not best or top.value > best) then best, how = top.value, "craft" end
        -- Spaltenwerte: gelernte Rezepte; gibt es keines, die noch nicht gelernten
        for _, f in ipairs(e.routes) do
            if (f.unlearned == true) == (top == nil) then
                if not e.plain or f.base > e.plain then e.plain = f.base end
                if f.chef and (not e.chef or f.chef > e.chef) then e.chef = f.chef end
            end
        end
        if not top and e.plain then e.locked = true end
        if best then
            for _, f in ipairs(e.routes) do
                if f.unlearned and f.value > best then
                    e.wish = f
                    break
                end
            end
            e.best, e.how, e.top = best, how, top
            out[#out + 1] = e
        end
    end
    table.sort(out, function(a, b)
        if a.best ~= b.best then return a.best > b.best end
        return a.itemID < b.itemID
    end)
    return out
end

-- Was ein Gegenstand wert ist, der in keinem Rezept als Rohstoff vorkommt (z. B. Beifang beim Angeln):
-- ein Eintrag in der Form von Calc.Farm ohne Verwertungen; nil, wenn er weder im AH gelistet ist noch
-- einen Händlerwert hat.
function Calc.RawWorth(ctx, itemID)
    local p = ctx.ahPrice(itemID)
    local sell = ctx.sell(itemID)
    local e = {
        itemID = itemID, rawPrice = p, raw = p and floor(p * Calc.AH_CUT) or nil,
        listed = p and ctx.ahListed and ctx.ahListed(itemID) or 0,
        vendor = (sell and sell > 0) and sell or nil, routes = {},
    }
    local best, how = e.raw, e.raw and "raw" or nil
    if e.vendor and (not best or e.vendor > best) then best, how = e.vendor, "vendor" end
    if not best then return nil end
    e.best, e.how = best, how
    return e
end

---------------------------------------------------------------------------
-- Angeln: was ist ein Fang in einem Gebiet im Schnitt wert? Dieselbe Rechnung wie tools\sp_farm.py.
-- rec = { n = gezählte Fänge, q = Summe der Ködermeister-Ränge über die Fänge, bei denen der Bonus galt,
--         items = { [itemID] = Stück }, secs = gemessene Angelzeit in Sekunden, nt = Fänge in dieser Zeit }
-- worth(itemID) -> bester Wert eines Stücks in Kupfer oder nil (unbekannt)
--
-- Ködermeister (Vermächtnis-Bonus): mit aktivem Köder je Rang 25 % Chance auf einen zusätzlichen Fisch.
-- Fänge, bei denen der Bonus galt, enthalten im Schnitt (1 + Rang/4)-mal so viele Stück; um den Wert ohne
-- Bonus zu schätzen, wird deshalb durch n + q/4 statt durch n geteilt.
-- Annahme: der Bonus vervielfacht alles am Haken, nicht nur Fische.
--
-- Rückgabe: { catches, pieces, rows = { { itemID, count, share, value (je Stück oder nil), sum }, ... }
--   (größter Wertbeitrag zuerst), value (Wert aller gezählten Stücke), unpriced (Stück ohne Wert),
--   perCatch (Wert je Fang, wie gezählt), base (Wert je Fang ohne Ködermeister),
--   perHour (Fänge je Stunde oder nil) }
---------------------------------------------------------------------------
Calc.FISH_MIN_SECS = 300   -- erst ab so viel gemessener Angelzeit gibt es eine Angabe "Fänge je Stunde"
Calc.FISH_MIN_TIMED = 5    -- ... und ab so vielen Fängen in dieser Zeit

function Calc.Fishing(rec, worth)
    local n, q = rec.n or 0, rec.q or 0
    local rows, value, pieces, unpriced = {}, 0, 0, 0
    for itemID, count in pairs(rec.items or {}) do
        if count > 0 then
            local each = worth(itemID)
            pieces = pieces + count
            if each == nil then
                unpriced = unpriced + count
            else
                value = value + each * count
            end
            rows[#rows + 1] = { itemID = itemID, count = count, value = each, sum = each and each * count or nil }
        end
    end
    for _, row in ipairs(rows) do row.share = row.count / pieces end
    table.sort(rows, function(a, b)
        local sa, sb = a.sum or 0, b.sum or 0
        if sa ~= sb then return sa > sb end
        if a.count ~= b.count then return a.count > b.count end
        return a.itemID < b.itemID
    end)
    local secs, timed = rec.secs or 0, rec.nt or 0
    local res = { catches = n, pieces = pieces, rows = rows, value = value, unpriced = unpriced }
    if n > 0 then
        res.perCatch = value / n
        res.base = value / (n + q / 4)
    end
    if secs >= Calc.FISH_MIN_SECS and timed >= Calc.FISH_MIN_TIMED then
        res.perHour = timed * 3600 / secs
    end
    return res
end

-- Wert je Fang mit Ködermeister Rang `rank` und aktivem Köder (nil ohne Fänge)
function Calc.WithLuremaster(res, rank)
    if not res.base then return nil end
    return res.base * (1 + rank / 4)
end

-- Mehrere Gebiete zu einem zusammenzählen
function Calc.MergeCatches(records)
    local out = { n = 0, q = 0, lure = 0, secs = 0, nt = 0, items = {} }
    for _, rec in ipairs(records) do
        for _, key in ipairs({ "n", "q", "lure", "secs", "nt" }) do
            out[key] = out[key] + (rec[key] or 0)
        end
        for itemID, count in pairs(rec.items or {}) do
            out.items[itemID] = (out.items[itemID] or 0) + count
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Kochen und Angeln zusammen (Fenster "Kochen"): wo wurde ein Gegenstand gefangen, und welche Zutat eines
-- Rezepts ist die gesammelte (Fisch, Fleisch)? Dieselbe Rechnung wie tools\sp_farm.py.
---------------------------------------------------------------------------
Calc.PLACE_MIN = 10   -- unter so vielen gezählten Stück gilt der Anteil eines Gebiets noch als unsicher

-- zones = die gezählten Angelfänge (SellerProfitDB.fishing.zones).
-- Rückgabe: { [itemID] = { { key, zone, sub, count, pieces, share, sure }, ... } } - je Gegenstand die Gebiete,
-- in denen er gefangen wurde. share = sein Anteil an allen dort gezählten Stücken; sure = dort wurden
-- mindestens PLACE_MIN Stück gezählt. Reihenfolge: sichere Gebiete zuerst, dann der höchste Anteil.
function Calc.CatchPlaces(zones)
    local out = {}
    for key, z in pairs(zones or {}) do
        if type(z) == "table" and type(z.items) == "table" then
            local pieces = 0
            for _, count in pairs(z.items) do
                if count > 0 then pieces = pieces + count end
            end
            for itemID, count in pairs(z.items) do
                if count > 0 then
                    out[itemID] = out[itemID] or {}
                    table.insert(out[itemID], {
                        key = key, zone = z.zone, sub = z.sub, count = count, pieces = pieces,
                        share = count / pieces, sure = pieces >= Calc.PLACE_MIN,
                    })
                end
            end
        end
    end
    for _, list in pairs(out) do
        table.sort(list, function(a, b)
            if a.sure ~= b.sure then return a.sure end
            if a.share ~= b.share then return a.share > b.share end
            if a.count ~= b.count then return a.count > b.count end
            return a.key < b.key
        end)
    end
    return out
end

-- Die gesammelte Hauptzutat eines Rezepts. Vorrang hat eine selbst gefangene Zutat (caught[itemID]), dann
-- eine, die kein Händler verkauft (Gewürze scheiden so aus), dann der höchste Wert (Menge x günstigster
-- Preis, ohne Preis 0); bei Gleichstand die zuerst genannte.
-- Rückgabe: itemID, Menge, Zahl der übrigen Zutaten - nil bei einem Rezept ohne Zutaten.
function Calc.MainIngredient(ctx, recipe, caught)
    local bestID, bestQty, bestRank, bestValue
    local reagents = recipe.reagents or {}
    for _, rg in ipairs(reagents) do
        local ids = rg.ids or {}
        local id, vendor, isCaught = ids[1], false, false
        for _, alt in ipairs(ids) do
            if ctx.vendorBuy and ctx.vendorBuy(alt) then vendor = true end
            if caught and caught[alt] and not isCaught then id, isCaught = alt, true end
        end
        if id then
            local rank = (isCaught and 2 or 0) + (vendor and 0 or 1)
            local value = (UnitCost(ctx, ids) or 0) * rg.qty
            if not bestRank or rank > bestRank or (rank == bestRank and value > bestValue) then
                bestID, bestQty, bestRank, bestValue = id, rg.qty, rank, value
            end
        end
    end
    if not bestID then return nil end
    return bestID, bestQty, #reagents - 1
end

---------------------------------------------------------------------------
-- Scan-Schnappschuss als Text (Format 1): "itemID:Mindestpreis:Menge;..." nach itemID sortiert.
-- Wird in den SavedVariables abgelegt und später vom Importer auf dem PC gelesen.
---------------------------------------------------------------------------
local Codec = {}
ns.Codec = Codec
Codec.FORMAT = 1

-- items = { [itemID] = { p = Mindestpreis, n = Menge } }  ->  Text, Anzahl
function Codec.Encode(items)
    local ids = {}
    for id in pairs(items) do ids[#ids + 1] = id end
    table.sort(ids)
    local parts = {}
    for i, id in ipairs(ids) do
        local e = items[id]
        parts[i] = id .. ":" .. e.p .. ":" .. e.n
    end
    return table.concat(parts, ";"), #ids
end

-- Preisstufen als Text: "itemID=Preis*Menge,Preis*Menge;..." nach itemID sortiert, je Gegenstand günstigste
-- Stufe zuerst. Ein "+" am Ende eines Gegenstands heißt: es gab weitere Angebote, die nicht gelesen wurden.
-- tiers = { [itemID] = { { Preis, Menge }, ..., partial = true/nil } }  ->  Text, Anzahl
function Codec.EncodeTiers(tiers)
    local ids = {}
    for id in pairs(tiers) do ids[#ids + 1] = id end
    table.sort(ids)
    local parts = {}
    for i, id in ipairs(ids) do
        local steps = {}
        for j, tier in ipairs(tiers[id]) do steps[j] = tier[1] .. "*" .. tier[2] end
        parts[i] = id .. "=" .. table.concat(steps, ",") .. (tiers[id].partial and "+" or "")
    end
    return table.concat(parts, ";"), #ids
end

-- Angebote { { Preis, Menge }, ... } zu Preisstufen zusammenfassen: nach Preis sortiert, gleiche Preise
-- addiert, höchstens `max` Stufen. Rückgabe: Stufen, truncated (true: es gab mehr Stufen als `max`)
function Codec.MergeTiers(rows, max)
    table.sort(rows, function(a, b) return a[1] < b[1] end)
    local tiers, truncated = {}, false
    for _, row in ipairs(rows) do
        local last = tiers[#tiers]
        if last and last[1] == row[1] then
            last[2] = last[2] + row[2]
        elseif #tiers < max then
            tiers[#tiers + 1] = { row[1], row[2] }
        else
            truncated = true
            break
        end
    end
    return tiers, truncated
end

-- Abgang zwischen zwei Scans: wie viele Stück sind aus den Preisstufen des früheren Scans verschwunden?
-- prev, cur = Preisstufen { { Preis, Menge }, ... } (mit .partial, wenn die Liste abgeschnitten wurde).
-- Gezählt wird je Preis der Rückgang der Menge, und nur bis zu dem Preis, den beide Listen abdecken.
-- Das ist eine Schätzung: verschwundene Stücke können verkauft, abgelaufen oder zurückgezogen sein, und was
-- zwischen den Scans eingestellt und gleich gekauft wurde, ist unsichtbar. nil ohne Vergleichsdaten.
function Codec.TierDrop(prev, cur)
    if type(prev) ~= "table" or type(cur) ~= "table" or #prev == 0 or #cur == 0 then return nil end
    local limit = math.huge
    if prev.partial then limit = prev[#prev][1] end
    if cur.partial and cur[#cur][1] < limit then limit = cur[#cur][1] end
    local now = {}
    for _, tier in ipairs(cur) do now[tier[1]] = tier[2] end
    local gone = 0
    for _, tier in ipairs(prev) do
        if tier[1] <= limit then
            local d = tier[2] - (now[tier[1]] or 0)
            if d > 0 then gone = gone + d end
        end
    end
    return gone
end

function Codec.Decode(text)
    local items = {}
    for id, p, n in (text or ""):gmatch("(%d+):(%d+):(%d+)") do
        items[tonumber(id)] = { p = tonumber(p), n = tonumber(n) }
    end
    return items
end

return ns
