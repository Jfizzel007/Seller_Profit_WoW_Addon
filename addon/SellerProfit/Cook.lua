-- SellerProfit - Cook.lua
-- Fenster "Kochen": Kochen und Angeln zusammen, vom Rezept aus gesehen. Je Kochrezept:
--   das Gericht, die gesammelte Hauptzutat (Fisch, Fleisch) mit Menge, was ein Stück der Zutat im
--   Auktionshaus kostet, was alle Zutaten einer Herstellung kosten, was ein Stück des Gerichts im
--   Auktionshaus kostet, der Gewinn beim Verkauf im Auktionshaus und beim Händler - und wo du die Zutat
--   schon gefangen hast.
--
-- Kosten, Erlös und Gewinn sind dieselben Zahlen wie im Fenster "Rezepte" unter "Zutaten kaufen"
-- (Calc.Evaluate). Neu sind nur die Hauptzutat (Calc.MainIngredient) und der Fundort (Calc.CatchPlaces).
--
-- Der Fundort stammt ausschließlich aus deinen eigenen, mitgezählten Angelfängen (Fish.lua). Das Addon bringt
-- keine Liste mit, welcher Fisch wo vorkommt; für Fleisch (Beute von Gegnern) kennt es keinen Fundort.
-- Dieses Fenster benutzt keine Spielfunktion, die nicht schon ein anderes Fenster benutzt.
local ADDON, ns = ...
local Calc = ns.Calc
local S = ns.Style

local GREY, ORANGE, GREEN, RED = "|cff909090", "|cffffa040", "|cff73e68c", "|cffff6060"

local COLS = {
    { key = "name",    x = 12,  w = 195, justify = "LEFT",  title = "Gericht" },
    { key = "ing",     x = 212, w = 180, justify = "LEFT",  title = "Zutat" },
    { key = "rawAH",   x = 397, w = 85,  justify = "RIGHT", title = "Zutat im AH" },
    { key = "cost",    x = 487, w = 75,  justify = "RIGHT", title = "Kosten" },
    { key = "outAH",   x = 567, w = 95,  justify = "RIGHT", title = "Gericht im AH" },
    { key = "ahGain",  x = 667, w = 80,  justify = "RIGHT", title = "Gewinn AH" },
    { key = "vGain",   x = 752, w = 100, justify = "RIGHT", title = "Gewinn Händler" },
    { key = "place",   x = 867, w = 241, justify = "LEFT",  title = "Fundort (eigene Fänge)" },
}

local win
local onlyCaught, onlyLearned = false, false

local function Money(value)
    if not value then return GREY .. "-|r" end
    return ns.MoneyText(value)
end

local function PlaceName(p)
    if p.sub and p.sub ~= "" then return p.sub .. ", " .. (p.zone or "?") end
    return p.zone or "?"
end

local function PlaceShare(p)
    if not p.sure then return ("erst %d Stück gezählt"):format(p.pieces) end
    return ("%d %%"):format(math.floor(p.share * 100 + 0.5))
end

-- Der beste der beiden Gewinne einer Zeile (nil: keiner bekannt)
local function BestGain(r)
    local a, b = r.res.ahProfitBuy, r.res.profitBuy
    if a and b then return math.max(a, b) end
    return a or b
end

local function Fill(row, r)
    local res, recipe = r.res, r.res.recipe
    local name = ns.ItemName(recipe.out)
    row.cells.name:SetText(recipe.unlearned and (GREY .. name .. "|r") or name)
    S.SetItemIcon(row.icon, recipe.out)
    if r.main then
        local text = r.qty .. " x " .. ns.ItemName(r.main)
        if r.others > 0 then text = text .. GREY .. " +" .. r.others .. "|r" end
        row.cells.ing:SetText(text)
    else
        row.cells.ing:SetText(GREY .. "-|r")
    end
    row.cells.rawAH:SetText(r.main and Money(ns.AHPrice(r.main)) or (GREY .. "-|r"))
    row.cells.cost:SetText(res.buy.cost and Money(res.buy.cost) or (GREY .. "?|r"))
    row.cells.outAH:SetText(Money(res.ahUnit))
    row.cells.ahGain:SetText(res.ahProfitBuy and Money(res.ahProfitBuy) or (GREY .. "-|r"))
    row.cells.vGain:SetText(res.profitBuy and Money(res.profitBuy) or (GREY .. "-|r"))
    if r.places then
        local first = r.places[1]
        local text = PlaceName(first) .. GREY .. " (" .. PlaceShare(first) .. ")|r"
        if #r.places > 1 then text = text .. GREY .. " +" .. (#r.places - 1) .. "|r" end
        row.cells.place:SetText(text)
    else
        row.cells.place:SetText(GREY .. "noch nicht gefangen|r")
    end
end

local function ShowTip(row)
    local r = row.entry
    if not r then return end
    local res, recipe = r.res, r.res.recipe
    local tip = GameTooltip
    tip:SetOwner(row, "ANCHOR_RIGHT")
    tip:AddLine(ns.ItemName(recipe.out), 1, 0.82, 0)
    if recipe.unlearned then
        tip:AddLine("Rezept noch nicht gelernt.", 1, 0.63, 0.25)
        if recipe.learners and #recipe.learners > 0 then
            tip:AddLine("Kochkunst hat: " .. table.concat(recipe.learners, ", "), 0.7, 0.7, 0.7, true)
        end
        if recipe.source then tip:AddLine("Woher: " .. recipe.source, 0.7, 0.7, 0.7, true) end
    else
        tip:AddLine("Gelernt von: " .. table.concat(recipe.crafters or {}, ", "), 0.7, 0.7, 0.7, true)
    end

    tip:AddLine(" ")
    tip:AddLine("Zutaten für eine Herstellung:", 1, 0.82, 0)
    for _, part in ipairs(res.buy.parts or {}) do
        local label = ("  %d x %s"):format(part.qty or 0, ns.ItemName(part.itemID))
        if part.cost then
            local where = part.src == "vendor" and " (Händler)" or ""
            tip:AddDoubleLine(label .. where, ns.MoneyText(part.cost), 1, 1, 1, 1, 1, 1)
        else
            tip:AddDoubleLine(label, RED .. "kein Preis|r", 1, 1, 1, 1, 1, 1)
        end
    end
    if res.buy.cost then tip:AddDoubleLine("Kosten zusammen", ns.MoneyText(res.buy.cost), 1, 0.82, 0, 1, 1, 1) end

    tip:AddLine(" ")
    local yield = tostring(res.yield)
    if res.bonusPct then yield = (("%.1f"):format(res.yield + res.bonusPct / 100):gsub("%.", ",")) end
    tip:AddLine(("Ergebnis: %s x %s"):format(yield, ns.ItemName(recipe.out)), 1, 0.82, 0)
    if res.bonusPct then
        tip:AddLine(("Meisterkoch eingerechnet (%d %% Chance auf ein Stück mehr) - Durchschnittswerte."):format(
            res.bonusPct), 0.45, 0.9, 0.55, true)
    end
    if res.ahUnit then
        tip:AddDoubleLine(("  im AH ab %s je Stück, %d gelistet"):format(Calc.FormatMoney(res.ahUnit), res.ahListed or 0),
            ns.MoneyText(res.ahRevenue), 1, 1, 1, 1, 1, 1)
        if res.ahProfitBuy then tip:AddDoubleLine("  Gewinn im AH (nach 5 % Gebühr)", ns.MoneyText(res.ahProfitBuy), 1, 1, 1, 1, 1, 1) end
    else
        tip:AddLine("  Das Gericht ist gerade nicht im AH gelistet.", 0.7, 0.7, 0.7)
    end
    if res.revenue then
        tip:AddDoubleLine("  beim Händler", ns.MoneyText(res.revenue), 1, 1, 1, 1, 1, 1)
        if res.profitBuy then tip:AddDoubleLine("  Gewinn beim Händler", ns.MoneyText(res.profitBuy), 1, 1, 1, 1, 1, 1) end
    end

    if r.main then
        tip:AddLine(" ")
        tip:AddLine("Wo du " .. ns.ItemName(r.main) .. " gefangen hast:", 1, 0.82, 0)
        if r.places then
            for i, p in ipairs(r.places) do
                if i > 8 then break end
                tip:AddDoubleLine("  " .. PlaceName(p), ("%d Stück, %s"):format(p.count, PlaceShare(p)), 1, 1, 1, 0.8, 0.8, 0.8)
            end
            tip:AddLine("Prozent: Anteil an allen Stücken, die du dort am Haken hattest.", 0.6, 0.6, 0.6, true)
        else
            tip:AddLine("  Noch nie mitgezählt. Das Addon kennt Fundorte nur aus deinen eigenen Angelfängen; "
                .. "Fleisch von Gegnern zählt es nicht.", 0.7, 0.7, 0.7, true)
        end
    end
    tip:AddLine(" ")
    tip:AddLine("AH-Werte: niedrigster gelisteter Preis - der Preis, den man unterbieten müsste, kein sicherer Erlös.", 0.6, 0.6, 0.6, true)
    tip:AddLine("Klick: Einkaufszettel", 1, 0.82, 0)
    tip:Show()
end

local function Rebuild()
    if not (win and win:IsShown()) then return end
    local zones = ns.db and ns.db.fishing and ns.db.fishing.zones or {}
    local places = Calc.CatchPlaces(zones)
    local caught = {}
    for itemID in pairs(places) do caught[itemID] = true end

    local list, total, learned, withCatch = {}, 0, 0, 0
    local results, ctx = ns.CookingResults()
    for _, res in ipairs(results) do
        local recipe = res.recipe
        local main, qty, others = Calc.MainIngredient(ctx, recipe, caught)
        local r = { res = res, main = main, qty = qty, others = others or 0, places = main and places[main] or nil }
        r.gain = BestGain(r)
        total = total + 1
        if not recipe.unlearned then learned = learned + 1 end
        if r.places then withCatch = withCatch + 1 end
        if not (onlyCaught and not r.places) and not (onlyLearned and recipe.unlearned) then
            list[#list + 1] = r
        end
    end
    -- der höchste Gewinn zuerst (der bessere der beiden Verkaufswege); Zeilen ohne Gewinnangabe ans Ende
    table.sort(list, function(a, b)
        if (a.gain ~= nil) ~= (b.gain ~= nil) then return a.gain ~= nil end
        if a.gain and a.gain ~= b.gain then return a.gain > b.gain end
        return ns.ItemName(a.res.recipe.out) < ns.ItemName(b.res.recipe.out)
    end)
    win.list = list

    win.caughtButton:SetText(onlyCaught and "Zutat: selbst gefangen" or "Zutat: alle")
    win.learnedButton:SetText(onlyLearned and "Rezepte: gelernte" or "Rezepte: alle")

    local m = ns.Market(false)
    local age = (m and m.lastScan) and ("Preise von vor " .. ns.AgeText(time() - m.lastScan))
        or (RED .. "noch kein AH-Scan|r")
    local parts = {
        ("%d Kochrezepte (%d gelernt), bei %d hast du die Zutat schon gefangen"):format(total, learned, withCatch), age,
    }
    local chef = ns.BonusRank("chef")
    if chef > 0 then parts[#parts + 1] = GREEN .. "Meisterkoch " .. chef .. " im Schnitt eingerechnet|r" end
    win.lines[1]:SetText(table.concat(parts, "   |   "))
    if total == 0 then
        win.lines[2]:SetText(ORANGE .. "Noch keine Kochrezepte gelesen: öffne einmal das Fenster der Kochkunst.|r")
    else
        win.lines[2]:SetText(GREY .. "Zutat im AH / Gericht im AH: niedrigster gelisteter Preis je Stück. Kosten: alle "
            .. "Zutaten einer Herstellung. Gewinn AH: nach 5 % Gebühr - kein sicherer Erlös.|r")
    end
    win.lines[3]:SetText(GREY .. "Fundort: nur aus deinen eigenen Angelfängen (Prozent = Anteil an allem, was dort am "
        .. "Haken war). Grau: Rezept noch nicht gelernt. Höchster Gewinn zuerst.|r")
    win.Redraw()
end

local queued = false
local function RequestRebuild()
    if queued or not (win and win:IsShown()) then return end
    queued = true
    C_Timer.After(0.3, function()
        queued = false
        Rebuild()
    end)
end

S.Register("cook", function()
    win = ns.NewListWindow({
        name = "SellerProfitCookFrame", title = "Seller Profit - Kochen", w = S.W, h = S.H, cols = COLS,
        rows = 19, top = -(S.TOP + 84), fill = Fill, tip = ShowTip, nav = "cook", icon = true,
        hint = "Klick auf eine Zeile: Einkaufszettel   |   Maus auf eine Zeile: alle Zutaten und alle Fundorte   |   Mausrad: blättern",
        click = function(row)
            local r = row.entry
            if not r then return end
            -- der Verkaufsweg mit dem höheren Gewinn
            local res = r.res
            local route = "vendor"
            if res.ahProfitBuy and (not res.profitBuy or res.ahProfitBuy > res.profitBuy) then route = "ah" end
            ns.OpenShopping(res, route)
        end,
    })
    win.learnedButton = S.Button(win, "Rezepte: alle", 150, 20, function()
        onlyLearned = not onlyLearned
        win.offset = 0
        Rebuild()
    end)
    win.learnedButton:SetPoint("TOPRIGHT", win.close, "TOPLEFT", -8, 0)
    win.caughtButton = S.Button(win, "Zutat: alle", 180, 20, function()
        onlyCaught = not onlyCaught
        win.offset = 0
        Rebuild()
    end)
    win.caughtButton:SetPoint("TOPRIGHT", win.learnedButton, "TOPLEFT", -8, 0)
    win:SetScript("OnShow", Rebuild)
    return win
end)

function ns.ToggleCooking()
    ns.TogglePanel("cook")
end

for _, message in ipairs({ "FISHING_UPDATED", "PRICES_UPDATED", "ITEMS_UPDATED", "RECIPES_UPDATED", "BONUS_UPDATED" }) do
    ns.Listen(message, RequestRebuild)
end
