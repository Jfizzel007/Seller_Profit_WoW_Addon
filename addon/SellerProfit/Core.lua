-- SellerProfit - Core.lua
-- Start, Ereignisse, gespeicherte Daten und Chat-Befehle.
-- Das Addon liest nur: es kauft, verkauft und stellt nichts selbst her.
local ADDON, ns = ...

ns.VERSION = "0.8.1"
ns.DB_SCHEMA = 1

local PREFIX = "|cff33d17aSeller Profit|r: "
function ns.Print(text)
    print(PREFIX .. tostring(text))
end

-- Neuere Clients verbergen manche Ereigniswerte ("secret values"): sie dürfen nicht gelesen werden
function ns.IsSecret(value)
    return issecretvalue ~= nil and issecretvalue(value) == true
end

---------------------------------------------------------------------------
-- Verteiler. Er kennt zwei Arten von Themen, die gleich behandelt werden:
--   Spiel-Ereignisse   ns.On("MERCHANT_SHOW", fn)      das Spiel meldet etwas
--   eigene Meldungen   ns.Listen("PRICES_UPDATED", fn) ein Modul sagt den anderen Bescheid (ns.Fire)
-- Jeder Empfänger läuft für sich: bricht einer mit einem Fehler ab, bekommen die übrigen die Nachricht trotzdem.
--
-- Eigene Meldungen: DB_READY, CHAR_READY, RECIPES_UPDATED, PRICES_UPDATED, ITEMS_UPDATED, INVENTORY_UPDATED,
-- LEDGER_UPDATED, FISHING_UPDATED, BONUS_UPDATED, SCAN_STATE
---------------------------------------------------------------------------
local function NewChannel()
    local subscribers = {}
    local channel = {}
    function channel.Join(topic, fn)
        local group = subscribers[topic]
        if group then
            group[#group + 1] = fn
        else
            subscribers[topic] = { fn }
        end
    end
    function channel.Has(topic) return subscribers[topic] ~= nil end
    function channel.Send(topic, ...)
        local group = subscribers[topic]
        for i = 1, group and #group or 0 do
            local fine, problem = pcall(group[i], ...)
            if not fine then geterrorhandler()(problem) end
        end
    end
    return channel
end

local messages = NewChannel()
ns.Listen, ns.Fire = messages.Join, messages.Send

local game = NewChannel()
local ear = CreateFrame("Frame") -- nimmt die Ereignisse des Spiels entgegen
ear:SetScript("OnEvent", function(_, ...) game.Send(...) end)

-- Ein Spiel-Ereignis abonnieren. Rückgabe: false, wenn dieser Client das Ereignis nicht kennt.
function ns.On(event, fn)
    if not game.Has(event) and not pcall(ear.RegisterEvent, ear, event) then return false end
    game.Join(event, fn)
    return true
end

---------------------------------------------------------------------------
-- Gespeicherte Daten (accountweit, in WTF\Account\<Account>\SavedVariables\SellerProfit.lua).
-- Der Client schreibt die Datei nur beim Ausloggen und bei /reload.
--
-- SellerProfitDB = {
--   schema    = 1,
--   chars     = { [GUID] = { name, realm, faction, seen } },
--   recipes   = { [GUID] = { [BerufsID] = { name, scanned, count, list = { recipe, ... } } } },
--   markets   = { ["Realm|Fraktion"] = { lastScan, items, prices = { [itemID] = { p, n, t, gone } } } },
--   vendorBuy = { [itemID] = Stückpreis, den ein Händler zuletzt gezeigt hat (Nachlässe schon enthalten) },
--   settings  = { chef = Rang Meisterkoch (0-5), lure = Rang Ködermeister (0-2) }   (siehe Bonus.lua)
--               (0.6.0 und 0.7.0 kannten außerdem haggle und die Tabelle vendorSeen - beides entfällt)
--   fishing   = { v = 1, zones = { ["Gebiet|Untergebiet"] = { ... } } }   gezählte Angelfänge (siehe Fish.lua)
--   ui        = { pos = Position der Hauptfenster, minimap = { angle, hide } }
--   itemCache = { key = "Build|Sprache", items = { [itemID] = { n = Name, s = Händler-Verkaufspreis } } },
--   snapshots = { { v, t, market, realm, faction, complete, items, data, tiers }, ... }   (für den PC-Import)
--   inventory = { [GUID] = { bags = { [itemID] = Stück }, bagsAt, bank = { [itemID] = Stück }, bankAt } }
--   ledger    = { { id, t, k = "buy" | "sale" | "vendor", i = itemID, n = Name, q = Menge, c = Kupfer,
--                   f = AH-Gebühr, ch = GUID }, ... }   eigene Käufe und Verkäufe (siehe Ledger.lua)
--   ledgerSeq = letzte vergebene id;  ledgerMail = schon gezählte Abrechnungen aus dem Briefkasten
-- }
---------------------------------------------------------------------------
local function InitDB()
    SellerProfitDB = SellerProfitDB or {}
    local db = SellerProfitDB
    db.schema = db.schema or ns.DB_SCHEMA
    db.chars = db.chars or {}
    db.recipes = db.recipes or {}
    db.markets = db.markets or {}
    db.vendorBuy = db.vendorBuy or {}
    db.settings = db.settings or {}
    -- Feilschen wird nicht mehr umgerechnet (siehe ns.VendorBuy in Items.lua): die Reste aus 0.6.0/0.7.0 weg
    db.vendorSeen = nil
    db.settings.haggle = nil
    db.ui = db.ui or {}
    if type(db.fishing) ~= "table" then db.fishing = { v = 1 } end
    if type(db.fishing.zones) ~= "table" then db.fishing.zones = {} end
    db.snapshots = db.snapshots or {}
    db.inventory = db.inventory or {}
    db.ledger = db.ledger or {}
    db.ledgerMail = db.ledgerMail or {}
    -- Namen und Händlerpreise gelten nur für diese Spielversion und Sprache
    local _, build = GetBuildInfo()
    local key = tostring(build) .. "|" .. tostring(GetLocale())
    if type(db.itemCache) ~= "table" or db.itemCache.key ~= key then
        db.itemCache = { key = key, items = {} }
    end
    ns.db = db
end

ns.On("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    InitDB()
    ns.Fire("DB_READY")
end)

---------------------------------------------------------------------------
-- Realm-Name. Beobachtet am 21.11.2026: GetRealmName() lieferte einen leeren Text, nachdem es drei Tage lang
-- den Namen geliefert hatte. Ohne Namen entsteht ein zweiter, namenloser Markt ("|Horde"): der Preisverlauf
-- beginnt neu und die Charaktere gelten nicht mehr als zusammengehörig.
-- Deshalb: fehlt der Name, gilt der Name, den ein schon bekannter Charakter mit derselben Realm-Kennung in
-- der GUID trägt ("Player-<Kennung>-…"). Ist keiner bekannt, bleibt der Name leer.
---------------------------------------------------------------------------
local function GuidRealm(guid)
    return type(guid) == "string" and guid:match("^Player%-(%d+)%-") or nil
end

local function ResolveRealm(guid)
    local name = GetRealmName()
    if type(name) == "string" and name ~= "" then return name end
    local id = GuidRealm(guid)
    if not id then return "" end
    local oneRealm = true
    for g, c in pairs(ns.db.chars) do
        if GuidRealm(g) ~= id then
            oneRealm = false
        elseif type(c) == "table" and type(c.realm) == "string" and c.realm ~= "" then
            return c.realm
        end
    end
    -- Beobachtet am 22.11.2026: nachdem sich alle Charaktere einmal ohne Namen eingeloggt hatten, trug keiner
    -- mehr einen Namen. Er steht dann noch an den gespeicherten Märkten ("Realm|Fraktion") und Scans.
    -- Übernommen wird er nur, wenn er eindeutig ist und alle bekannten Charaktere auf diesem Realm sind.
    if not oneRealm then return "" end
    local found, ambiguous
    local function See(realm)
        if type(realm) ~= "string" or realm == "" then return end
        if found and found ~= realm then ambiguous = true end
        found = found or realm
    end
    for key in pairs(ns.db.markets) do
        if type(key) == "string" then See(key:match("^(.*)|[^|]*$")) end
    end
    for _, snap in ipairs(ns.db.snapshots) do
        if type(snap) == "table" then See(snap.realm) end
    end
    if found and not ambiguous then return found end
    return ""
end

-- Bringt Daten in Ordnung, die ohne Realm-Namen gespeichert wurden. Es wird nichts gelöscht: der namenlose
-- Markt geht im benannten auf (neuerer Preisstand, Verlauf beider nach Zeit geordnet).
local function RepairRealm(realm, faction, guid)
    local db, id = ns.db, GuidRealm(guid)
    if not id then return end
    local oneRealm = true
    for g, c in pairs(db.chars) do
        if GuidRealm(g) ~= id then
            oneRealm = false
        elseif type(c) == "table" and (c.realm == nil or c.realm == "") then
            c.realm = realm
        end
    end
    -- Scans und Markt tragen keine GUID: nur zuordnen, wenn alle bekannten Charaktere auf diesem Realm sind
    if not oneRealm then return end
    local key, orphanKey = realm .. "|" .. faction, "|" .. faction
    for _, snap in ipairs(db.snapshots) do
        if type(snap) == "table" and snap.realm == "" and snap.faction == faction then
            snap.realm, snap.market = realm, key
        end
    end
    local orphan = db.markets[orphanKey]
    if type(orphan) ~= "table" then return end
    local named = db.markets[key]
    if type(named) ~= "table" then
        db.markets[key] = orphan
    else
        local newer, older = orphan, named
        if (named.lastScan or 0) > (orphan.lastScan or 0) then newer, older = named, orphan end
        local history = newer.history or {}
        for itemID, old in pairs(older.history or {}) do
            local merged = {}
            for _, e in ipairs(old) do merged[#merged + 1] = e end
            for _, e in ipairs(history[itemID] or {}) do merged[#merged + 1] = e end
            table.sort(merged, function(a, b) return (a[1] or 0) < (b[1] or 0) end)
            history[itemID] = merged
        end
        newer.history = history
        db.markets[key] = newer
    end
    db.markets[orphanKey] = nil
end

-- Die GUID des Charakters ist erst nach dem Einloggen verlässlich
ns.On("PLAYER_LOGIN", function()
    if not ns.db then InitDB() end
    ns.charKey = UnitGUID("player")
    ns.realm = ResolveRealm(ns.charKey)
    ns.faction = UnitFactionGroup("player") or "?"
    if ns.realm ~= "" then
        local ok, err = pcall(RepairRealm, ns.realm, ns.faction, ns.charKey)
        if not ok then ns.Print("Hinweis: gespeicherte Daten ohne Realm-Namen ließen sich nicht zuordnen: " .. tostring(err)) end
    end
    if ns.charKey then
        local c = ns.db.chars[ns.charKey] or {}
        c.name = UnitName("player") or c.name or "?"
        c.realm, c.faction, c.seen = ns.realm, ns.faction, time()
        ns.db.chars[ns.charKey] = c
    end
    ns.Fire("CHAR_READY")
end)

-- Das Auktionshaus ist nach Fraktion getrennt: Preise gelten je Realm und Fraktion
function ns.MarketKey()
    return (ns.realm or "?") .. "|" .. (ns.faction or "?")
end

function ns.Market(create)
    if not ns.db then return nil end
    local key = ns.MarketKey()
    local m = ns.db.markets[key]
    if not m and create then
        m = { prices = {} }
        ns.db.markets[key] = m
    end
    return m
end

---------------------------------------------------------------------------
-- Chat-Befehle
---------------------------------------------------------------------------
local function Status()
    local chars, profs, recipes = 0, 0, 0
    for _, byProf in pairs(ns.db.recipes) do
        chars = chars + 1
        for _, data in pairs(byProf) do
            profs = profs + 1
            recipes = recipes + (data.count or 0)
        end
    end
    ns.Print(("Version %s - %d Rezepte aus %d Berufen von %d Charakteren."):format(ns.VERSION, recipes, profs, chars))
    ns.Print("Vermächtnis-Boni in der Rechnung: " .. (ns.BonusSummary() or "keine eingestellt") .. ".")
    local m = ns.Market(false)
    if m and m.lastScan then
        ns.Print(("Letzter AH-Scan (%s): vor %s, %d Gegenstände. Gespeicherte Scans: %d."):format(
            ns.MarketKey(), ns.AgeText(time() - m.lastScan), m.items or 0, #ns.db.snapshots))
    else
        ns.Print(("Noch kein AH-Scan für %s."):format(ns.MarketKey()))
    end
end

-- 7500 Sekunden -> "2 Std"
function ns.AgeText(seconds)
    if seconds < 90 then return "1 Min" end
    if seconds < 5400 then return math.floor(seconds / 60 + 0.5) .. " Min" end
    if seconds < 129600 then return math.floor(seconds / 3600 + 0.5) .. " Std" end
    return math.floor(seconds / 86400 + 0.5) .. " Tagen"
end

local BONUS_WORDS = {
    koch = "chef", meisterkoch = "chef", koeder = "lure", koedermeister = "lure",
}
local HAGGLE_NOTE = "Feilschen muss nicht eingestellt werden: das Addon nimmt den Preis, den dir ein Händler zeigt - "
    .. "der Nachlass steckt darin schon. Besuche den Händler nach dem Skillen einmal neu."

SLASH_SELLERPROFIT1 = "/sellerprofit"
SLASH_SELLERPROFIT2 = "/sprofit"
SlashCmdList["SELLERPROFIT"] = function(msg)
    msg = (msg or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    if not ns.db then return end
    -- "koch 5" / "koeder 2": den Rang eines Vermächtnis-Bonus einstellen
    local word, number = msg:match("^(%a+)%s+(%d+)$")
    local bonusKey = BONUS_WORDS[word or ""]
    if bonusKey then
        ns.SetBonusRank(bonusKey, tonumber(number))
        ns.Print("Vermächtnis-Boni in der Rechnung: " .. (ns.BonusSummary() or "keine eingestellt") .. ".")
    elseif msg:match("^feilschen") then
        ns.Print(HAGGLE_NOTE)
    elseif msg == "scan" then
        ns.StartScan()
    elseif msg == "status" then
        Status()
    elseif msg == "farm" then
        ns.ToggleFarm()
    elseif msg == "bilanz" then
        ns.ToggleLedger()
    elseif msg == "boni" then
        ns.ToggleBonus()
    elseif msg == "angeln" then
        ns.ToggleFishing()
    elseif msg == "kochen" then
        ns.ToggleCooking()
    elseif msg == "minimap" then
        ns.ToggleMinimapButton()
    elseif msg == "" then
        ns.ToggleWindow()
    else
        ns.Print("/sprofit - Fenster öffnen oder schließen")
        ns.Print("/sprofit farm - das Farm-Fenster (Rohstoffe der Sammelberufe)")
        ns.Print("/sprofit angeln - gezählte Fänge je Gebiet und was sie wert sind")
        ns.Print("/sprofit kochen - Kochrezepte mit Zutat, Preisen und Fundort der Zutat")
        ns.Print("/sprofit bilanz - eigene Käufe und Verkäufe")
        ns.Print("/sprofit boni - Vermächtnis-Boni einstellen (auch: /sprofit koch 5, /sprofit koeder 2)")
        ns.Print("/sprofit minimap - den Knopf an der Minikarte aus- oder einblenden")
        ns.Print("/sprofit scan - Auktionshaus scannen (das Auktionshaus muss offen sein)")
        ns.Print("/sprofit status - was gespeichert ist")
    end
end
