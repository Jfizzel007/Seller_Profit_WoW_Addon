-- SellerProfit - Ledger.lua
-- Kontobuch: was du im Auktionshaus kaufst und verkaufst und was du beim Händler verkaufst.
-- Es wird nur mitgeschrieben, was das Spiel bestätigt - das Addon kauft und verkauft nichts selbst.
--   Kauf im AH       wenn das Spiel den Kauf bestätigt (du hast ihn im Auktionshaus-Fenster ausgelöst)
--   Verkauf im AH    aus der Abrechnungspost im Briefkasten (wird gelesen, während der Briefkasten offen ist)
--   Verkauf Händler  wenn bei offenem Händlerfenster Gegenstände verschwinden und genau ihr Händlerwert
--                    an Geld dazukommt
local ADDON, ns = ...

local MAX_ENTRIES = 5000        -- so viele Einträge bleiben im Spiel; die Datenbank auf dem PC behält alle
local MAIL_BUCKET = 300         -- Sekunden: zwei gleiche Abrechnungen in diesem Abstand gelten als dieselbe
local MAIL_KEEP = 40 * 86400    -- so lange merkt sich das Addon, welche Abrechnungen es schon gezählt hat

-- Einen Eintrag anhängen. kind: "buy" (Kauf im AH), "sale" (Verkauf im AH), "vendor" (Verkauf beim Händler)
-- total: bezahlt bzw. erlöst (beim AH-Verkauf vor Abzug der Gebühr); fee: die Gebühr des Auktionshauses
local function Add(kind, itemID, name, qty, total, fee, when)
    if not (ns.db and ns.charKey) or type(qty) ~= "number" or qty <= 0 or type(total) ~= "number" or total < 0 then
        return
    end
    local db = ns.db
    db.ledgerSeq = (db.ledgerSeq or 0) + 1
    local list = db.ledger
    list[#list + 1] = {
        id = db.ledgerSeq, t = when or time(), k = kind, i = itemID, n = name, q = qty,
        c = math.floor(total + 0.5), f = fee and math.floor(fee + 0.5) or nil, ch = ns.charKey,
    }
    while #list > MAX_ENTRIES do table.remove(list, 1) end
    ns.Fire("LEDGER_UPDATED")
end

---------------------------------------------------------------------------
-- Kauf im Auktionshaus: Stapelware
-- Das Auktionshaus-Fenster fragt erst den Preis an (StartCommoditiesPurchase), du bestätigst
-- (ConfirmCommoditiesPurchase), und das Spiel meldet den Erfolg. Wir schauen dabei nur zu.
---------------------------------------------------------------------------
local AH = C_AuctionHouse
if AH and AH.ConfirmCommoditiesPurchase and hooksecurefunc then
    local quote   -- der angefragte Kauf mit dem Preis, den das Auktionshaus dafür nennt
    local pending -- der bestätigte Kauf, bis das Spiel ihn meldet
    if AH.StartCommoditiesPurchase then
        hooksecurefunc(AH, "StartCommoditiesPurchase", function(itemID, quantity)
            if ns.IsSecret(itemID) or ns.IsSecret(quantity) then return end
            quote = { itemID = itemID, qty = quantity }
        end)
        ns.On("COMMODITY_PRICE_UPDATED", function(unitPrice, totalPrice)
            if quote and not ns.IsSecret(totalPrice) then quote.total = tonumber(totalPrice) end
        end)
    end
    hooksecurefunc(AH, "ConfirmCommoditiesPurchase", function(itemID, quantity)
        if ns.IsSecret(itemID) or ns.IsSecret(quantity) then return end
        local total = quote and quote.itemID == itemID and quote.qty == quantity and quote.total or nil
        pending = { itemID = itemID, qty = quantity, total = total, money = GetMoney() }
        quote = nil
    end)
    -- bezahlt: der genannte Preis, sonst das Geld, das die Taschen verlassen hat
    local function Done()
        local p = pending
        pending = nil
        if not p or type(p.itemID) ~= "number" or type(p.qty) ~= "number" then return end
        local total = p.total
        if not total then
            local now = GetMoney()
            if p.money and now and p.money > now then total = p.money - now end
        end
        if total then Add("buy", p.itemID, nil, p.qty, total) end
    end
    -- (je nach Client kommt die eine oder die andere Meldung; die erste zählt, einmal)
    ns.On("COMMODITY_PURCHASE_SUCCEEDED", Done)
    ns.On("COMMODITY_PURCHASED", Done)
    ns.On("COMMODITY_PURCHASE_FAILED", function() pending = nil end)
end

---------------------------------------------------------------------------
-- Kauf im Auktionshaus: Einzelstücke. Nur ein Sofortkauf zählt - bei einem Gebot kann man noch
-- überboten werden.
---------------------------------------------------------------------------
if AH and AH.PlaceBid and hooksecurefunc then
    local buying = {} -- [auctionID] = { itemID, qty, total }
    local function Quantity(itemKey, auctionID)
        if not (AH.GetNumItemSearchResults and AH.GetItemSearchResultInfo) then return nil end
        for i = 1, AH.GetNumItemSearchResults(itemKey) or 0 do
            local r = AH.GetItemSearchResultInfo(itemKey, i)
            if r and r.auctionID == auctionID then return r.quantity end
        end
        return nil
    end
    hooksecurefunc(AH, "PlaceBid", function(auctionID, bid)
        if ns.IsSecret(auctionID) or ns.IsSecret(bid) then return end
        pcall(function()
            local info = AH.GetAuctionInfoByID and AH.GetAuctionInfoByID(auctionID)
            local key = info and info.itemKey
            if not (key and type(key.itemID) == "number") then return end
            local buyout = info.buyoutAmount
            if type(buyout) == "number" and buyout > 0 and type(bid) == "number" and bid >= buyout then
                buying[auctionID] = { itemID = key.itemID, qty = Quantity(key, auctionID) or 1, total = buyout }
            end
        end)
    end)
    ns.On("AUCTION_HOUSE_PURCHASE_COMPLETED", function(auctionID)
        if ns.IsSecret(auctionID) then return end
        local b = buying[auctionID]
        if b then
            buying[auctionID] = nil
            Add("buy", b.itemID, nil, b.qty, b.total)
        end
    end)
    ns.On("AUCTION_HOUSE_CLOSED", function() buying = {} end)
end

---------------------------------------------------------------------------
-- Verkauf im Auktionshaus: die Abrechnungspost ("Auktion erfolgreich"). Jede Abrechnung wird einmal
-- gezählt, auch wenn sie länger im Briefkasten liegt.
---------------------------------------------------------------------------
-- Der Zeitpunkt des Verkaufs: Post verfällt nach 30 Tagen, daraus ergibt sich, wann sie ankam
local function SaleTime(daysLeft)
    return math.floor(time() + ((daysLeft or 30) - 30) * 86400)
end

local function ScanMail()
    if not (ns.db and ns.charKey and MailFrame and MailFrame:IsShown()) then return end
    if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxInvoiceInfo) then return end
    local seen = ns.db.ledgerMail
    local counts = {} -- wie oft dieselbe Abrechnung gerade im Briefkasten liegt
    for index = 1, GetInboxNumItems() or 0 do
        local invoiceType, itemName, _, bid, _, _, consignment, _, _, _, count = GetInboxInvoiceInfo(index)
        if invoiceType == "seller" and type(itemName) == "string" and type(bid) == "number" and bid > 0 then
            local daysLeft = select(7, GetInboxHeaderInfo(index))
            local when = SaleTime(daysLeft)
            local qty = (type(count) == "number" and count > 0) and count or 1
            local base = ns.charKey .. "|" .. itemName .. "|" .. bid .. "|" .. qty .. "|"
            local bucket = math.floor(when / MAIL_BUCKET)
            local key = base .. bucket
            counts[key] = (counts[key] or 0) + 1
            -- schon gezählt? (die Nachbarfenster mitprüfen: der errechnete Zeitpunkt schwankt um Sekunden)
            local known = (seen[key] and seen[key].n or 0)
                + (seen[base .. (bucket - 1)] and seen[base .. (bucket - 1)].n or 0)
                + (seen[base .. (bucket + 1)] and seen[base .. (bucket + 1)].n or 0)
            if counts[key] > known then
                seen[key] = { n = (seen[key] and seen[key].n or 0) + 1, t = when }
                Add("sale", ns.ItemIDByName(itemName), itemName, qty, bid, consignment or 0, when)
            end
        end
    end
    -- alte Merker vergessen
    local limit = time() - MAIL_KEEP
    for key, e in pairs(seen) do
        if (e.t or 0) < limit then seen[key] = nil end
    end
end

ns.On("MAIL_INBOX_UPDATE", function() C_Timer.After(0.3, ScanMail) end)

---------------------------------------------------------------------------
-- Verkauf beim Händler: bei offenem Händlerfenster verschwinden Gegenstände aus den Taschen und genau
-- ihr Händlerwert kommt an Geld dazu. Passt der Betrag nicht (Reparatur, Kauf, Rückkauf), wird nichts
-- gezählt.
---------------------------------------------------------------------------
local merchant -- { counts = Taschenstand, money = Geld } solange das Händlerfenster offen ist
local checking = false

local function CheckMerchant()
    checking = false
    if not merchant then return end
    local counts, money = ns.BagCounts(), GetMoney()
    if not counts or not money then return end
    local gain, expected, sold, known = money - merchant.money, 0, {}, true
    for itemID, before in pairs(merchant.counts) do
        local diff = before - (counts[itemID] or 0)
        if diff > 0 then
            local sell = ns.VendorSell(itemID)
            if not sell then known = false end
            expected = expected + (sell or 0) * diff
            sold[#sold + 1] = { itemID = itemID, qty = diff, total = (sell or 0) * diff }
        end
    end
    if gain > 0 and known and #sold > 0 and expected == gain then
        for _, s in ipairs(sold) do
            if s.total > 0 then Add("vendor", s.itemID, nil, s.qty, s.total) end
        end
    end
    merchant = { counts = counts, money = money }
end

local function QueueMerchantCheck()
    if not merchant or checking then return end
    checking = true
    C_Timer.After(0.4, CheckMerchant)
end

ns.On("MERCHANT_SHOW", function()
    C_Timer.After(0.5, function()
        local counts = ns.BagCounts()
        if counts then merchant = { counts = counts, money = GetMoney() } end
    end)
end)
ns.On("MERCHANT_CLOSED", function() merchant = nil end)
ns.On("BAG_UPDATE_DELAYED", QueueMerchantCheck)
ns.On("PLAYER_MONEY", QueueMerchantCheck)

---------------------------------------------------------------------------
-- Auswertung
---------------------------------------------------------------------------
-- Summen der Einträge seit `since` (Sekunden; nil: alle) für die Charaktere dieses Markts:
-- { bought, soldAH (vor Gebühr), fees, soldVendor, net = soldAH - fees + soldVendor - bought, entries }
function ns.LedgerTotals(since)
    local sum = { bought = 0, soldAH = 0, fees = 0, soldVendor = 0, net = 0, entries = 0 }
    for _, e in ipairs(ns.db and ns.db.ledger or {}) do
        if (not since or e.t >= since) and ns.SameMarket(e.ch) then
            sum.entries = sum.entries + 1
            if e.k == "buy" then
                sum.bought = sum.bought + e.c
            elseif e.k == "sale" then
                sum.soldAH = sum.soldAH + e.c
                sum.fees = sum.fees + (e.f or 0)
            elseif e.k == "vendor" then
                sum.soldVendor = sum.soldVendor + e.c
            end
        end
    end
    sum.net = sum.soldAH - sum.fees + sum.soldVendor - sum.bought
    return sum
end

-- Die Einträge dieses Markts, neuester zuerst
function ns.LedgerEntries()
    local out = {}
    local list = ns.db and ns.db.ledger or {}
    for i = #list, 1, -1 do
        if ns.SameMarket(list[i].ch) then out[#out + 1] = list[i] end
    end
    return out
end
