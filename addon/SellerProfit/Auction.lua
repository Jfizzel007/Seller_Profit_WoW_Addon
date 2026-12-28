-- SellerProfit - Auction.lua
-- Auktionshaus-Scan in zwei Schritten. Er startet nur auf Knopfdruck und liest nur - er kauft nichts.
--   1. Überblick: eine leere Suche listet jeden angebotenen Gegenstand mit seinem niedrigsten Preis und
--      der gelisteten Menge.
--   2. Preisstufen: für jedes Material der bekannten Rezepte eine Einzelsuche - wie viel gibt es zu
--      welchem Preis. Höchstens rund 90 Suchen pro Minute.
-- Verwendet ausschließlich C_AuctionHouse (die Auktionshaus-API des Forever-Clients).
local ADDON, ns = ...

local PAGE_WAIT = 8        -- Sekunden, die auf eine Antwortseite gewartet wird
local PAGE_RETRIES = 3     -- so oft wird eine ausgebliebene Seite noch einmal angefragt
local MAX_SNAPSHOTS = 30   -- so viele Scans bleiben für den späteren PC-Import gespeichert
local FORGET_AFTER = 30 * 86400 -- nicht mehr gelistete Preise werden nach 30 Tagen vergessen
local TIER_GAP = 0.65      -- Sekunden Pause nach jeder beantworteten Einzelsuche
local TIER_WAIT = 4        -- Sekunden, die auf die Antwort einer Einzelsuche gewartet wird
local KEY_WAITS = 10       -- so oft (je 0,2 s) wird vor einer Einzelsuche auf die Gegenstandsdaten gewartet
local EMPTY_RETRIES = 2    -- so oft wird nach einer leeren Antwort sofort noch einmal gesucht
local MAX_TIERS = 40       -- so viele Preisstufen werden je Gegenstand behalten
local MAX_ROWS = 500       -- so viele Angebote werden je Gegenstand höchstens gelesen
local HISTORY_MAX = 30     -- so viele Scans umfasst der Preisverlauf eines Gegenstands im Spiel

local AH = C_AuctionHouse
local scan       -- der laufende Überblick-Scan (nil: keiner)
local tier       -- die laufende Preisstufen-Abfrage (nil: keine)
local ownSend    -- true, während wir selbst eine Suche abschicken
ns.ahOpen = false

-- Einzelsuchen nach Preis aufsteigend sortiert
local PRICE_SORT = {
    sortOrder = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0,
    reverseSort = false,
}

local function Ready()
    return not AH.IsThrottledMessageSystemReady or AH.IsThrottledMessageSystemReady()
end

local function HasAPI()
    return AH and AH.SendBrowseQuery and AH.GetBrowseResults and AH.RequestMoreBrowseResults and AH.HasFullBrowseResults
end

local function HasTierAPI()
    return AH and AH.SendSearchQuery and AH.MakeItemKey and AH.GetNumCommoditySearchResults
        and AH.GetCommoditySearchResultInfo
end

function ns.IsScanning()
    return scan ~= nil or tier ~= nil
end

local function Stop(reason)
    if not scan then return end
    scan = nil
    if reason then ns.Print(reason) end
    ns.Fire("SCAN_STATE")
end

-- Antwort bleibt aus: noch einmal anfragen, danach abbrechen (es wird dann nichts gespeichert)
local Send
local function Arm()
    local s = scan
    s.token = (s.token or 0) + 1
    local token = s.token
    C_Timer.After(PAGE_WAIT, function()
        if scan ~= s or s.token ~= token then return end
        s.retries = s.retries + 1
        if s.retries > PAGE_RETRIES then
            return Stop("AH-Scan abgebrochen: das Auktionshaus hat nicht geantwortet. Es wurde nichts gespeichert.")
        end
        Send()
    end)
end

-- Die erste Seite (leere Suche) oder die nächste anfragen, sobald das Auktionshaus Anfragen annimmt
function Send()
    local s = scan
    if not s then return end
    if not Ready() then
        C_Timer.After(0.3, function() if scan == s then Send() end end)
        return
    end
    ownSend = true
    if s.gotFirst then
        AH.RequestMoreBrowseResults()
    else
        AH.SendBrowseQuery({ searchString = "", sorts = {}, filters = {}, itemClassFilters = {} })
    end
    ownSend = false
    s.sent = true
    Arm()
end

-- Ergebnisse einer Seite übernehmen. Jede Variante eines Gegenstands (Stufe, Suffix) ist ein eigener Eintrag.
local function Add(results)
    local s = scan
    for _, r in ipairs(results or {}) do
        local k = r.itemKey
        if type(k) == "table" and type(k.itemID) == "number"
            and type(r.minPrice) == "number" and r.minPrice > 0
            and type(r.totalQuantity) == "number" and r.totalQuantity > 0 then
            local key = k.itemID .. ":" .. (k.itemLevel or 0) .. ":" .. (k.itemSuffix or 0) .. ":" .. (k.battlePetSpeciesID or 0)
            if not s.keys[key] then s.count = s.count + 1 end
            s.keys[key] = { k.itemID, r.minPrice, r.totalQuantity }
        end
    end
end

---------------------------------------------------------------------------
-- Schritt 2: Preisstufen der Materialien
---------------------------------------------------------------------------
local SendTier, NextTier

-- Abfrage beenden und die gelesenen Stufen in den Schnappschuss des Scans schreiben.
-- reason = nil: alle Materialien wurden abgefragt.
local function EndTiers(reason)
    local t = tier
    if not t then return end
    tier = nil
    local text, count = ns.Codec.EncodeTiers(t.result)
    if count > 0 then
        t.snapshot.tiers = text
        t.snapshot.tierItems = count
        t.snapshot.tiersComplete = reason == nil
    end
    if reason then
        ns.Print(("%s Preisstufen für %d Materialien wurden gespeichert."):format(reason, count))
    else
        local missed = t.failed > 0 and (", %d ohne Antwort"):format(t.failed) or ""
        ns.Print(("Preisstufen fertig: %d Materialien in %d Sekunden%s."):format(
            count, math.max(1, math.floor(GetTime() - t.started + 0.5)), missed))
        -- (zur Fehlersuche: wie oft eine Suche unbeantwortet blieb oder leer zurückkam)
        if t.timeouts > 0 or t.empties > 0 then
            ns.Print(("  %d Suchen blieben ohne Antwort, %d kamen leer zurück und wurden wiederholt."):format(
                t.timeouts, t.empties))
        end
    end
    ns.Fire("PRICES_UPDATED")
    ns.Fire("SCAN_STATE")
end

-- Die Einzelsuche für das aktuelle Material abschicken, sobald das Auktionshaus Anfragen annimmt
function SendTier()
    local t = tier
    if not t then return end
    if not Ready() then
        C_Timer.After(0.3, function() if tier == t then SendTier() end end)
        return
    end
    local itemID = t.current
    local key = AH.MakeItemKey(itemID)
    -- Solange das Spiel die Daten des Gegenstands noch nicht geladen hat, bleibt eine Suche danach oft
    -- unbeantwortet: erst kurz darauf warten (die Abfrage selbst stößt das Laden an)
    if AH.GetItemKeyInfo and t.keyWaits < KEY_WAITS and not AH.GetItemKeyInfo(key) then
        t.keyWaits = t.keyWaits + 1
        C_Timer.After(0.2, function() if tier == t and t.current == itemID then SendTier() end end)
        return
    end
    t.token = t.token + 1
    local token = t.token
    AH.SendSearchQuery(key, { PRICE_SORT }, false)
    C_Timer.After(TIER_WAIT, function()
        if tier ~= t or t.token ~= token then return end
        t.timeouts = t.timeouts + 1
        -- keine Antwort: einmal am Ende der Reihe erneut versuchen, danach auslassen
        if not t.retried[itemID] then
            t.retried[itemID] = true
            t.queue[#t.queue + 1] = itemID
        else
            t.failed = t.failed + 1
        end
        NextTier()
    end)
end

function NextTier()
    local t = tier
    if not t then return end
    t.token = t.token + 1
    t.current = table.remove(t.queue, 1)
    t.keyWaits, t.emptyTries = 0, 0
    if not t.current then return EndTiers() end
    ns.Fire("SCAN_STATE")
    SendTier()
end

-- Die Antwort enthielt kein Angebot, obwohl der Gegenstand gelistet ist: gleich noch einmal suchen.
-- Nach EMPTY_RETRIES Versuchen bleibt es bei der normalen Wartezeit.
local function EmptyAnswer(itemID)
    local t = tier
    if t.emptyTries >= EMPTY_RETRIES then return end
    t.emptyTries = t.emptyTries + 1
    t.empties = t.empties + 1
    t.token = t.token + 1 -- die laufende Wartezeit gilt nicht mehr; die neue Suche setzt eine neue
    C_Timer.After(0.5, function() if tier == t and t.current == itemID then SendTier() end end)
end

-- Antwort auf die Einzelsuche: rows = { { Stückpreis, Menge }, ... }; full = alle Angebote wurden gelesen
local function GotTiers(itemID, rows, full)
    local t = tier
    local tiers, truncated = ns.Codec.MergeTiers(rows, MAX_TIERS)
    if not full or truncated then tiers.partial = true end
    t.result[itemID] = tiers
    local m = ns.Market(false)
    local e = m and m.prices[itemID]
    if e then
        e.tiers = tiers
        -- Abgang seit dem vorigen Scan: was aus dessen Preisstufen verschwunden ist (eine Schätzung)
        if e.prevTiers then
            e.drop, e.dropSince = ns.Codec.TierDrop(e.prevTiers, tiers), e.prevT
            e.prevTiers, e.prevT = nil, nil
        end
    end
    t.token = t.token + 1 -- die Antwort ist da: Wartezeit beenden
    t.current = nil
    C_Timer.After(TIER_GAP, function() if tier == t then NextTier() end end)
end

-- Nach dem Überblick: alle Materialien abfragen, die gerade gelistet sind. false: nichts zu tun
local function StartTiers(listed, snapshot)
    if not HasTierAPI() or not ns.ahOpen then return false end
    local queue = {}
    for _, id in ipairs(ns.MaterialIDs()) do
        if listed[id] then queue[#queue + 1] = id end
    end
    if #queue == 0 then return false end
    tier = {
        queue = queue, total = #queue, result = {}, retried = {}, failed = 0, token = 0,
        timeouts = 0, empties = 0, keyWaits = 0, emptyTries = 0,
        started = GetTime(), snapshot = snapshot,
    }
    -- die Gegenstandsdaten aller Materialien schon jetzt anfordern, damit die Einzelsuchen nicht warten
    if AH.GetItemKeyInfo then
        for _, id in ipairs(queue) do pcall(AH.GetItemKeyInfo, AH.MakeItemKey(id)) end
    end
    ns.Print(("Preisstufen für %d Materialien werden gelesen (etwa %d Minuten) - das Auktionshaus bitte offen lassen."):format(
        #queue, math.max(1, math.ceil(#queue / 60))))
    NextTier()
    return true
end

local function Finish()
    local s = scan
    scan = nil
    -- je Gegenstand: der niedrigste Preis über alle Varianten und die Menge insgesamt
    local items, count = {}, 0
    for _, v in pairs(s.keys) do
        local e = items[v[1]]
        if not e then
            items[v[1]] = { p = v[2], n = v[3] }
            count = count + 1
        else
            if v[2] < e.p then e.p = v[2] end
            e.n = e.n + v[3]
        end
    end
    -- ein leeres Auktionshaus lässt sich nicht von einer ausgebliebenen Antwort unterscheiden
    if count == 0 then
        ns.Print("AH-Scan ohne Ergebnis: das Auktionshaus hat keine Angebote geliefert. Es wurde nichts gespeichert.")
        ns.Fire("SCAN_STATE")
        return
    end

    local now = time()
    local m = ns.Market(true)
    for id, e in pairs(items) do
        local old = m.prices[id]
        local entry = { p = math.floor(e.p), n = e.n, t = now }
        -- die Preisstufen des vorigen Scans aufheben, bis die neuen gelesen sind: aus dem Vergleich wird
        -- der Abgang geschätzt (siehe GotTiers)
        if old and not old.gone and old.tiers then
            entry.prevTiers, entry.prevT = old.tiers, old.t
        end
        m.prices[id] = entry
    end
    -- Preisverlauf der Zutaten und Produkte aller Rezepte: { Zeitpunkt, Mindestpreis, Menge } je Scan,
    -- 0 / 0 = nicht gelistet
    m.history = m.history or {}
    for id in pairs(ns.TrackedIDs()) do
        local h = m.history[id] or {}
        m.history[id] = h
        local e = items[id]
        h[#h + 1] = { now, e and math.floor(e.p) or 0, e and e.n or 0 }
        while #h > HISTORY_MAX do table.remove(h, 1) end
    end
    -- der Scan war vollständig: was nicht darin vorkam, ist gerade nicht gelistet
    for id, e in pairs(m.prices) do
        if not items[id] then
            if now - (e.t or 0) > FORGET_AFTER then
                m.prices[id] = nil
            else
                e.gone, e.n = true, 0
            end
        end
    end
    m.lastScan, m.items = now, count

    -- Schnappschuss für die spätere Preisverlaufs-Datenbank auf dem PC
    local data = ns.Codec.Encode(items)
    local snaps = ns.db.snapshots
    local snapshot = {
        v = ns.Codec.FORMAT, t = now, market = ns.MarketKey(), realm = ns.realm, faction = ns.faction,
        complete = true, items = count, variants = s.count, data = data,
    }
    snaps[#snaps + 1] = snapshot
    local dropped = 0
    while #snaps > MAX_SNAPSHOTS do
        table.remove(snaps, 1)
        dropped = dropped + 1
    end

    ns.Print(("AH-Scan fertig: %d verschiedene Gegenstände in %d Sekunden (%d Seiten)."):format(
        count, math.max(1, math.floor(GetTime() - s.started + 0.5)), s.pages))
    if dropped > 0 then
        ns.Print(("Hinweis: es bleiben nur die letzten %d Scans gespeichert - der älteste wurde entfernt."):format(MAX_SNAPSHOTS))
    end
    ns.Fire("PRICES_UPDATED")
    ns.Fire("SCAN_STATE")
    StartTiers(items, snapshot)
end

local function Next()
    local s = scan
    if AH.HasFullBrowseResults() then return Finish() end
    s.pages = s.pages + 1
    s.retries = 0
    Send()
end

function ns.StartScan()
    if not HasAPI() then
        return ns.Print("Die Auktionshaus-API (C_AuctionHouse) fehlt in diesem Client - kein Scan möglich.")
    end
    if not ns.ahOpen then return ns.Print("Öffne zuerst das Auktionshaus.") end
    if scan or tier then return ns.Print("Ein AH-Scan läuft bereits.") end
    scan = { keys = {}, count = 0, pages = 1, retries = 0, started = GetTime(), gotFirst = false }
    ns.Print("AH-Scan läuft - das Auktionshaus bitte offen lassen und nicht selbst suchen.")
    ns.Fire("SCAN_STATE")
    Send()
end

-- Fortschritt für die Anzeige als Text (nil: kein Scan)
function ns.ScanProgress()
    if scan then return ("%d Einträge gelesen"):format(scan.count) end
    if tier then
        return ("Preisstufen %d von %d"):format(math.max(0, tier.total - #tier.queue), tier.total)
    end
    return nil
end

ns.On("AUCTION_HOUSE_SHOW", function()
    ns.ahOpen = true
    ns.Fire("SCAN_STATE")
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
    ns.ahOpen = false
    if scan then
        Stop("AH-Scan abgebrochen: das Auktionshaus wurde geschlossen. Es wurde nichts gespeichert.")
    elseif tier then
        -- der Überblick ist schon gespeichert; es fehlen nur die Stufen der restlichen Materialien
        EndTiers("Preisstufen abgebrochen: das Auktionshaus wurde geschlossen.")
    else
        ns.Fire("SCAN_STATE")
    end
end)

-- Antwort auf eine Einzelsuche nach Stapelware (Erz, Barren, Stoff ...)
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function(itemID)
    local t = tier
    if not t or ns.IsSecret(itemID) or itemID ~= t.current then return end
    local rows = {}
    local n = AH.GetNumCommoditySearchResults(itemID) or 0
    for i = 1, math.min(n, MAX_ROWS) do
        local info = AH.GetCommoditySearchResultInfo(itemID, i)
        if info and type(info.unitPrice) == "number" and info.unitPrice > 0
            and type(info.quantity) == "number" and info.quantity > 0 then
            rows[#rows + 1] = { info.unitPrice, info.quantity }
        end
    end
    if #rows == 0 then return EmptyAnswer(itemID) end
    local full = n <= MAX_ROWS
        and (not AH.HasFullCommoditySearchResults or AH.HasFullCommoditySearchResults(itemID))
    GotTiers(itemID, rows, full)
end)

-- Antwort auf eine Einzelsuche nach Einzelstücken (Material, das nicht stapelbar gehandelt wird).
-- buyoutAmount gilt als Preis für ein Stück, quantity als Anzahl der Angebote zu diesem Preis.
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
    local t = tier
    if not t or ns.IsSecret(itemKey) or type(itemKey) ~= "table" or itemKey.itemID ~= t.current then return end
    if not (AH.GetNumItemSearchResults and AH.GetItemSearchResultInfo) then return end
    local rows = {}
    local n = AH.GetNumItemSearchResults(itemKey) or 0
    for i = 1, math.min(n, MAX_ROWS) do
        local info = AH.GetItemSearchResultInfo(itemKey, i)
        if info and type(info.buyoutAmount) == "number" and info.buyoutAmount > 0 then
            local qty = (type(info.quantity) == "number" and info.quantity > 0) and info.quantity or 1
            rows[#rows + 1] = { info.buyoutAmount, qty }
        end
    end
    if #rows == 0 then return EmptyAnswer(t.current) end
    local full = n <= MAX_ROWS
        and (not AH.HasFullItemSearchResults or AH.HasFullItemSearchResults(itemKey))
    GotTiers(t.current, rows, full)
end)

-- Die Liste wurde neu aufgebaut: alles bisher Gelesene verwerfen und die ganze Liste neu lesen
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", function()
    -- (vor unserer eigenen Anfrage gehört die Liste noch zu einer früheren Suche)
    if not scan or not scan.sent then return end
    scan.gotFirst = true
    scan.keys, scan.count = {}, 0
    scan.token = (scan.token or 0) + 1 -- die Antwort ist da: Wartezeit beenden
    Add(AH.GetBrowseResults())
    ns.Fire("SCAN_STATE")
    Next()
end)

-- Eine weitere Seite wurde angehängt
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", function(added)
    if not scan or not scan.gotFirst then return end
    scan.token = (scan.token or 0) + 1
    if type(added) == "table" and not ns.IsSecret(added) then Add(added) end
    ns.Fire("SCAN_STATE")
    Next()
end)

ns.On("AUCTION_HOUSE_BROWSE_FAILURE", function()
    Stop("AH-Scan abgebrochen: das Auktionshaus hat die Suche abgelehnt. Es wurde nichts gespeichert.")
end)

-- Eine andere Suche während des Scans (von dir oder einem anderen Addon) ersetzt die Liste des Spiels:
-- weiterlesen würde sie als "das ganze Auktionshaus" speichern. Deshalb: abbrechen, nichts speichern.
if AH and hooksecurefunc then
    for _, name in ipairs({ "SendBrowseQuery", "SearchForFavorites", "SearchForItemKeys" }) do
        if AH[name] then
            hooksecurefunc(AH, name, function()
                if scan and not ownSend then
                    Stop("AH-Scan abgebrochen: es wurde eine andere Suche gestartet. Es wurde nichts gespeichert - bitte erneut scannen.")
                end
            end)
        end
    end
end
