-- SellerProfit - Items.lua
-- Gegenstandsdaten aus dem Spiel: Name, Händler-Verkaufspreis, und was Händler für Material verlangen.
local ADDON, ns = ...

local GetInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo

local requested = {} -- Gegenstände, deren Daten gerade vom Server geladen werden

-- Name und Händler-Verkaufspreis eines Gegenstands.
-- Der Client lädt Gegenstandsdaten bei Bedarf nach: solange sie fehlen, kommt nil zurück (nie ein
-- erfundener Wert), und "ITEMS_UPDATED" meldet, wenn sie da sind.
-- Rückgabe: name, sell   (sell: Kupfer pro Stück, 0 = kein Händler kauft es)
function ns.ItemInfo(itemID)
    if type(itemID) ~= "number" or not ns.db then return nil end
    local cache = ns.db.itemCache.items
    local c = cache[itemID]
    if c then return c.n, c.s end
    local name, _, _, _, _, _, _, _, _, _, sell = GetInfo(itemID)
    if name and type(sell) == "number" then
        cache[itemID] = { n = name, s = sell }
        requested[itemID] = nil
        return name, sell
    end
    if not requested[itemID] then
        requested[itemID] = true
        if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemID) end
    end
    return nil
end

function ns.ItemName(itemID)
    return (ns.ItemInfo(itemID)) or ("Gegenstand " .. tostring(itemID))
end

-- Die Item-ID zu einem Namen, soweit das Addon den Gegenstand kennt (Zutaten und Produkte der Rezepte);
-- sonst nil. Die Abrechnungspost des Auktionshauses nennt nur den Namen.
function ns.ItemIDByName(name)
    if type(name) ~= "string" or not ns.db then return nil end
    for itemID, e in pairs(ns.db.itemCache.items) do
        if e.n == name then return itemID end
    end
    return nil
end

-- Händler-Verkaufspreis pro Stück: Zahl > 0, 0 (nicht verkaufbar) oder nil (noch unbekannt)
function ns.VendorSell(itemID)
    local _, sell = ns.ItemInfo(itemID)
    return sell
end

-- Nachgeladene Daten: gesammelt melden, nicht für jeden Gegenstand einzeln
local pendingFire = false
ns.On("GET_ITEM_INFO_RECEIVED", function(itemID)
    if ns.IsSecret(itemID) or not requested[itemID] then return end
    requested[itemID] = nil
    if pendingFire then return end
    pendingFire = true
    C_Timer.After(0.5, function()
        pendingFire = false
        ns.Fire("ITEMS_UPDATED")
    end)
end)

---------------------------------------------------------------------------
-- Was Händler für Material verlangen (Flussmittel, Kohle, Faden ...).
-- Gemerkt wird nur, was ein Händler wirklich gezeigt hat: unbegrenzter Vorrat, Preis in Gold.
---------------------------------------------------------------------------
ns.On("MERCHANT_SHOW", function()
    C_Timer.After(0.3, function()
        if not (ns.db and GetMerchantNumItems and GetMerchantItemID and C_MerchantFrame and C_MerchantFrame.GetItemInfo) then return end
        local changed = false
        for i = 1, GetMerchantNumItems() or 0 do
            local id = GetMerchantItemID(i)
            local info = C_MerchantFrame.GetItemInfo(i)
            if id and info and type(info.price) == "number" and info.price > 0
                and info.numAvailable == -1 and not info.hasExtendedCost then
                local unit = math.ceil(info.price / math.max(1, info.stackCount or 1))
                if ns.db.vendorBuy[id] ~= unit then
                    ns.db.vendorBuy[id] = unit
                    changed = true
                end
            end
        end
        if changed then ns.Fire("PRICES_UPDATED") end
    end)
end)

-- Was ein Händler für ein Stück verlangt (nil: kein Händlerpreis bekannt): genau der Preis, den ein Händler
-- zuletzt gezeigt hat. Nachlässe (Vermächtnis-Bonus "Feilschen", Ruf) stecken in diesem Preis schon drin und
-- werden nicht noch einmal abgezogen. Bis 0.7.0 rechnete das Addon den Preis mit einem von Hand eingestellten
-- Feilschen-Rang um - das zog den Nachlass doppelt ab, wenn der Händler ihn schon gewährt hatte.
function ns.VendorBuy(itemID)
    if not ns.db then return nil end
    local price = ns.db.vendorBuy[itemID]
    if type(price) ~= "number" then return nil end
    return price
end

---------------------------------------------------------------------------
-- Einkaufsangebot für die Berechnung (siehe Calc.lua: ctx.buy).
-- Auktionshaus: der niedrigste Preis des letzten vollständigen Scans dieses Realms und dieser Fraktion.
-- Was beim letzten Scan nicht gelistet war, hat keinen Preis (es kann gerade nicht gekauft werden).
-- Händlerware zählt zum Händlerpreis, wenn der nicht teurer ist.
---------------------------------------------------------------------------
function ns.BuyOffer(itemID)
    if not ns.db then return nil end
    local offer
    local m = ns.Market(false)
    local e = m and m.prices[itemID]
    if e and not e.gone and e.p and e.p > 0 then
        offer = { unit = e.p, avail = e.n, src = "ah", age = time() - (e.t or 0) }
        -- Preisstufen aus der Einzelsuche (falls erfasst): dann zählt deren günstigste Stufe als Stückpreis
        if type(e.tiers) == "table" and e.tiers[1] then
            offer.tiers = e.tiers
            offer.unit = e.tiers[1][1]
        end
    end
    local vendor = ns.VendorBuy(itemID)
    if vendor and (not offer or vendor <= offer.unit) then
        offer = { unit = vendor, src = "vendor" }
    end
    return offer
end

-- Der niedrigste AH-Preis eines gerade gelisteten Gegenstands (nil: nicht gelistet). Damit wird bewertet,
-- was eigenes Material im Auktionshaus wert wäre.
function ns.AHPrice(itemID)
    local m = ns.Market(false)
    local e = m and m.prices[itemID]
    if e and not e.gone and e.p and e.p > 0 then return e.p end
    return nil
end

-- Wie viele Stück eines Gegenstands gerade gelistet sind (nil: nicht gelistet)
function ns.AHListed(itemID)
    local m = ns.Market(false)
    local e = m and m.prices[itemID]
    if e and not e.gone and e.p and e.p > 0 then return e.n end
    return nil
end

-- Der zuletzt gesehene AH-Preis eines Gegenstands, der gerade nicht gelistet ist (nur zur Anzeige)
function ns.LastSeenPrice(itemID)
    local m = ns.Market(false)
    local e = m and m.prices[itemID]
    if e and e.gone and e.p then return e.p, time() - (e.t or 0) end
end
