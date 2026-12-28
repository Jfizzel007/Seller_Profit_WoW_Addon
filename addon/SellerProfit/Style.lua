-- SellerProfit - Style.lua
-- Das gemeinsame Aussehen aller Fenster: dunkle Fläche, feiner Rahmen, Kopfzeile mit Titel, flache Knöpfe,
-- eine Reiterleiste (Rezepte / Farm / Angeln / Bilanz) und Gegenstandssymbole in den Listen.
-- Alles ist aus einfachen Flächen gebaut (CreateTexture, SetColorTexture) - ohne Vorlagen des Spiels und ohne
-- eigene Bilddateien. Die vier Hauptfenster sind gleich groß und teilen sich eine Position: der Wechsel über
-- die Reiter wirkt deshalb wie ein Fenster mit vier Seiten.
local ADDON, ns = ...

local S = {}
ns.Style = S

S.W, S.H = 1120, 560          -- Größe der vier Hauptfenster
S.HEAD = 30                   -- Höhe der Kopfzeile
S.NAV = 26                    -- Höhe der Reiterleiste
S.TOP = S.HEAD + S.NAV        -- ab hier beginnt der Inhalt eines Hauptfensters (nach unten gemessen)

-- Farben (rot, grün, blau, Deckkraft)
S.COLOR = {
    bg      = { 0.045, 0.050, 0.065, 1 },    -- ganz deckend: bei 0.97 schien die Spielwelt lesbar durch
    head    = { 0.085, 0.095, 0.125, 1 },
    nav     = { 0.065, 0.072, 0.095, 1 },
    border  = { 0.33, 0.29, 0.18, 1 },
    accent  = { 1.00, 0.80, 0.25, 1 },
    line    = { 0.33, 0.29, 0.18, 0.9 },
    button  = { 0.16, 0.17, 0.22, 1 },
    hover   = { 1, 1, 1, 0.10 },
    stripe  = { 1, 1, 1, 0.03 },
    tabOn   = { 0.14, 0.15, 0.20, 1 },
}
S.GOLD_ICON = "Interface\\MoneyFrame\\UI-GoldIcon"
S.UNKNOWN_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local function Fill(tex, color)
    tex:SetColorTexture(color[1], color[2], color[3], color[4])
end
S.Fill = Fill

---------------------------------------------------------------------------
-- Flacher Knopf. Bekommt SetText(text), SetOn(true/false) (benutzbar oder ausgegraut) und
-- SetSelected(true/false) (als gewählter Reiter gezeichnet).
---------------------------------------------------------------------------
function S.Button(parent, text, w, h, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w, h)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    Fill(b.bg, S.COLOR.button)
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    Fill(hl, S.COLOR.hover)
    b.mark = b:CreateTexture(nil, "ARTWORK")
    b.mark:SetPoint("BOTTOMLEFT")
    b.mark:SetPoint("BOTTOMRIGHT")
    b.mark:SetHeight(2)
    Fill(b.mark, S.COLOR.accent)
    b.mark:Hide()
    b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.label:SetPoint("CENTER", 0, 0)
    b.label:SetText(text or "")
    b.on, b.selected = true, false
    local function Paint()
        if not b.on then
            b.label:SetTextColor(0.45, 0.45, 0.45)
        elseif b.selected then
            b.label:SetTextColor(S.COLOR.accent[1], S.COLOR.accent[2], S.COLOR.accent[3])
        else
            b.label:SetTextColor(0.92, 0.90, 0.84)
        end
        Fill(b.bg, b.selected and S.COLOR.tabOn or S.COLOR.button)
        if b.selected then b.mark:Show() else b.mark:Hide() end
    end
    function b:SetText(value) self.label:SetText(value or "") end
    function b:SetOn(on)
        self.on = on and true or false
        if self.on then self:Enable() else self:Disable() end
        Paint()
    end
    function b:SetSelected(selected)
        self.selected = selected and true or false
        Paint()
    end
    Paint()
    if onClick then b:SetScript("OnClick", onClick) end
    return b
end

---------------------------------------------------------------------------
-- Die Hauptfenster: Reihenfolge und Beschriftung der Reiter. Jedes Fenster meldet sich mit
-- S.Register(key, build) an; build() baut es beim ersten Öffnen und gibt es zurück.
---------------------------------------------------------------------------
S.ORDER = { "recipes", "farm", "fish", "cook", "ledger" }
S.LABEL = { recipes = "Rezepte", farm = "Farm", fish = "Angeln", cook = "Kochen", ledger = "Bilanz" }
local panels = {} -- [key] = { build = function, frame = Fenster oder nil }

function S.Register(key, build)
    panels[key] = { build = build }
end

-- Die gemeinsame Position der Hauptfenster merken bzw. anwenden
local function SavePos(f)
    if not ns.db then return end
    local point, _, relPoint, x, y = f:GetPoint(1)
    if type(point) == "string" and type(x) == "number" and type(y) == "number" then
        ns.db.ui = ns.db.ui or {}
        ns.db.ui.pos = { point, relPoint or point, x, y }
    end
end

local function ApplyPos(f)
    local p = ns.db and ns.db.ui and ns.db.ui.pos
    if type(p) == "table" and type(p[1]) == "string" and type(p[3]) == "number" and type(p[4]) == "number" then
        f:ClearAllPoints()
        f:SetPoint(p[1], UIParent, type(p[2]) == "string" and p[2] or p[1], p[3], p[4])
    end
end

local function PanelFrame(key)
    local p = panels[key]
    if not p then return nil end
    if not p.frame then p.frame = p.build() end
    return p.frame
end

-- Ein Hauptfenster öffnen; die anderen schließen (es ist immer höchstens eines offen)
function ns.OpenPanel(key)
    local target = PanelFrame(key)
    if not target then return end
    for other, p in pairs(panels) do
        if other ~= key and p.frame and p.frame:IsShown() then p.frame:Hide() end
    end
    ApplyPos(target)
    target:Show()
end

function ns.TogglePanel(key)
    local p = panels[key]
    if p and p.frame and p.frame:IsShown() then
        p.frame:Hide()
    else
        ns.OpenPanel(key)
    end
end

-- Ist gerade eines der Hauptfenster offen? Rückgabe: sein Schlüssel oder nil
function ns.OpenPanelKey()
    for key, p in pairs(panels) do
        if p.frame and p.frame:IsShown() then return key end
    end
    return nil
end

---------------------------------------------------------------------------
-- Fenster. opts = { name, title, w, h, nav (Schlüssel eines Hauptfensters oder nil), strata, y }
-- Das Fenster bekommt: title (Text), close (Knopf), und bei Hauptfenstern die Reiterleiste.
---------------------------------------------------------------------------
function S.Window(opts)
    local f = CreateFrame("Frame", opts.name, UIParent)
    f:SetSize(opts.w, opts.h)
    f:SetPoint("CENTER", 0, opts.y or 0)
    f:SetFrameStrata(opts.strata or "HIGH")
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if opts.nav then SavePos(self) end
    end)
    f:Hide()
    tinsert(UISpecialFrames, opts.name) -- Esc schließt das Fenster

    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    Fill(bg, S.COLOR.bg)
    local head = f:CreateTexture(nil, "BORDER")
    head:SetPoint("TOPLEFT")
    head:SetPoint("TOPRIGHT")
    head:SetHeight(S.HEAD)
    Fill(head, S.COLOR.head)
    local accent = f:CreateTexture(nil, "ARTWORK")
    accent:SetPoint("TOPLEFT", 0, -S.HEAD)
    accent:SetPoint("TOPRIGHT", 0, -S.HEAD)
    accent:SetHeight(1)
    Fill(accent, S.COLOR.accent)

    -- feiner Rahmen aus vier Linien
    local edges = {
        { "TOPLEFT", "TOPRIGHT", nil, 1 }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 1 },
        { "TOPLEFT", "BOTTOMLEFT", 1, nil }, { "TOPRIGHT", "BOTTOMRIGHT", 1, nil },
    }
    for _, e in ipairs(edges) do
        local line = f:CreateTexture(nil, "OVERLAY")
        line:SetPoint(e[1])
        line:SetPoint(e[2])
        if e[3] then line:SetWidth(e[3]) end
        if e[4] then line:SetHeight(e[4]) end
        Fill(line, S.COLOR.border)
    end

    local coin = f:CreateTexture(nil, "ARTWORK")
    coin:SetSize(16, 16)
    coin:SetPoint("TOPLEFT", 10, -7)
    coin:SetTexture(S.GOLD_ICON)
    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    f.title:SetPoint("TOPLEFT", 32, -7)
    f.title:SetText(opts.title or "")

    f.close = S.Button(f, "X", 24, 20, function() f:Hide() end)
    f.close:SetPoint("TOPRIGHT", -6, -5)

    if opts.nav then
        local strip = f:CreateTexture(nil, "BORDER")
        strip:SetPoint("TOPLEFT", 0, -S.HEAD - 1)
        strip:SetPoint("TOPRIGHT", 0, -S.HEAD - 1)
        strip:SetHeight(S.NAV)
        Fill(strip, S.COLOR.nav)
        local rule = f:CreateTexture(nil, "ARTWORK")
        rule:SetPoint("TOPLEFT", 0, -S.TOP - 1)
        rule:SetPoint("TOPRIGHT", 0, -S.TOP - 1)
        rule:SetHeight(1)
        Fill(rule, S.COLOR.line)
        local x = 8
        for _, key in ipairs(S.ORDER) do
            local tab = S.Button(f, S.LABEL[key], 96, S.NAV - 4, function() ns.OpenPanel(key) end)
            tab:SetPoint("TOPLEFT", x, -S.HEAD - 3)
            tab:SetSelected(key == opts.nav)
            x = x + 100
        end
        local bonus = S.Button(f, "Boni", 70, S.NAV - 4, function() ns.ToggleBonus() end)
        bonus:SetPoint("TOPRIGHT", -8, -S.HEAD - 3)
        f.bonusButton = bonus
    end
    return f
end

---------------------------------------------------------------------------
-- Listenzeilen
---------------------------------------------------------------------------
-- Eine Zeile mit Zebrastreifen und Hervorhebung unter der Maus. index: 1, 2, 3 ... (jede zweite ist getönt)
function S.Row(parent, index, w, h)
    local row = CreateFrame("Button", nil, parent)
    row:SetSize(w, h)
    if index % 2 == 0 then
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetAllPoints()
        Fill(stripe, S.COLOR.stripe)
    end
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    Fill(hl, S.COLOR.hover)
    return row
end

-- Ein kleines Gegenstandssymbol am Anfang einer Zeile; die Namensspalte rückt dafür nach rechts.
-- nameCell: der Text der Namensspalte; x: ihr bisheriger Abstand vom linken Zeilenrand; w: ihre Breite
function S.RowIcon(row, nameCell, x, w)
    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(16, 16)
    icon:SetPoint("LEFT", row, "LEFT", x, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    nameCell:ClearAllPoints()
    nameCell:SetPoint("TOPLEFT", row, "TOPLEFT", x + 20, -4)
    nameCell:SetWidth(w - 20)
    row.icon = icon
    return icon
end

local GetIcon = (C_Item and C_Item.GetItemIconByID) or GetItemIcon

-- Das Symbol eines Gegenstands zeigen (Fragezeichen, solange das Spiel es nicht kennt)
function S.SetItemIcon(icon, itemID)
    if not icon then return end
    local file = itemID and GetIcon and GetIcon(itemID) or nil
    icon:SetTexture(file or S.UNKNOWN_ICON)
end

-- Waagerechte Trennlinie über die Fensterbreite, y von oben gemessen (negativ)
function S.Rule(f, y)
    local line = f:CreateTexture(nil, "ARTWORK")
    line:SetPoint("TOPLEFT", 8, y)
    line:SetPoint("TOPRIGHT", -8, y)
    line:SetHeight(1)
    Fill(line, S.COLOR.line)
    return line
end

-- Eine Textzeile über die Fensterbreite (ohne Umbruch)
function S.TextLine(f, y, font)
    local fs = f:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    fs:SetPoint("TOPLEFT", 12, y)
    fs:SetWidth(f:GetWidth() - 24)
    fs:SetJustifyH("LEFT")
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    return fs
end
