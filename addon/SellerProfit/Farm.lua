-- SellerProfit - Farm.lua
-- Das Fenster "Farm": die Rohstoffe der Sammelberufe (Erz für die Verhüttung, Fisch und Fleisch für die
-- Kochkunst). Je Rohstoff: wie viel im Auktionshaus liegt, was ein Stück roh und verarbeitet wert ist,
-- wie viel seit dem vorigen Scan aus den Preisstufen verschwunden ist und wie sich der Preis bewegt hat.
local ADDON, ns = ...
local Calc = ns.Calc
local S = ns.Style

local W, H = S.W, S.H
local ROWS, ROW_H = 19, 20
local LIST_TOP = -(S.TOP + 84)
local THIN = 20 -- weniger gelistete Stück des Produkts: der AH-Preis hängt an wenigen Angeboten

-- "verarbeitet": der beste Wert über ein Rezept ohne Bonus; "mit Meisterkoch": dasselbe mit dem Bonus
-- (nur Kochrezepte; ohne eingestellten Rang eine Vorschau mit dem höchsten Rang)
local COLS = {
    { key = "name",   x = 12,  w = 175, justify = "LEFT",  title = "Rohstoff" },
    { key = "listed", x = 192, w = 55,  justify = "RIGHT", title = "im AH" },
    { key = "raw",    x = 252, w = 80,  justify = "RIGHT", title = "roh" },
    { key = "plain",  x = 337, w = 85,  justify = "RIGHT", title = "verarbeitet" },
    { key = "chef",   x = 427, w = 100, justify = "RIGHT", title = "mit Meisterkoch" },
    { key = "best",   x = 532, w = 85,  justify = "RIGHT", title = "bester Wert" },
    { key = "how",    x = 627, w = 215, justify = "LEFT",  title = "so am meisten" },
    { key = "drop",   x = 847, w = 55,  justify = "RIGHT", title = "Abgang" },
    { key = "trend",  x = 912, w = 200, justify = "LEFT",  title = "Preis roh: Tief - Hoch (Scans)" },
}

local GREY, ORANGE, GREEN = "|cff909090", "|cffffa040", "|cff73e68c"

local frame, rows, offset = nil, {}, 0
local list = {}

local function AfterCut(price)
    return math.floor(price * Calc.AH_CUT)
end

-- "als Kupferbarren im AH" / "roh im AH verkaufen" ...
local function HowText(e)
    -- ein noch nicht gelerntes Rezept brächte mehr als alles, was heute geht
    if e.wish then return ORANGE .. "Rezept fehlt: " .. ns.ItemName(e.wish.recipe.out) .. "|r" end
    if e.how == "craft" then
        local top = e.top
        local text = GREEN .. "als " .. ns.ItemName(top.recipe.out)
            .. (top.where == "ah" and " im AH" or " beim Händler") .. "|r"
        -- "!": nur wenige Angebote des Produkts, der Preis ist unsicher
        if top.where == "ah" and top.listed and top.listed < THIN then text = ORANGE .. "! |r" .. text end
        return text
    elseif e.how == "vendor" then
        return "roh beim Händler verkaufen"
    end
    return "roh im AH verkaufen"
end

-- Tief und Hoch des Rohpreises (nach Gebühr) über die gespeicherten Scans, und in wie vielen er gelistet war
local function Trend(e)
    local low, high, n = nil, nil, 0
    for _, h in ipairs(e.history or {}) do
        local p = h[2]
        if p and p > 0 then
            n = n + 1
            if not low or p < low then low = p end
            if not high or p > high then high = p end
        end
    end
    return low, high, n
end

local function TrendText(e)
    local low, high, n = Trend(e)
    if n == 0 then return GREY .. "noch kein Verlauf|r" end
    if n == 1 then return GREY .. "erst ein Scan|r" end
    return ("%s - %s %s(%dx)|r"):format(
        Calc.FormatMoney(AfterCut(low)), Calc.FormatMoney(AfterCut(high)), GREY, n)
end

local function ShowTip(row)
    local e = row.entry
    if not e then return end
    local tip = GameTooltip
    tip:SetOwner(row, "ANCHOR_RIGHT")
    tip:AddLine(ns.ItemName(e.itemID), 1, 0.82, 0)
    tip:AddLine("Wert je Stück, AH-Preise nach 5 % Gebühr", 0.7, 0.7, 0.7)
    tip:AddLine(" ")
    if e.raw then
        tip:AddDoubleLine(("Roh im AH (%d gelistet ab %s)"):format(e.listed or 0, Calc.FormatMoney(e.rawPrice)),
            ns.MoneyText(e.raw), 1, 1, 1, 1, 1, 1)
    else
        tip:AddLine("Roh gerade nicht im AH gelistet.", 0.7, 0.7, 0.7)
    end
    if e.vendor then tip:AddDoubleLine("Roh beim Händler", ns.MoneyText(e.vendor), 1, 1, 1, 1, 1, 1) end
    if #e.routes > 0 then
        tip:AddLine(" ")
        tip:AddLine("Verarbeitet:", 1, 0.82, 0)
        local rank = ns.BonusRank("chef")
        for i, f in ipairs(e.routes) do
            if i > 8 then break end
            local where = f.where == "ah" and " im AH" or " beim Händler"
            tip:AddDoubleLine("  als " .. ns.ItemName(f.recipe.out) .. where, ns.MoneyText(math.floor(f.value)), 1, 1, 1, 1, 1, 1)
            local notes = {}
            if f.unlearned then notes[#notes + 1] = "Rezept noch nicht gelernt" end
            if f.chef then
                if rank > 0 then
                    notes[#notes + 1] = ("mit Meisterkoch Rang %d im Schnitt; ohne Bonus %s"):format(
                        rank, Calc.FormatMoney(math.floor(f.base)))
                else
                    notes[#notes + 1] = "mit Meisterkoch Rang 5 wären es im Schnitt " .. Calc.FormatMoney(math.floor(f.chef))
                end
            end
            if f.other and f.other > 0 then notes[#notes + 1] = "übrige Zutaten " .. Calc.FormatMoney(f.other) .. " abgezogen" end
            if f.where == "ah" and f.listed then
                notes[#notes + 1] = f.listed .. " gelistet" .. (f.listed < THIN and " - wenige Angebote, Preis unsicher" or "")
            end
            if #notes > 0 then tip:AddLine("    " .. table.concat(notes, "; "), 0.6, 0.6, 0.6, true) end
        end
    end
    tip:AddLine(" ")
    if e.drop then
        tip:AddLine(("Abgang seit dem Scan vor %s: %d Stück"):format(ns.AgeText(time() - (e.dropSince or time())), e.drop), 1, 1, 1)
        tip:AddLine("So viele sind aus den Preisstufen verschwunden: verkauft, abgelaufen oder zurückgezogen. "
            .. "Eine Schätzung, kein gezählter Verkauf.", 0.6, 0.6, 0.6, true)
    else
        tip:AddLine("Abgang: noch kein Vergleich (dafür braucht es zwei Scans mit Preisstufen).", 0.6, 0.6, 0.6, true)
    end
    local history = e.history or {}
    if #history > 0 then
        tip:AddLine(" ")
        tip:AddLine("Verlauf (niedrigster gelisteter Preis, gelistete Menge):", 1, 0.82, 0)
        for i = math.max(1, #history - 9), #history do
            local h = history[i]
            if h[2] and h[2] > 0 then
                tip:AddDoubleLine("  " .. date("%d.%m. %H:%M", h[1]), Calc.FormatMoney(h[2]) .. "   " .. h[3] .. " Stück", 0.8, 0.8, 0.8, 1, 1, 1)
            else
                tip:AddDoubleLine("  " .. date("%d.%m. %H:%M", h[1]), "nicht gelistet", 0.8, 0.8, 0.8, 0.6, 0.6, 0.6)
            end
        end
    end
    tip:AddLine(" ")
    tip:AddLine("Der niedrigste gelistete Preis ist der, den man unterbieten müsste - nicht der, zu dem sicher verkauft wird.", 0.6, 0.6, 0.6, true)
    tip:Show()
end

local function FillRow(row, e)
    row.entry = e
    if not e then
        row:Hide()
        return
    end
    row.cells.name:SetText(ns.ItemName(e.itemID))
    S.SetItemIcon(row.icon, e.itemID)
    row.cells.listed:SetText((e.listed and e.listed > 0) and tostring(e.listed) or (GREY .. "-|r"))
    row.cells.raw:SetText(e.raw and ns.MoneyText(e.raw) or (GREY .. "-|r"))
    -- grau: nur über ein Rezept, das noch niemand gelernt hat
    local function Value(v)
        if not v then return GREY .. "-|r" end
        if e.locked then return GREY .. Calc.FormatMoney(math.floor(v)) .. "|r" end
        return ns.MoneyText(math.floor(v))
    end
    row.cells.plain:SetText(Value(e.plain))
    row.cells.chef:SetText(Value(e.chef))
    row.cells.best:SetText(ns.MoneyText(math.floor(e.best)))
    row.cells.how:SetText(HowText(e))
    row.cells.drop:SetText(e.drop and tostring(e.drop) or (GREY .. "?|r"))
    row.cells.trend:SetText(TrendText(e))
    row:Show()
end

local function Draw()
    if not frame or not frame:IsShown() then return end
    local maxOffset = math.max(0, #list - ROWS)
    if offset > maxOffset then offset = maxOffset end
    if offset < 0 then offset = 0 end
    for i = 1, ROWS do FillRow(rows[i], list[offset + i]) end
    local rank = ns.BonusRank("chef")
    if rank > 0 then
        frame.bonus:SetText(("%sMeisterkoch Rang %d ist eingerechnet|r%s: \"mit Meisterkoch\" und \"bester Wert\" sind bei "
            .. "Kochrezepten Durchschnittswerte. Grau = Rezept noch nicht gelernt.|r"):format(GREEN, rank, GREY))
    else
        frame.bonus:SetText(GREY .. "\"mit Meisterkoch\" ist eine Vorschau mit Rang 5 und zählt nicht zum besten Wert "
            .. "(Rang einstellen: Knopf \"Boni\"). Grau = Rezept noch nicht gelernt.|r")
    end
    local m = ns.Market(false)
    if #list == 0 then
        frame.status:SetText("Noch keine Rohstoffe: öffne Kochkunst und die Verhüttung einmal und scanne das Auktionshaus.")
    else
        local age = (m and m.lastScan) and ("Preise von vor " .. ns.AgeText(time() - m.lastScan)) or "noch kein AH-Scan"
        frame.status:SetText(("%d Rohstoffe aus Koch- und Verhüttungsrezepten (gelernt und noch nicht gelernt), "
            .. "der wertvollste zuerst   |   %s"):format(#list, age))
    end
    if #list > 0 then
        frame.range:SetText(("%d-%d von %d"):format(offset + 1, math.min(offset + ROWS, #list), #list))
    else
        frame.range:SetText("")
    end
end

local function Rebuild()
    if not frame or not frame:IsShown() then return end
    list = ns.FarmRows()
    Draw()
end

local queued = false
local function RequestRebuild()
    if queued or not frame or not frame:IsShown() then return end
    queued = true
    C_Timer.After(0.3, function()
        queued = false
        Rebuild()
    end)
end

local function Build()
    frame = S.Window({ name = "SellerProfitFarmFrame", title = "Seller Profit - Farm", w = W, h = H, nav = "farm" })

    frame.status = S.TextLine(frame, -(S.TOP + 8))
    local note = S.TextLine(frame, -(S.TOP + 26))
    note:SetText(GREY .. "Wert je Stück, AH-Preise nach 5 % Gebühr. Abgang = seit dem vorigen Scan aus den Preisstufen "
        .. "verschwunden (Schätzung, kein gezählter Verkauf).|r")
    frame.bonus = S.TextLine(frame, -(S.TOP + 44))

    for _, col in ipairs(COLS) do
        ns.MakeText(frame, "GameFontNormal", col, -(S.TOP + 66)):SetText(col.title)
    end
    S.Rule(frame, LIST_TOP + 3)

    for i = 1, ROWS do
        local row = S.Row(frame, i, W - 16, ROW_H)
        row:SetPoint("TOPLEFT", 8, LIST_TOP - (i - 1) * ROW_H)
        row.cells = {}
        for _, col in ipairs(COLS) do
            row.cells[col.key] = ns.MakeText(row, "GameFontHighlight", { x = col.x - 8, w = col.w, justify = col.justify }, -4)
        end
        S.RowIcon(row, row.cells.name, COLS[1].x - 8, COLS[1].w)
        row:SetScript("OnEnter", ShowTip)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        rows[i] = row
    end

    frame.range = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.range:SetPoint("BOTTOMRIGHT", -12, 10)
    local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    hint:SetPoint("BOTTOMLEFT", 12, 10)
    hint:SetText(GREY .. "Mausrad: blättern   |   Maus auf eine Zeile: alle Verwertungen und der Preisverlauf|r")

    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta)
        offset = offset - delta * 3
        Draw()
    end)
    frame:SetScript("OnShow", Rebuild)
    return frame
end

S.Register("farm", Build)

function ns.ToggleFarm()
    ns.TogglePanel("farm")
end

for _, message in ipairs({ "RECIPES_UPDATED", "PRICES_UPDATED", "ITEMS_UPDATED", "BONUS_UPDATED" }) do
    ns.Listen(message, RequestRebuild)
end
