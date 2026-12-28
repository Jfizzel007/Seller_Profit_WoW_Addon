-- SellerProfit - Bonus.lua
-- Vermächtnis-Boni, die in die Rechnung eingehen. Das Addon kann die Ränge nicht aus dem Spiel lesen (dafür
-- ist keine geprüfte Funktion bekannt): du stellst sie hier von Hand ein.
--
--   Meisterkoch (Rang 0-5): Kochrezepte stellen mit 10 % Chance je Rang ein zusätzliches Ergebnis her.
--     Gerechnet wird mit dem Durchschnitt: Rang 5 = im Schnitt ein halbes Stück mehr je Herstellung.
--     Annahme (vorsichtige Lesart): ein Stück mehr, auch bei Rezepten, die mehrere Stück herstellen.
--   Ködermeister (Rang 0-2): beim Angeln mit aktivem Köder je Rang 25 % Chance auf einen zusätzlichen Fisch.
--     Das Angel-Modul merkt sich, bei welchen Fängen der Bonus galt (siehe Fish.lua und Calc.Fishing).
--
-- Feilschen (Händler verlangen je Rang 5 % weniger) wird NICHT eingestellt: der Preis, den ein Händler zeigt,
-- enthält den Nachlass schon, und das Addon übernimmt genau diesen Preis (ns.VendorBuy in Items.lua).
-- 0.6.0 und 0.7.0 rechneten gespeicherte Preise mit einem eingestellten Rang um; im Spiel zeigte sich am
-- 22.11.2026, dass das den Nachlass doppelt abziehen kann (Feiner Faden: gespeichert 90 c, angezeigt 81 c).
--
-- Die Ränge gelten für alle Charaktere gemeinsam - im Spiel verteilt jeder Charakter seine Punkte selbst.
-- Gemeint ist der Charakter, der kocht bzw. angelt.
-- Quelle der Zahlen: Warcraft Wiki (Stand November 2026), im Spiel nicht nachgemessen.
local ADDON, ns = ...

local COOKING = 185 -- Berufs-ID der Kochkunst (dieselbe wie bei den Farm-Berufen in Recipes.lua)
local KEYS = { "chef", "lure" }
local MAX = { chef = 5, lure = 2 }
local LABEL = { chef = "Meisterkoch", lure = "Ködermeister" }

local function Settings()
    local db = ns.db
    if not db then return nil end
    if type(db.settings) ~= "table" then db.settings = {} end
    return db.settings
end

-- Der eingestellte Rang ("chef" oder "lure"); 0, solange nichts eingestellt ist
function ns.BonusRank(key)
    local s = Settings()
    local v = s and s[key]
    if type(v) ~= "number" or not MAX[key] then return 0 end
    v = math.floor(v)
    if v < 0 then return 0 end
    if v > MAX[key] then return MAX[key] end
    return v
end

function ns.SetBonusRank(key, rank)
    local s = Settings()
    if not s or not MAX[key] or type(rank) ~= "number" then return false end
    rank = math.floor(rank)
    if rank < 0 then rank = 0 end
    if rank > MAX[key] then rank = MAX[key] end
    if ns.BonusRank(key) == rank then return true end
    s[key] = rank
    ns.Fire("BONUS_UPDATED")
    return true
end

-- Für Calc.lua (ctx.bonus): Chance in Prozent auf ein zusätzliches Stück mit dem eingestellten Rang
function ns.BonusPct(recipe)
    if recipe.profID ~= COOKING then return 0 end
    return ns.BonusRank("chef") * 10
end

-- Für Calc.lua (ctx.bonusPreview): die Chance für die Spalte "mit Meisterkoch" im Farm-Fenster - der
-- eingestellte Rang, ohne Einstellung der höchste (als Vorschau). nil: kein Kochrezept.
function ns.BonusPreviewPct(recipe)
    if recipe.profID ~= COOKING then return nil end
    local rank = ns.BonusRank("chef")
    return (rank > 0 and rank or MAX.chef) * 10
end

-- Kurzer Text für die Statuszeilen, z. B. "Meisterkoch 5, Ködermeister 2"; nil, wenn nichts eingestellt ist
function ns.BonusSummary()
    local parts = {}
    for _, key in ipairs(KEYS) do
        local rank = ns.BonusRank(key)
        if rank > 0 then parts[#parts + 1] = LABEL[key] .. " " .. rank end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, ", ")
end

---------------------------------------------------------------------------
-- Das Fenster "Boni"
---------------------------------------------------------------------------
local W, H = 580, 310
local GREY = "|cff909090"
local frame
local rowsByKey = {}

local EFFECT = {
    chef = function(rank)
        if rank == 0 then return GREY .. "nicht eingerechnet|r" end
        return ("%d %% Chance auf ein zusätzliches Gericht"):format(rank * 10)
    end,
    lure = function(rank)
        if rank == 0 then return GREY .. "nicht eingerechnet|r" end
        return ("mit Köder %d %% Chance auf einen zusätzlichen Fisch"):format(rank * 25)
    end,
}

local function Refresh()
    if not frame or not frame:IsShown() then return end
    for key, row in pairs(rowsByKey) do
        local rank = ns.BonusRank(key)
        row.rank:SetText(rank .. " / " .. MAX[key])
        row.effect:SetText(EFFECT[key](rank))
        row.minus:SetOn(rank > 0)
        row.plus:SetOn(rank < MAX[key])
    end
end

local function Line(parent, font, x, y, width, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    fs:SetWidth(width)
    fs:SetJustifyH("LEFT")
    if text then fs:SetText(text) end
    return fs
end

local function Build()
    local S = ns.Style
    frame = S.Window({ name = "SellerProfitBonusFrame", title = "Seller Profit - Vermächtnis-Boni", w = W, h = H,
        strata = "DIALOG", y = 80 })

    Line(frame, "GameFontHighlight", 12, -40, W - 24,
        "Stelle hier die Ränge ein, die du im Spiel vergeben hast. Das Addon kann sie nicht selbst lesen.")

    local y = -70
    for _, key in ipairs(KEYS) do
        local row = {}
        Line(frame, "GameFontNormal", 12, y - 4, 110, LABEL[key])
        row.minus = S.Button(frame, "-", 26, 22, function() ns.SetBonusRank(key, ns.BonusRank(key) - 1) end)
        row.minus:SetPoint("TOPLEFT", 125, y)
        row.rank = Line(frame, "GameFontHighlight", 156, y - 4, 44)
        row.rank:SetJustifyH("CENTER")
        row.plus = S.Button(frame, "+", 26, 22, function() ns.SetBonusRank(key, ns.BonusRank(key) + 1) end)
        row.plus:SetPoint("TOPLEFT", 205, y)
        row.effect = Line(frame, "GameFontHighlight", 245, y - 4, W - 257)
        rowsByKey[key] = row
        y = y - 30
    end

    local notes = {
        "Meisterkoch: Erlös und Gewinn von Kochrezepten sind dann Durchschnittswerte über viele Herstellungen - "
            .. "eine einzelne Herstellung bringt ein Stück mehr oder keins.",
        "Ködermeister: gilt nur mit aktivem Köder. Das Angel-Fenster rechnet damit, was ein Fang im Schnitt wert ist.",
        "Feilschen muss nicht eingestellt werden: das Addon nimmt den Preis, den dir ein Händler zeigt - der "
            .. "Nachlass steckt darin schon. Besuche die Händler nach dem Skillen einmal neu.",
        "Die Ränge gelten für alle Charaktere gemeinsam: gemeint ist der Charakter, der kocht bzw. angelt.",
    }
    y = y - 8
    for _, text in ipairs(notes) do
        local fs = Line(frame, "GameFontHighlight", 12, y, W - 24, GREY .. text .. "|r")
        if fs.SetWordWrap then fs:SetWordWrap(true) end
        y = y - 40
    end

    frame:SetScript("OnShow", Refresh)
end

function ns.ToggleBonus()
    if not frame then Build() end
    if frame:IsShown() then frame:Hide() else frame:Show() end
end

ns.Listen("BONUS_UPDATED", Refresh)
