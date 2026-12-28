-- SellerProfit - Minimap.lua
-- Ein Knopf an der Minikarte: Linksklick öffnet oder schließt Seller Profit, Rechtsklick das Angel-Fenster.
-- Mit gedrückter linker Maustaste lässt er sich um die Minikarte ziehen. Ausblenden: /sprofit minimap.
-- Der Knopf ist selbst gebaut (keine fremde Bibliothek). Das Bild ist die Goldmünze des Spiels.
local ADDON, ns = ...
local S = ns.Style

local button

local function Settings()
    local db = ns.db
    if not db then return nil end
    db.ui = db.ui or {}
    if type(db.ui.minimap) ~= "table" then db.ui.minimap = { angle = 205 } end
    if type(db.ui.minimap.angle) ~= "number" then db.ui.minimap.angle = 205 end
    return db.ui.minimap
end

-- Den Knopf auf dem Rand der Minikarte beim eingestellten Winkel platzieren
local function Place()
    local s = Settings()
    if not (button and s) then return end
    local angle = math.rad(s.angle)
    local radius = (Minimap:GetWidth() or 140) / 2 + 10
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function Dragging()
    local s = Settings()
    if not s then return end
    local mx, my = Minimap:GetCenter()
    local px, py = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    if not (mx and my and px and py and scale and scale > 0) then return end
    s.angle = math.deg(math.atan2(py / scale - my, px / scale - mx)) % 360
    Place()
end

local function ShowTip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Seller Profit", 1, 0.82, 0)
    GameTooltip:AddLine("Linksklick: Fenster öffnen oder schließen", 0.85, 0.85, 0.85)
    GameTooltip:AddLine("Rechtsklick: Angeln", 0.85, 0.85, 0.85)
    GameTooltip:AddLine("Ziehen: Knopf verschieben", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function Build()
    if button or not Minimap then return end
    button = CreateFrame("Button", "SellerProfitMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local back = button:CreateTexture(nil, "BACKGROUND")
    back:SetSize(24, 24)
    back:SetPoint("CENTER", 0, 0)
    back:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(16, 16)
    icon:SetPoint("CENTER", 0, 0)
    icon:SetTexture(S.GOLD_ICON)
    local ring = button:CreateTexture(nil, "OVERLAY")
    ring:SetSize(50, 50)
    ring:SetPoint("TOPLEFT", 0, 0)
    ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    button:SetScript("OnClick", function(_, mouse)
        if mouse == "RightButton" then
            ns.TogglePanel("fish")
        elseif ns.OpenPanelKey() then
            ns.TogglePanel(ns.OpenPanelKey())
        else
            ns.OpenPanel("recipes")
        end
    end)
    button:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", Dragging) end)
    button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    button:SetScript("OnEnter", ShowTip)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    Place()
end

local function Sync()
    local s = Settings()
    if not s then return end
    if s.hide then
        if button then button:Hide() end
    else
        Build()
        if button then button:Show() end
    end
end

-- /sprofit minimap: den Knopf aus- oder wieder einblenden
function ns.ToggleMinimapButton()
    local s = Settings()
    if not s then return end
    s.hide = not s.hide
    Sync()
    ns.Print(s.hide and "Der Knopf an der Minikarte ist ausgeblendet (/sprofit minimap blendet ihn wieder ein)."
        or "Der Knopf an der Minikarte ist eingeblendet.")
end

ns.Listen("CHAR_READY", function()
    local ok, err = pcall(Sync)
    if not ok then ns.Print("Der Knopf an der Minikarte ließ sich nicht anlegen: " .. tostring(err)) end
end)
