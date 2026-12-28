-- Eine nachgebildete Spielwelt für die Tests: gerade so viel von der WoW-API, wie das Addon benutzt.
--   local welt = dofile("tests/spielwelt.lua")      legt die Spielfunktionen als globale Namen an
--   local ns = welt.LadeAddon("addon/SellerProfit/") lädt die Dateien in der Reihenfolge der TOC-Datei
--   welt.Melde("MERCHANT_SHOW")                     löst ein Spiel-Ereignis aus
--   welt.Warte(2)                                   lässt die Uhr laufen (Timer laufen nur hier ab)
-- Der Inhalt (Gegenstände, Berufe, Auktionshaus, Taschen ...) steht in den Tabellen von `welt` und darf vom
-- Test geändert werden. Das alles prüft unseren Code gegen UNSERE Annahmen über die API - es ersetzt keinen
-- Test im Spiel.
local welt = {
    ausgabe = {},          -- was das Addon in den Chat schreibt
    fenster = {},          -- jedes erzeugte Fenster-Element
    fehler = {},           -- Fehler, die ein Empfänger gemeldet hat
    gegenstaende = {},     -- [itemID] = { Name, Händler-Verkaufspreis }
    geladen = {},          -- [itemID] = false: der Client hat die Daten noch nicht
    angefordert = {},      -- [itemID] = wie oft das Addon die Daten angefordert hat
    beruf = nil,           -- der im Berufsfenster angezeigte Beruf { id, name, rezepte = { ... } }
    berufFremd = false, berufBereit = true,
    ahBereit = true, ahVoll = true, ahSeite = {}, ahAnfragen = {}, ahWeitere = 0,
    ahSuchen = {}, ahAngebote = {},  -- Einzelsuchen; [itemID] = { { Stückpreis, Menge }, ... }
    haendler = {}, taschen = {}, bank = {}, geld = 0, post = {},
    beute = {}, angelbeute = true, koeder = false, gebiet = "Testgebiet", untergebiet = "",
}

---------------------------------------------------------------------------
-- Zeit
---------------------------------------------------------------------------
local jetzt, timer, nummer = 0, {}, 0
function GetTime() return jetzt end
C_Timer = {
    After = function(dauer, fn)
        nummer = nummer + 1
        timer[#timer + 1] = { um = jetzt + dauer, fn = fn, nr = nummer }
    end,
}
function welt.Warte(sekunden)
    local ziel = jetzt + sekunden
    while true do
        local dran
        for i, t in ipairs(timer) do
            local b = dran and timer[dran]
            if t.um <= ziel and (not b or t.um < b.um or (t.um == b.um and t.nr < b.nr)) then dran = i end
        end
        if not dran then break end
        local t = table.remove(timer, dran)
        jetzt = math.max(jetzt, t.um)
        t.fn()
    end
    jetzt = ziel
end
welt.uhr = 1767600000 -- feste Uhrzeit (05.01.2026), damit jeder Lauf dasselbe ergibt
function time(t) return t and os.time(t) or welt.uhr + math.floor(jetzt) end
date = function(format, t) return os.date(format, t or time()) end

---------------------------------------------------------------------------
-- Fenster-Elemente. Lage, Farbe und Text werden gemerkt, damit tests/beispiel.lua sie zeichnen kann.
---------------------------------------------------------------------------
local Element = {}
local Meta = {
    __index = function(_, name)
        if Element[name] then return Element[name] end
        if type(name) == "string" and name:match("^%u") then return function() end end -- alles andere: tut nichts
    end,
}
local function Neu(art, eltern, ebene)
    return setmetatable({ art = art, eltern = eltern, ebene = ebene, skripte = {}, ereignisse = {}, punkte = {},
        kinder = {}, sichtbar = true, an = true }, Meta)
end
local function Kind(eltern, element)
    if eltern then eltern.kinder[#eltern.kinder + 1] = element end
    return element
end

function Element:SetScript(name, fn) self.skripte[name] = fn end
function Element:GetScript(name) return self.skripte[name] end
function Element:RegisterEvent(ereignis)
    if ereignis:find("GIBT_ES_NICHT") then error("unbekanntes Ereignis") end
    self.ereignisse[ereignis] = true
end
function Element:Show()
    if self.sichtbar then return end
    self.sichtbar = true
    if self.skripte.OnShow then self.skripte.OnShow(self) end
end
function Element:Hide() self.sichtbar = false end
function Element:IsShown() return self.sichtbar end
function Element:Enable() self.an = true end
function Element:Disable() self.an = false end
function Element:IsEnabled() return self.an end
function Element:SetText(text) self.text = text end
function Element:GetText() return self.text end
function Element:SetSize(b, h) self.breite, self.hoehe = b, h end
function Element:SetWidth(b) self.breite = b end
function Element:SetHeight(h) self.hoehe = h end
function Element:GetWidth() return self.breite or 0 end
function Element:GetHeight() return self.hoehe or 0 end
function Element:GetCenter() return 0, 0 end
function Element:GetEffectiveScale() return 1 end
function Element:SetJustifyH(seite) self.buendig = seite end
function Element:SetWordWrap(an) self.umbruch = an end
function Element:SetTextColor(r, g, b) self.farbe = { r, g, b } end
function Element:SetColorTexture(r, g, b, a) self.flaeche = { r, g, b, a or 1 } end
function Element:SetTexture(datei) self.datei = datei end
function Element:SetAllPoints() self.deckend = true end
function Element:ClearAllPoints() self.punkte = {} end
function Element:SetPoint(punkt, a, b, c, d)
    local zu, zuPunkt, x, y = self.eltern, punkt, 0, 0
    if type(a) == "table" then
        zu = a
        if type(b) == "string" then zuPunkt, x, y = b, c or 0, d or 0 else x, y = b or 0, c or 0 end
    elseif type(a) == "number" then
        x, y = a, b or 0
    end
    self.punkte[#self.punkte + 1] = { punkt, zu, zuPunkt, x, y }
end
function Element:GetPoint(i)
    local p = self.punkte[i or 1]
    if p then return p[1], p[2], p[3], p[4], p[5] end
end
function Element:CreateFontString(_, ebene, schrift)
    local e = Kind(self, Neu("FontString", self, ebene))
    e.schrift = schrift
    return e
end
function Element:CreateTexture(_, ebene) return Kind(self, Neu("Texture", self, ebene)) end

function CreateFrame(art, name, eltern, vorlage)
    local e = Kind(eltern, Neu(art, eltern))
    e.name, e.vorlage = name, vorlage
    welt.fenster[#welt.fenster + 1] = e
    if name then _G[name] = e end
    return e
end
function welt.Melde(ereignis, ...)
    for _, e in ipairs(welt.fenster) do
        if e.ereignisse[ereignis] and e.skripte.OnEvent then e.skripte.OnEvent(e, ereignis, ...) end
    end
end
function welt.Klick(element, taste)
    assert(element.an, "der Knopf ist ausgegraut")
    element.skripte.OnClick(element, taste or "LeftButton")
end

UIParent = Neu("Frame")
AuctionHouseFrame = Neu("Frame")
Minimap = Neu("Frame")
Minimap.breite = 140
MailFrame = Neu("Frame")
MailFrame.sichtbar = false
UISpecialFrames = {}
tinsert = table.insert
SlashCmdList = {}
function GetCursorPosition() return 100, 0 end

GameTooltip = Neu("GameTooltip")
GameTooltip.zeilen = {}
function GameTooltip:SetOwner() self.zeilen = {} end
function GameTooltip:AddLine(text) self.zeilen[#self.zeilen + 1] = tostring(text) end
function GameTooltip:AddDoubleLine(links, rechts)
    self.zeilen[#self.zeilen + 1] = tostring(links) .. " >> " .. tostring(rechts)
end
function welt.Tooltip() return table.concat(GameTooltip.zeilen, "\n") end

---------------------------------------------------------------------------
-- Allgemeines
---------------------------------------------------------------------------
welt.zeige = print
function print(...)
    local t = {}
    for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end
    welt.ausgabe[#welt.ausgabe + 1] = table.concat(t, " ")
end
function welt.LetzteZeile() return welt.ausgabe[#welt.ausgabe] or "" end
function geterrorhandler() return function(f) welt.fehler[#welt.fehler + 1] = tostring(f) end end

welt.guid, welt.name, welt.realm, welt.fraktion = "Player-1-00000001", "Tester", "Testrealm", "Horde"
function GetBuildInfo() return "1.60.1", "70938", "Nov 13 2026", 16001 end
function GetLocale() return "deDE" end
function UnitGUID() return welt.guid end
function UnitName() return welt.name end
function GetRealmName() return welt.realm end
function UnitFactionGroup() return welt.fraktion end
function GetMoney() return welt.geld end
Enum = {
    CraftingReagentType = { Modifying = 0, Basic = 1, Finishing = 2 },
    AuctionHouseSortOrder = { Price = 0 }, BankType = { Character = 0 }, LootSlotType = { Item = 1 },
}
function hooksecurefunc(tabelle, name, danach)
    local vorher = tabelle[name]
    tabelle[name] = function(...)
        local a, b, c = vorher(...)
        danach(...)
        return a, b, c
    end
end

---------------------------------------------------------------------------
-- Gegenstände, Taschen, Bank, Händler, Post
---------------------------------------------------------------------------
C_Item = {
    GetItemInfo = function(id)
        local g = welt.geladen[id] ~= false and welt.gegenstaende[id]
        if not g then return nil end
        return g[1], "|Hitem:" .. id .. "|h[" .. g[1] .. "]|h", 1, 1, 1, "Typ", "Untertyp", 20, "", 134400, g[2]
    end,
    RequestLoadItemDataByID = function(id) welt.angefordert[id] = (welt.angefordert[id] or 0) + 1 end,
    GetItemIconByID = function(id) return welt.gegenstaende[id] and "gegenstand:" .. id or nil end,
}

local BANKFACH = 13
NUM_TOTAL_EQUIPPED_BAG_SLOTS = 5
local function Behaelter(id)
    if id == 0 then return welt.taschen elseif id == BANKFACH then return welt.bank end
    return {}
end
C_Container = {
    GetContainerNumSlots = function(id) return #Behaelter(id) end,
    GetContainerItemInfo = function(id, platz)
        local s = Behaelter(id)[platz]
        return s and { itemID = s[1], stackCount = s[2] } or nil
    end,
}
C_Bank = { FetchPurchasedBankTabIDs = function() return { BANKFACH } end }

function GetMerchantNumItems() return #welt.haendler end
function GetMerchantItemID(i) return welt.haendler[i].id end
C_MerchantFrame = { GetItemInfo = function(i) return welt.haendler[i].info end }

-- post = { { art, name, betrag, gebuehr, menge, tage }, ... }
function GetInboxNumItems() return #welt.post end
function GetInboxHeaderInfo(i) return nil, nil, "Auktionshaus", "Auktion erfolgreich", 0, 0, welt.post[i].tage end
function GetInboxInvoiceInfo(i)
    local p = welt.post[i]
    return p.art, p.name, "Käufer", p.betrag, p.betrag, 0, p.gebuehr, 0, 0, 0, p.menge
end

---------------------------------------------------------------------------
-- Berufe: beruf = { id, name, rezepte = { { id, name, gelernt, out, min, max, zutaten = { ... } }, ... } }
---------------------------------------------------------------------------
local function Rezept(id)
    for _, r in ipairs(welt.beruf and welt.beruf.rezepte or {}) do
        if r.id == id then return r end
    end
end
C_TradeSkillUI = {
    IsTradeSkillLinked = function() return welt.berufFremd end,
    IsTradeSkillGuild = function() return false end,
    IsNPCCrafting = function() return false end,
    IsTradeSkillReady = function() return welt.berufBereit end,
    IsDataSourceChanging = function() return false end,
    GetBaseProfessionInfo = function()
        local b = welt.beruf
        return { professionID = b and b.id or 0, professionName = b and b.name or "" }
    end,
    GetAllRecipeIDs = function()
        local ids = {}
        for i, r in ipairs(welt.beruf and welt.beruf.rezepte or {}) do ids[i] = r.id end
        return ids
    end,
    GetRecipeInfo = function(id)
        local r = Rezept(id)
        return r and { name = r.name, learned = r.gelernt ~= false }
    end,
    GetRecipeSchematic = function(id)
        local r = Rezept(id)
        if not r then return nil end
        local plaetze = {}
        for i, z in ipairs(r.zutaten or {}) do
            local stoffe = {}
            for _, item in ipairs(type(z[1]) == "table" and z[1] or { z[1] }) do stoffe[#stoffe + 1] = { itemID = item } end
            plaetze[i] = { reagentType = z.art or 1, required = z.pflicht, quantityRequired = z[2], reagents = stoffe }
        end
        return { outputItemID = r.out, quantityMin = r.min or 1, quantityMax = r.max or r.min or 1, reagentSlotSchematics = plaetze }
    end,
    GetRecipeSourceText = function(id)
        local r = Rezept(id)
        return r and r.quelle
    end,
    GetProfessionInfoByRecipeID = function(id)
        return Rezept(id) and { professionID = welt.beruf.id + 1000, parentProfessionID = welt.beruf.id } or nil
    end,
    GetProfessionInfoBySkillLineID = function() return { skillLevel = 120, maxSkillLevel = 300, skillModifier = 5 } end,
}

---------------------------------------------------------------------------
-- Auktionshaus
---------------------------------------------------------------------------
local function Angebote(id) return welt.ahAngebote[id] or {} end
C_AuctionHouse = {
    IsThrottledMessageSystemReady = function() return welt.ahBereit end,
    SendBrowseQuery = function(anfrage) welt.ahAnfragen[#welt.ahAnfragen + 1] = anfrage end,
    RequestMoreBrowseResults = function() welt.ahWeitere = welt.ahWeitere + 1 end,
    HasFullBrowseResults = function() return welt.ahVoll end,
    GetBrowseResults = function() return welt.ahSeite end,
    MakeItemKey = function(id) return { itemID = id } end,
    GetItemKeyInfo = function(schluessel) return { itemID = schluessel.itemID } end,
    SendSearchQuery = function(schluessel) welt.ahSuchen[#welt.ahSuchen + 1] = schluessel.itemID end,
    GetNumCommoditySearchResults = function(id) return #Angebote(id) end,
    GetCommoditySearchResultInfo = function(id, i)
        local a = Angebote(id)[i]
        return a and { unitPrice = a[1], quantity = a[2] }
    end,
    HasFullCommoditySearchResults = function() return true end,
    GetNumItemSearchResults = function() return 0 end,
    GetItemSearchResultInfo = function() return nil end,
    StartCommoditiesPurchase = function() end,
    ConfirmCommoditiesPurchase = function() end,
    PlaceBid = function() end,
    GetAuctionInfoByID = function(nr) return welt.auktionen and welt.auktionen[nr] end,
}
function welt.Eintrag(id, preis, menge, stufe)
    return { itemKey = { itemID = id, itemLevel = stufe or 0, itemSuffix = 0, battlePetSpeciesID = 0 },
        minPrice = preis, totalQuantity = menge }
end
-- Beantwortet alle Einzelsuchen, bis das Addon keine mehr stellt. angebote: siehe welt.ahAngebote
function welt.BeantworteEinzelsuchen()
    local beantwortet = 0
    while #welt.ahSuchen > beantwortet do
        beantwortet = beantwortet + 1
        welt.Melde("COMMODITY_SEARCH_RESULTS_UPDATED", welt.ahSuchen[beantwortet])
        welt.Warte(1)
    end
    welt.ahSuchen = {}
end

---------------------------------------------------------------------------
-- Angeln
---------------------------------------------------------------------------
function GetRealZoneText() return welt.gebiet end
function GetZoneText() return welt.gebiet end
function GetSubZoneText() return welt.untergebiet end
C_Map = { GetBestMapForUnit = function() return 1 end }
function GetWeaponEnchantInfo() return welt.koeder end
function GetProfessions() return 1, 2, nil, 4 end
function GetProfessionInfo() return "Angeln" end
C_Spell = { GetSpellName = function(id) return id == 131474 and "Angeln" or "Anderes" end }
function IsFishingLoot() return welt.angelbeute end
function GetNumLootItems() return #welt.beute end
function GetLootSlotLink(i) return "|Hitem:" .. welt.beute[i][1] .. "|h" end
function GetLootSlotInfo(i) return nil, nil, welt.beute[i][2] end
function GetLootSlotType() return 1 end
-- Ein Angelwurf mit einem Fang: beute = { { itemID, Stück }, ... }
function welt.Fange(beute, dauer)
    welt.Melde("UNIT_SPELLCAST_CHANNEL_START", "player", nil, 131474)
    welt.Warte(dauer or 15)
    welt.beute = beute
    welt.Melde("UNIT_SPELLCAST_CHANNEL_STOP", "player")
    welt.Melde("LOOT_READY")
    welt.Melde("LOOT_OPENED")
    welt.Melde("LOOT_CLOSED")
end

---------------------------------------------------------------------------
-- Das Addon laden
---------------------------------------------------------------------------
function welt.LadeAddon(ordner)
    local ns, dateien = {}, {}
    for zeile in io.lines(ordner .. "SellerProfit.toc") do
        zeile = zeile:gsub("\r", "")
        if zeile ~= "" and not zeile:match("^#") then dateien[#dateien + 1] = zeile end
    end
    for _, datei in ipairs(dateien) do
        assert(loadfile(ordner .. datei))("SellerProfit", ns)
    end
    return ns, dateien
end

return welt
