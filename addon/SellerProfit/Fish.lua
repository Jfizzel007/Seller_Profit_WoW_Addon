-- SellerProfit - Fish.lua
-- Angeln: zählt mit, was du in welchem Gebiet fängst, und zeigt im Fenster "Angeln", was ein Fang dort im
-- Schnitt wert ist - roh im Auktionshaus, roh beim Händler, gekocht (mit dem passenden Rezept) im
-- Auktionshaus und beim Händler, auf Wunsch mit den Vermächtnis-Boni Meisterkoch und Ködermeister.
--
-- Das Modul schaut nur zu: es wirft keine Angel aus, hebt nichts auf und ändert keine Einstellung.
-- Gelesen wird, sobald das Spiel die Beute eines Angelwurfs zeigt (LOOT_READY / LOOT_OPENED).
--
-- Welche Fische es in einem Gebiet gibt und wie häufig, weiß das Addon nur aus deinen eigenen Fängen.
-- Es bringt keine Fischtabelle mit (fremde Tabellen dürfen nicht übernommen werden).
--
-- Gespeichert: SellerProfitDB.fishing.zones["Gebiet|Untergebiet"] = {
--   zone, sub, map (Karten-ID oder nil), n (Fänge), lure (Fänge mit aktivem Köder),
--   q (Summe der eingestellten Ködermeister-Ränge über die Fänge mit Köder), secs / nt (gemessene Angelzeit
--   und Fänge darin), first / last (Zeitpunkte), items = { [itemID] = Stück } }
local ADDON, ns = ...
local Calc = ns.Calc
local S = ns.Style

local FISHING_SPELLS = { [131474] = true, [131476] = true, [7620] = true } -- Angeln (Kanalzauber) auf Forever
local FISHING_SKILL_LINE = 356
local LOOT_GRACE = 2     -- Sekunden nach dem Ende eines Angelwurfs, in denen Beute noch als Fang gilt
local CAST_MAX = 35      -- länger dauert ein Angelwurf nicht
local GAP_MAX = 60       -- längere Pausen zwischen zwei Fängen zählen nicht als Angelzeit
local FEW = 30           -- unter so vielen Fängen sind die Anteile noch ungenau
local ITEM_SLOT = (Enum and Enum.LootSlotType and Enum.LootSlotType.Item) or 1 -- Art "Gegenstand" eines Beuteplatzes

local GREY, ORANGE, GREEN = "|cff909090", "|cffffa040", "|cff73e68c"

local cast       -- der laufende oder zuletzt begonnene Angelwurf: { key, zone, sub, lure, t }
local stopAt     -- wann er endete (GetTime)
local counted    -- die gerade gezeigte Beute ist schon gezählt
local lastCatch  -- { key, t } des vorigen Fangs (für die Angelzeit)
local announced  -- der Hinweis "Fänge werden mitgezählt" kam in dieser Sitzung schon

---------------------------------------------------------------------------
-- Mitzählen
---------------------------------------------------------------------------
local function Text(value)
    if ns.IsSecret(value) or type(value) ~= "string" then return "" end
    return value
end

-- Wo der Charakter gerade steht: Schlüssel, Gebiet, Untergebiet
local function Place()
    local zone = Text(GetRealZoneText and GetRealZoneText())
    if zone == "" then zone = Text(GetZoneText and GetZoneText()) end
    local sub = Text(GetSubZoneText and GetSubZoneText())
    if sub == zone then sub = "" end
    if zone == "" then zone = "Unbekanntes Gebiet" end
    return zone .. "|" .. sub, zone, sub
end

-- Ist ein Köder an der Angel? true / false; nil, wenn es sich nicht lesen lässt
local function LureActive()
    if not GetWeaponEnchantInfo then return nil end
    local ok, has = pcall(GetWeaponEnchantInfo)
    if not ok or ns.IsSecret(has) then return nil end
    return has and true or false
end

local fishingName
local function FishingName()
    if fishingName or not (GetProfessions and GetProfessionInfo) then return fishingName end
    local ok, _, _, _, index = pcall(GetProfessions)
    if ok and type(index) == "number" and not ns.IsSecret(index) then
        local ok2, name = pcall(GetProfessionInfo, index)
        if ok2 and Text(name) ~= "" then fishingName = name end
    end
    return fishingName
end

local function IsFishingSpell(spellID)
    if ns.IsSecret(spellID) or type(spellID) ~= "number" then return false end
    if FISHING_SPELLS[spellID] then return true end
    local name = FishingName()
    if name and C_Spell and C_Spell.GetSpellName then
        local ok, spell = pcall(C_Spell.GetSpellName, spellID)
        if ok and Text(spell) == name then return true end
    end
    return false
end

ns.On("UNIT_SPELLCAST_CHANNEL_START", function(unit, _, spellID)
    if ns.IsSecret(unit) or unit ~= "player" or not IsFishingSpell(spellID) then return end
    local key, zone, sub = Place()
    cast = { key = key, zone = zone, sub = sub, lure = LureActive(), t = GetTime() }
    stopAt, counted = nil, false
end)

ns.On("UNIT_SPELLCAST_CHANNEL_STOP", function(unit)
    if ns.IsSecret(unit) or unit ~= "player" then return end
    if cast and not stopAt then stopAt = GetTime() end
end)

-- Ist die gezeigte Beute Angelbeute? true / false; nil, wenn das Spiel es nicht verrät
local function IsFishing()
    if not IsFishingLoot then return nil end
    local ok, value = pcall(IsFishingLoot)
    if not ok or ns.IsSecret(value) or value == nil then return nil end
    return value and true or false
end

-- Die gezeigte Beute: { [itemID] = Stück }; nil, wenn (noch) nicht alles lesbar ist oder nichts dabei ist
local function ReadLoot()
    if not (GetNumLootItems and GetLootSlotLink and GetLootSlotInfo) then return nil end
    local n = GetNumLootItems()
    if ns.IsSecret(n) or type(n) ~= "number" or n <= 0 then return nil end
    local items, any = {}, false
    for slot = 1, n do
        local link = GetLootSlotLink(slot)
        if link ~= nil then
            if ns.IsSecret(link) or type(link) ~= "string" then return nil end
            local id = tonumber(link:match("item:(%d+)"))
            -- (ein Link ohne Gegenstand, etwa eine Währung, wird ausgelassen)
            if id then
                local _, _, qty = GetLootSlotInfo(slot)
                if ns.IsSecret(qty) or type(qty) ~= "number" then return nil end
                items[id] = (items[id] or 0) + (qty > 0 and qty or 1)
                any = true
            end
        elseif GetLootSlotType then
            -- kein Link: Geld, ein schon geleerter Platz - oder ein Gegenstand, der noch nicht lesbar ist
            local kind = GetLootSlotType(slot)
            if not ns.IsSecret(kind) and kind == ITEM_SLOT then return nil end
        end
    end
    return any and items or nil
end

local function MapID()
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
    local ok, id = pcall(C_Map.GetBestMapForUnit, "player")
    if ok and type(id) == "number" and not ns.IsSecret(id) then return id end
    return nil
end

local function Record(items, now)
    local key, zone, sub = Place()
    local lure
    if cast then key, zone, sub, lure = cast.key, cast.zone, cast.sub, cast.lure end
    if lure == nil then lure = LureActive() end
    local zones = ns.db.fishing.zones
    local stamp = time()
    local z = zones[key]
    if type(z) ~= "table" then
        z = { zone = zone, sub = sub, n = 0, q = 0, lure = 0, secs = 0, nt = 0, first = stamp, items = {} }
        zones[key] = z
    end
    z.map = z.map or MapID()
    z.n, z.last = (z.n or 0) + 1, stamp
    if lure then
        z.lure = (z.lure or 0) + 1
        -- der Bonus galt bei diesem Fang (falls eingestellt): für die Rückrechnung auf "ohne Bonus"
        z.q = (z.q or 0) + ns.BonusRank("lure")
    end
    z.items = z.items or {}
    for id, qty in pairs(items) do
        z.items[id] = (z.items[id] or 0) + qty
        ns.ItemInfo(id) -- Name und Händlerwert anfordern
    end
    -- Angelzeit: der Abstand zum vorigen Fang im selben Gebiet, wenn er kurz genug war
    if lastCatch and lastCatch.key == key and now > lastCatch.t and now - lastCatch.t <= GAP_MAX then
        z.secs = math.floor((z.secs or 0) + (now - lastCatch.t) + 0.5)
        z.nt = (z.nt or 0) + 1
    end
    lastCatch = { key = key, t = now }
    cast = nil
    if not announced then
        announced = true
        ns.Print("Angeln: deine Fänge werden mitgezählt. Auswertung: Reiter \"Angeln\" oder /sprofit angeln.")
    end
    ns.Fire("FISHING_UPDATED")
end

local function OnLoot()
    if counted or not ns.db then return end
    local fishing = IsFishing()
    if fishing == false then return end
    local now = GetTime()
    if fishing == nil then
        -- das Spiel verrät es nicht: nur zählen, wenn gerade ein Angelwurf lief oder eben endete
        if not cast then return end
        if stopAt then
            if now - stopAt > LOOT_GRACE then return end
        elseif now - cast.t > CAST_MAX then
            return
        end
    end
    local ok, items = pcall(ReadLoot)
    if not ok or not items then return end
    counted = true
    Record(items, now)
end

ns.On("LOOT_READY", OnLoot)
ns.On("LOOT_OPENED", OnLoot)
ns.On("LOOT_CLOSED", function() counted = false end)

---------------------------------------------------------------------------
-- Fenster "Angeln": zwei Ansichten - die Fänge eines Gebiets und die Übersicht aller Gebiete
---------------------------------------------------------------------------
local COLS = {
    { key = "name",   x = 12,  w = 180, justify = "LEFT",  title = "Fang" },
    { key = "share",  x = 195, w = 55,  justify = "RIGHT", title = "Anteil" },
    { key = "count",  x = 253, w = 50,  justify = "RIGHT", title = "Stück" },
    { key = "rawAH",  x = 308, w = 80,  justify = "RIGHT", title = "roh im AH" },
    { key = "rawV",   x = 396, w = 88,  justify = "RIGHT", title = "roh Händler" },
    { key = "cookAH", x = 494, w = 100, justify = "RIGHT", title = "gekocht im AH" },
    { key = "cookV",  x = 606, w = 108, justify = "RIGHT", title = "gekocht Händler" },
    { key = "recipe", x = 726, w = 175, justify = "LEFT",  title = "Rezept" },
    { key = "best",   x = 904, w = 85,  justify = "RIGHT", title = "bester Wert" },
    { key = "how",    x = 999, w = 113, justify = "LEFT",  title = "so am meisten" },
}
-- dieselben Spalten in der Übersicht der Gebiete
local OVERVIEW_TITLE = {
    name = "Gebiet", share = "Fänge", count = "Stück", rawAH = "je Fang", rawV = "je Stunde",
    cookAH = "Fänge je Std", cookV = "", recipe = "wertvollster Fang", best = "", how = "zuletzt",
}
local ALL = "*" -- "alle Gebiete zusammen"

local win
local mode, selected = "zone", nil
local keys = {}      -- ALL und die Gebiete, das zuletzt beangelte zuerst
local entries = {}   -- [itemID] = Bewertung des Gegenstands (Calc.Farm / Calc.RawWorth) oder false

local function ZoneName(z)
    if z.sub and z.sub ~= "" then return z.zone .. " - " .. z.sub end
    return z.zone or "?"
end

local function Money(value)
    if not value then return GREY .. "-|r" end
    return ns.MoneyText(math.floor(value))
end

-- Die beste Verwertung eines Gegenstands auf einem Verkaufsweg ("ah" / "vendor"): gelernte Rezepte zuerst.
-- Rückgabe: Verwertung, locked (true: nur über ein noch nicht gelerntes Rezept)
local function PickRoute(e, where)
    local locked
    for _, f in ipairs(e.routes or {}) do
        if f.where == where then
            if not f.unlearned then return f, false end
            locked = locked or f
        end
    end
    return locked, locked ~= nil
end

local function RouteCell(e, where)
    local f, locked = PickRoute(e, where)
    if not f then return GREY .. "-|r" end
    if locked then return GREY .. Calc.FormatMoney(math.floor(f.value)) .. "|r" end
    return ns.MoneyText(math.floor(f.value))
end

local function RecipeCell(e)
    if e.wish then return ORANGE .. "fehlt: " .. ns.ItemName(e.wish.recipe.out) .. "|r" end
    if e.top then return ns.ItemName(e.top.recipe.out) end
    local any = e.routes and e.routes[1]
    if any then return GREY .. "nicht gelernt: " .. ns.ItemName(any.recipe.out) .. "|r" end
    return GREY .. "-|r"
end

local function HowCell(e)
    if e.how == "craft" then
        return GREEN .. (e.top.where == "ah" and "kochen, AH" or "kochen, Händler") .. "|r"
    elseif e.how == "vendor" then
        return "roh, Händler"
    end
    return "roh, AH"
end

-- Was ein Fang wert ist: mit eingestelltem Ködermeister die Hochrechnung für "Köder aktiv", sonst ohne Bonus
local function PerCatch(res)
    local rank = ns.BonusRank("lure")
    if rank > 0 then return Calc.WithLuremaster(res, rank) end
    return res.base
end

local function Fill(row, r)
    if mode == "overview" then
        row.cells.name:SetText(r.label)
        S.SetItemIcon(row.icon, r.top and r.top.itemID)
        row.cells.share:SetText(tostring(r.res.catches))
        row.cells.count:SetText(tostring(r.res.pieces))
        local each = PerCatch(r.res)
        row.cells.rawAH:SetText(Money(each))
        row.cells.rawV:SetText((each and r.res.perHour) and Money(each * r.res.perHour) or (GREY .. "?|r"))
        row.cells.cookAH:SetText(r.res.perHour and tostring(math.floor(r.res.perHour + 0.5)) or (GREY .. "?|r"))
        row.cells.cookV:SetText("")
        row.cells.recipe:SetText(r.top and ns.ItemName(r.top.itemID) or (GREY .. "-|r"))
        row.cells.best:SetText("")
        row.cells.how:SetText(r.last and date("%d.%m.%Y", r.last) or "")
        return
    end
    local e = r.e
    row.cells.name:SetText(ns.ItemName(r.itemID))
    S.SetItemIcon(row.icon, r.itemID)
    row.cells.share:SetText(("%d %%"):format(math.floor(r.share * 100 + 0.5)))
    row.cells.count:SetText(tostring(r.count))
    if not e then
        for _, key in ipairs({ "rawAH", "rawV", "cookAH", "cookV", "recipe", "best" }) do
            row.cells[key]:SetText(GREY .. "-|r")
        end
        row.cells.how:SetText(GREY .. "kein Wert bekannt|r")
        return
    end
    row.cells.rawAH:SetText(Money(e.raw))
    row.cells.rawV:SetText(Money(e.vendor))
    row.cells.cookAH:SetText(RouteCell(e, "ah"))
    row.cells.cookV:SetText(RouteCell(e, "vendor"))
    row.cells.recipe:SetText(RecipeCell(e))
    row.cells.best:SetText(Money(e.best))
    row.cells.how:SetText(HowCell(e))
end

local function ShowTip(row)
    local r = row.entry
    if not r then return end
    local tip = GameTooltip
    tip:SetOwner(row, "ANCHOR_RIGHT")
    if mode == "overview" then
        tip:AddLine(r.label, 1, 0.82, 0)
        tip:AddLine(("%d Fänge, %d Stück"):format(r.res.catches, r.res.pieces), 0.7, 0.7, 0.7)
        tip:AddLine(" ")
        for i, item in ipairs(r.res.rows) do
            if i > 10 then break end
            tip:AddDoubleLine(("%d %%  %s"):format(math.floor(item.share * 100 + 0.5), ns.ItemName(item.itemID)),
                item.value and ns.MoneyText(math.floor(item.value)) or (GREY .. "kein Wert|r"), 1, 1, 1, 1, 1, 1)
        end
        tip:AddLine(" ")
        tip:AddLine("Klick: die Fänge dieses Gebiets", 1, 0.82, 0)
        tip:Show()
        return
    end
    local e = r.e
    tip:AddLine(ns.ItemName(r.itemID), 1, 0.82, 0)
    tip:AddLine(("%d Stück - %d %% aller gezählten Stücke hier"):format(r.count, math.floor(r.share * 100 + 0.5)), 0.7, 0.7, 0.7)
    if not e then
        tip:AddLine("Weder im Auktionshaus gelistet noch mit Händlerwert bekannt.", 0.7, 0.7, 0.7, true)
        tip:Show()
        return
    end
    tip:AddLine(" ")
    if e.raw then
        tip:AddDoubleLine(("Roh im AH (%d gelistet ab %s)"):format(e.listed or 0, Calc.FormatMoney(e.rawPrice)),
            ns.MoneyText(e.raw), 1, 1, 1, 1, 1, 1)
    else
        tip:AddLine("Roh gerade nicht im AH gelistet.", 0.7, 0.7, 0.7)
    end
    if e.vendor then tip:AddDoubleLine("Roh beim Händler", ns.MoneyText(e.vendor), 1, 1, 1, 1, 1, 1) end
    if e.routes and #e.routes > 0 then
        local rank = ns.BonusRank("chef")
        tip:AddLine(" ")
        tip:AddLine("Gekocht (Wert je Stück Fisch):", 1, 0.82, 0)
        for i, f in ipairs(e.routes) do
            if i > 8 then break end
            tip:AddDoubleLine("  als " .. ns.ItemName(f.recipe.out) .. (f.where == "ah" and " im AH" or " beim Händler"),
                ns.MoneyText(math.floor(f.value)), 1, 1, 1, 1, 1, 1)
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
            if f.where == "ah" and f.listed then notes[#notes + 1] = f.listed .. " gelistet" end
            if #notes > 0 then tip:AddLine("    " .. table.concat(notes, "; "), 0.6, 0.6, 0.6, true) end
        end
    end
    tip:AddLine(" ")
    tip:AddLine("AH-Werte: niedrigster gelisteter Preis nach 5 % Gebühr - der Preis, den man unterbieten müsste, kein sicherer Erlös.", 0.6, 0.6, 0.6, true)
    tip:Show()
end

local function Zones()
    return ns.db and ns.db.fishing and ns.db.fishing.zones or {}
end

-- Die Bewertung eines Gegenstands (für diese Neuberechnung gemerkt)
local index, context
local function Entry(itemID)
    local e = entries[itemID]
    if e == nil then
        e = index[itemID] or Calc.RawWorth(context, itemID) or false
        entries[itemID] = e
    end
    return e or nil
end

local function Worth(itemID)
    local e = Entry(itemID)
    return e and e.best or nil
end

local function SkillText()
    local T = C_TradeSkillUI
    if not (T and T.GetProfessionInfoBySkillLineID) then return nil end
    local ok, info = pcall(T.GetProfessionInfoBySkillLineID, FISHING_SKILL_LINE)
    if not ok or type(info) ~= "table" then return nil end
    local level, cap, bonus = info.skillLevel, info.maxSkillLevel, info.skillModifier
    if ns.IsSecret(level) or type(level) ~= "number" or level <= 0 then return nil end
    local text = "Angeln " .. level
    if not ns.IsSecret(bonus) and type(bonus) == "number" and bonus > 0 then text = text .. " +" .. bonus end
    if not ns.IsSecret(cap) and type(cap) == "number" and cap > 0 then text = text .. " / " .. cap end
    return text
end

local function ValueLine(res)
    if not res.base then return "" end
    local rank = ns.BonusRank("lure")
    local parts = {}
    if rank > 0 then
        parts[#parts + 1] = ("Je Fang mit Ködermeister %d und Köder: %s  %s(ohne: %s)|r"):format(
            rank, Money(Calc.WithLuremaster(res, rank)), GREY, Calc.FormatMoney(math.floor(res.base)))
    else
        parts[#parts + 1] = ("Je Fang: %s  %s(mit Ködermeister 2 und Köder etwa %s)|r"):format(
            Money(res.base), GREY, Calc.FormatMoney(math.floor(Calc.WithLuremaster(res, 2))))
    end
    if res.perHour then
        parts[#parts + 1] = ("%d Fänge je Stunde = %s je Stunde"):format(
            math.floor(res.perHour + 0.5), Money(PerCatch(res) * res.perHour))
    else
        parts[#parts + 1] = GREY .. "je Stunde: noch zu wenig gemessen|r"
    end
    if res.unpriced > 0 then parts[#parts + 1] = ORANGE .. res.unpriced .. " Stück ohne Wert|r" end
    return table.concat(parts, "   |   ")
end

local function Rebuild()
    if not (win and win:IsShown()) then return end
    local zones = Zones()
    index, context = ns.WorthIndex()
    entries = {}

    -- die Gebiete, das zuletzt beangelte zuerst
    keys = {}
    for key, z in pairs(zones) do
        if type(z) == "table" and (z.n or 0) > 0 then keys[#keys + 1] = key end
    end
    table.sort(keys, function(a, b)
        local ta, tb = zones[a].last or 0, zones[b].last or 0
        if ta ~= tb then return ta > tb end
        return a < b
    end)
    local here = Place()
    if #keys > 1 then table.insert(keys, 1, ALL) end
    if selected ~= ALL and not zones[selected] then selected = nil end
    if not selected then selected = zones[here] and here or keys[1] end

    for _, col in ipairs(COLS) do
        win.heads[col.key]:SetText(mode == "overview" and OVERVIEW_TITLE[col.key] or col.title)
    end
    win.modeButton:SetText(mode == "overview" and "Einzelnes Gebiet" or "Übersicht")
    win.prev:SetOn(mode == "zone" and #keys > 1)
    win.next:SetOn(mode == "zone" and #keys > 1)

    if #keys == 0 then
        win.list = {}
        win.lines[1]:SetText("Noch keine Fänge gezählt. Angle ein paar Mal - das Addon zählt von selbst mit.")
        win.lines[2]:SetText(GREY .. "Es schaut nur zu: es wirft die Angel nicht aus und hebt nichts auf.|r")
        win.lines[3]:SetText(GREY .. (SkillText() or "") .. "|r")
        win.Redraw()
        return
    end

    local all = {}
    for _, key in ipairs(keys) do
        if key ~= ALL then all[#all + 1] = zones[key] end
    end

    if mode == "overview" then
        local list = {}
        for _, key in ipairs(keys) do
            local rec = key == ALL and Calc.MergeCatches(all) or zones[key]
            local res = Calc.Fishing(rec, Worth)
            list[#list + 1] = {
                key = key, res = res, top = res.rows[1], last = key ~= ALL and rec.last or nil,
                label = key == ALL and "Alle Gebiete zusammen" or ZoneName(rec),
            }
        end
        table.sort(list, function(a, b)
            if (a.key == ALL) ~= (b.key == ALL) then return a.key == ALL end
            local va, vb = PerCatch(a.res) or 0, PerCatch(b.res) or 0
            if va ~= vb then return va > vb end
            return a.label < b.label
        end)
        win.list = list
        win.lines[1]:SetText(("%d Gebiete, das einträglichste je Fang zuerst. Klick auf eine Zeile: die Fänge dort."):format(#all))
        win.lines[2]:SetText(GREY .. "je Fang: was ein Fang im Schnitt wert ist (bester Weg je Fisch). je Stunde: mal die "
            .. "gemessenen Fänge je Stunde.|r")
        win.lines[3]:SetText(GREY .. "Alle Zahlen stammen aus deinen eigenen Fängen. AH-Werte sind der niedrigste "
            .. "gelistete Preis nach 5 % Gebühr - kein sicherer Erlös.|r")
        win.Redraw()
        return
    end

    local rec = selected == ALL and Calc.MergeCatches(all) or zones[selected]
    local res = Calc.Fishing(rec, Worth)
    for _, r in ipairs(res.rows) do r.e = Entry(r.itemID) end
    win.list = res.rows
    local parts = {}
    local name = selected == ALL and "Alle Gebiete zusammen" or ZoneName(rec)
    if selected == here then name = name .. GREEN .. "  (hier stehst du)|r" end
    parts[#parts + 1] = "Gebiet: " .. name
    parts[#parts + 1] = ("%d Fänge, %d Stück"):format(res.catches, res.pieces)
    if res.catches < FEW then parts[#parts + 1] = ORANGE .. "noch wenige Fänge - die Anteile sind ungenau|r" end
    local skill = SkillText()
    if skill then parts[#parts + 1] = skill end
    local lure = LureActive()
    if lure ~= nil then parts[#parts + 1] = lure and (GREEN .. "Köder aktiv|r") or (GREY .. "kein Köder|r") end
    win.lines[1]:SetText(table.concat(parts, "   |   "))
    win.lines[2]:SetText(ValueLine(res))
    local chef = ns.BonusRank("chef")
    win.lines[3]:SetText(GREY .. "Anteile aus eigenen Fängen. AH: niedrigster Preis nach 5 % Gebühr, kein sicherer "
        .. "Erlös. Gekocht: je Fisch"
        .. (chef > 0 and (", Meisterkoch " .. chef .. " im Schnitt") or ", ohne Meisterkoch")
        .. ". Grau: Rezept fehlt.|r")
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

-- Zum vorigen / nächsten Gebiet blättern
local function Step(delta)
    if #keys == 0 then return end
    local at = 1
    for i, key in ipairs(keys) do
        if key == selected then at = i end
    end
    selected = keys[(at - 1 + delta) % #keys + 1]
    win.offset = 0
    Rebuild()
end

S.Register("fish", function()
    win = ns.NewListWindow({
        name = "SellerProfitFishFrame", title = "Seller Profit - Angeln", w = S.W, h = S.H, cols = COLS,
        rows = 19, top = -(S.TOP + 84), fill = Fill, tip = ShowTip, nav = "fish", icon = true,
        hint = "Übersicht: alle Gebiete im Vergleich   |   < und >: Gebiet wechseln   |   Maus auf eine Zeile: Einzelheiten",
        click = function(row)
            if mode ~= "overview" or not row.entry then return end
            selected, mode = row.entry.key, "zone"
            win.offset = 0
            Rebuild()
        end,
    })
    win.next = S.Button(win, ">", 26, 20, function() Step(1) end)
    win.next:SetPoint("TOPRIGHT", win.close, "TOPLEFT", -8, 0)
    win.prev = S.Button(win, "<", 26, 20, function() Step(-1) end)
    win.prev:SetPoint("TOPRIGHT", win.next, "TOPLEFT", -4, 0)
    win.modeButton = S.Button(win, "Übersicht", 130, 20, function()
        mode = mode == "overview" and "zone" or "overview"
        win.offset = 0
        Rebuild()
    end)
    win.modeButton:SetPoint("TOPRIGHT", win.prev, "TOPLEFT", -8, 0)
    win:SetScript("OnShow", function()
        -- beim Öffnen: das Gebiet, in dem du stehst (falls dort schon etwas gezählt wurde)
        local here = Place()
        if Zones()[here] then selected = here end
        Rebuild()
    end)
    return win
end)

function ns.ToggleFishing()
    ns.TogglePanel("fish")
end

for _, message in ipairs({ "FISHING_UPDATED", "PRICES_UPDATED", "ITEMS_UPDATED", "RECIPES_UPDATED", "BONUS_UPDATED" }) do
    ns.Listen(message, RequestRebuild)
end
