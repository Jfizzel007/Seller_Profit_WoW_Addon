-- SellerProfit - Recipes.lua
-- Bekannte Rezepte: jedes Berufsfenster, das du öffnest, wird gelesen und für diesen Charakter gespeichert.
-- Gelesen wird über C_TradeSkillUI (die Berufs-API, die der Forever-Client verwendet).
local ADDON, ns = ...

local BASIC = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic

local MAX_RETRIES = 6
local retries = 0
local pending = false
local apiWarned = false
local Queue -- (unten definiert)

local function Retry()
    retries = retries + 1
    if retries <= MAX_RETRIES then C_Timer.After(0.6, Queue) end
end

-- Woher man ein noch nicht gelerntes Rezept bekommt, als schlichter Text - falls der Client das verrät
local function SourceText(T, id)
    if not T.GetRecipeSourceText then return nil end
    local ok, text = pcall(T.GetRecipeSourceText, id)
    if not ok or type(text) ~= "string" then return nil end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|n", " "):gsub("%s+", " ")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return nil end
    if #text > 200 then
        -- kürzen, ohne ein mehrbyteiges Zeichen (Umlaut) zu zerschneiden: das letzte solche Zeichen fällt weg
        text = text:sub(1, 200):gsub("[\192-\255][\128-\191]*$", "")
    end
    return text
end

-- Ein Rezept im Format von Calc.lua; nil für nicht lesbare Rezepte.
-- Rezepte, die das Berufsfenster als noch nicht gelernt aufführt, bekommen unlearned = true.
local function ReadRecipe(T, id)
    local info = T.GetRecipeInfo(id)
    if not info then return nil end
    local schematic = T.GetRecipeSchematic(id, false)
    if not schematic then return nil end
    local yield = schematic.quantityMin
    if type(yield) ~= "number" or yield < 1 then yield = 1 end
    local r = {
        id = id,
        name = info.name or schematic.name or ("Rezept " .. id),
        out = schematic.outputItemID,
        yield = yield, -- sichere Mindestausbeute
        yieldMax = schematic.quantityMax,
        reagents = {},
    }
    if not info.learned then
        r.unlearned = true
        r.source = SourceText(T, id)
    end
    for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
        -- Pflichtzutaten: die normalen ("Basic") und alles, was das Spiel als erforderlich markiert.
        -- Optionale Zusätze zählen nicht zu den Kosten.
        local needed = BASIC == nil or slot.reagentType == BASIC or slot.required == true
        if needed then
            local ids = {}
            for _, reagent in ipairs(slot.reagents or {}) do
                if type(reagent.itemID) == "number" then ids[#ids + 1] = reagent.itemID end
            end
            local qty = slot.quantityRequired
            if #ids > 0 and type(qty) == "number" and qty > 0 then
                r.reagents[#r.reagents + 1] = { ids = ids, qty = qty }
            else
                r.odd = true -- Pflichtzutat ohne Gegenstand oder Menge: Kosten unbekannt
            end
        end
    end
    return r
end

-- Gehört die Rezeptliste schon zum angezeigten Beruf? Direkt nach einem Wechsel des Berufsfensters kann
-- das Spiel kurz noch die Rezepte des vorherigen Berufs liefern.
local function ListMatches(T, base, firstID)
    if not (T.GetProfessionInfoByRecipeID and firstID) then return true end
    local ok, pinfo = pcall(T.GetProfessionInfoByRecipeID, firstID)
    if not ok or type(pinfo) ~= "table" then return true end
    local known = false
    for _, id in ipairs({ pinfo.professionID, pinfo.parentProfessionID }) do
        if type(id) == "number" and id ~= 0 then
            known = true
            if id == base.professionID then return true end
        end
    end
    for _, name in ipairs({ pinfo.professionName, pinfo.parentProfessionName }) do
        if type(name) == "string" and name ~= "" then
            known = true
            if name == base.professionName then return true end
        end
    end
    return not known
end

local function Scan()
    local T = C_TradeSkillUI
    if not (T and T.GetAllRecipeIDs and T.GetRecipeInfo and T.GetRecipeSchematic and T.GetBaseProfessionInfo) then
        if not apiWarned then
            apiWarned = true
            ns.Print("Die Berufs-API (C_TradeSkillUI) fehlt in diesem Client - Rezepte können nicht gelesen werden.")
        end
        return
    end
    if not (ns.db and ns.charKey) then return end
    -- nur die eigenen Berufe: kein verlinkter Beruf, kein Gildenberuf, kein NPC-Handwerk
    if T.IsTradeSkillLinked and T.IsTradeSkillLinked() then return end
    if T.IsTradeSkillGuild and T.IsTradeSkillGuild() then return end
    if T.IsNPCCrafting and T.IsNPCCrafting() then return end
    if (T.IsTradeSkillReady and not T.IsTradeSkillReady()) or (T.IsDataSourceChanging and T.IsDataSourceChanging()) then
        return Retry()
    end
    local base = T.GetBaseProfessionInfo()
    if type(base) ~= "table" or type(base.professionID) ~= "number" or base.professionID == 0
        or type(base.professionName) ~= "string" or base.professionName == "" then
        return Retry()
    end
    local ids = T.GetAllRecipeIDs() or {}
    if #ids == 0 then return Retry() end
    if not ListMatches(T, base, ids[1]) then return Retry() end
    retries = 0

    local list, learned = {}, 0
    for _, id in ipairs(ids) do
        local ok, r = pcall(ReadRecipe, T, id)
        if ok and r then
            list[#list + 1] = r
            if not r.unlearned then learned = learned + 1 end
        end
    end

    local mine = ns.db.recipes[ns.charKey] or {}
    ns.db.recipes[ns.charKey] = mine
    local old = mine[base.professionID]
    -- count = gelernte Rezepte; unlearned = vom Berufsfenster als noch nicht gelernt aufgeführte
    mine[base.professionID] = {
        name = base.professionName, scanned = time(), count = learned, unlearned = #list - learned, list = list,
    }
    if not old or old.count ~= learned or (old.unlearned or 0) ~= #list - learned then
        ns.Print(("%s: %d gelernte Rezepte gespeichert, %d weitere noch nicht gelernt."):format(
            base.professionName, learned, #list - learned))
    end
    ns.RecipesChanged()
    ns.Fire("RECIPES_UPDATED")
end

-- Mehrere Ereignisse kurz hintereinander lösen nur einen Lesevorgang aus
function Queue()
    if pending then return end
    pending = true
    C_Timer.After(0.5, function()
        pending = false
        local ok, err = pcall(Scan)
        if not ok then geterrorhandler()(err) end
    end)
end

for _, event in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED" }) do
    ns.On(event, function()
        retries = 0
        Queue()
    end)
end

---------------------------------------------------------------------------
-- Abfragen über alle Charaktere
---------------------------------------------------------------------------
local merged, makers

function ns.RecipesChanged()
    merged, makers = nil, nil
end

-- Alle Rezepte aller Charaktere, je Rezept einmal:
--   list   = { { id, name, out, yield, reagents, odd, prof, profID, crafters = { Name, ... },
--                learners = { Name, ... }, unlearned, source }, ... }
--            crafters: wer es gelernt hat; learners: wer den Beruf hat, es aber noch nicht kann;
--            unlearned = true: noch kein Charakter hat es gelernt
--   makers = { [itemID] = { recipe, ... } }   wer was herstellt (für Zwischenprodukte) - nur gelernte Rezepte
function ns.AllRecipes()
    if merged then return merged, makers end
    local byID = {}
    merged, makers = {}, {}
    for charKey, byProf in pairs(ns.db and ns.db.recipes or {}) do
        local c = ns.db.chars[charKey]
        local who = c and c.name or "?"
        for profID, data in pairs(byProf) do
            for _, r in ipairs(data.list or {}) do
                local entry = byID[r.id]
                if not entry then
                    entry = {
                        id = r.id, name = r.name, out = r.out, yield = r.yield, yieldMax = r.yieldMax,
                        reagents = r.reagents, odd = r.odd, prof = data.name, profID = profID,
                        crafters = {}, learners = {}, source = r.source,
                    }
                    byID[r.id] = entry
                    merged[#merged + 1] = entry
                end
                if r.unlearned then
                    entry.learners[#entry.learners + 1] = who
                else
                    entry.crafters[#entry.crafters + 1] = who
                end
            end
        end
    end
    for _, entry in ipairs(merged) do
        if #entry.crafters == 0 then
            entry.unlearned = true
        elseif entry.out then
            makers[entry.out] = makers[entry.out] or {}
            table.insert(makers[entry.out], entry)
        end
    end
    return merged, makers
end

-- Alle Gegenstände, die ein gelerntes Rezept als Zutat braucht (auch Zwischenprodukte), sortiert.
-- Für diese werden beim Scan die Preisstufen gelesen.
function ns.MaterialIDs()
    local list = ns.AllRecipes()
    local seen, ids = {}, {}
    for _, recipe in ipairs(list) do
        if not recipe.unlearned then
            for _, rg in ipairs(recipe.reagents or {}) do
                for _, id in ipairs(rg.ids or {}) do
                    if not seen[id] then
                        seen[id] = true
                        ids[#ids + 1] = id
                    end
                end
            end
        end
    end
    table.sort(ids)
    return ids
end

-- Gegenstände, deren Preisverlauf im Spiel mitgeführt wird: alle Zutaten und alle Produkte der Rezepte
function ns.TrackedIDs()
    local list = ns.AllRecipes()
    local seen = {}
    for _, recipe in ipairs(list) do
        if recipe.out then seen[recipe.out] = true end
        for _, rg in ipairs(recipe.reagents or {}) do
            for _, id in ipairs(rg.ids or {}) do seen[id] = true end
        end
    end
    return seen
end

-- Der Rechenkontext für Calc.lua: Preise, Händlerwerte, Bestand und wer was herstellt
local function Context(mk)
    return {
        buy = ns.BuyOffer, sell = ns.VendorSell, makers = mk, owned = ns.Owned,
        ahPrice = ns.AHPrice, ahListed = ns.AHListed, vendorBuy = ns.VendorBuy,
        -- Vermächtnis-Boni (Bonus.lua): Meisterkoch erhöht die durchschnittliche Ausbeute der Kochrezepte
        bonus = ns.BonusPct, bonusPreview = ns.BonusPreviewPct,
    }
end

-- Jedes Rezept mit Gegenstand bewertet (gelernte und noch nicht gelernte), unsortiert.
-- Welche davon je Verkaufsweg angezeigt werden, entscheidet Calc.Split.
-- Rückgabe: rows, total (Anzahl aller Rezepte)
function ns.BuildResults()
    local list, mk = ns.AllRecipes()
    local ctx = Context(mk)
    -- Namen und Händlerwerte aller Materialien anfordern: sie werden mit gespeichert und stehen damit
    -- auch der Auswertung auf dem PC zur Verfügung
    for id in pairs(ns.TrackedIDs()) do ns.ItemInfo(id) end
    local rows = {}
    for _, recipe in ipairs(list) do
        if recipe.out then rows[#rows + 1] = ns.Calc.Evaluate(ctx, recipe) end
    end
    return rows, #list
end

-- Für das Fenster "Kochen": nur die Kochrezepte bewertet (gelernte und noch nicht gelernte), dazu der
-- Rechenkontext (für Calc.MainIngredient). Dieselbe Bewertung wie in ns.BuildResults.
function ns.CookingResults()
    local list, mk = ns.AllRecipes()
    local ctx = Context(mk)
    local rows = {}
    for _, recipe in ipairs(list) do
        if recipe.profID == 185 and recipe.out and not recipe.odd then
            rows[#rows + 1] = ns.Calc.Evaluate(ctx, recipe)
        end
    end
    return rows, ctx
end

-- Einkaufszettel für `crafts` Herstellungen eines Rezepts (siehe Calc.Shopping); revenueEach = Erlös einer
-- Herstellung auf dem gewählten Verkaufsweg oder nil
function ns.ShoppingFor(recipe, crafts, revenueEach)
    local _, mk = ns.AllRecipes()
    return ns.Calc.Shopping(Context(mk), recipe, crafts, revenueEach)
end

-- Die Sammelberufe: ihre Rezepte verarbeiten gesammelte Rohstoffe (Fisch, Fleisch, Erz)
local FARM_PROFESSIONS = { [185] = true, [186] = true } -- Kochkunst, Bergbau (Verhüttung)

-- Für das Angel-Fenster: die Bewertung jedes Rohstoffs der Koch- und Verhüttungsrezepte, nach Item-ID
-- (Einträge wie bei Calc.Farm), dazu der Rechenkontext - damit lässt sich auch Beifang ohne Rezept bewerten
-- (Calc.RawWorth).
function ns.WorthIndex()
    local list, mk = ns.AllRecipes()
    local recipes = {}
    for _, recipe in ipairs(list) do
        if FARM_PROFESSIONS[recipe.profID] then recipes[#recipes + 1] = recipe end
    end
    local ctx = Context(mk)
    local index = {}
    for _, e in ipairs(ns.Calc.Farm(ctx, recipes)) do index[e.itemID] = e end
    return index, ctx
end

-- Rohstoffe der Koch- und Verhüttungsrezepte: roh verkaufen oder verarbeiten? (siehe Calc.Farm)
-- Auch noch nicht gelernte Rezepte zählen mit - sie sind als solche markiert und gelten nicht als "bester Wert".
-- Jeder Eintrag bekommt dazu history (Preisverlauf der letzten Scans) und drop / dropSince (geschätzter
-- Abgang aus den Preisstufen seit dem Scan davor).
function ns.FarmRows()
    local list, mk = ns.AllRecipes()
    local recipes = {}
    for _, recipe in ipairs(list) do
        if FARM_PROFESSIONS[recipe.profID] then recipes[#recipes + 1] = recipe end
    end
    local rows = ns.Calc.Farm(Context(mk), recipes)
    local m = ns.Market(false)
    for _, e in ipairs(rows) do
        local price = m and m.prices[e.itemID]
        e.history = m and m.history and m.history[e.itemID] or nil
        if price and not price.gone then
            e.drop, e.dropSince = price.drop, price.dropSince
        end
    end
    return rows
end
