-- SellerProfit - Inventory.lua
-- Bestand: was jeder Charakter in den Taschen und in der Bank hat. Es wird nur gezählt - nichts wird bewegt.
--
-- Beide Orte sind gleich beschrieben: `ids` nennt die Behälter, `open` sagt, ob das Spiel sie gerade zeigt.
-- Die Taschen sind immer lesbar, die Bank nur, solange ihr Fenster offen ist. Gespeichert wird je Ort der
-- letzte bekannte Stand: inventory[GUID] = { bags, bagsAt, bank, bankAt }.
local ADDON, ns = ...

local places = {
    bags = {
        open = true,
        ids = function()
            local list = {}
            for id = 0, NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4 do table.insert(list, id) end
            return list
        end,
    },
    bank = {
        open = false,
        -- die gekauften Bankfächer; nil, wenn der Client sie nicht nennt (dann bleibt die Bank ungezählt)
        ids = function()
            local own = Enum and Enum.BankType and Enum.BankType.Character
            if not (own and C_Bank and C_Bank.FetchPurchasedBankTabIDs) then return nil end
            local ok, tabs = pcall(C_Bank.FetchPurchasedBankTabIDs, own)
            return ok and type(tabs) == "table" and tabs[1] and tabs or nil
        end,
    },
}

-- Der Inhalt eines Orts als { [itemID] = Stück }; nil, wenn er sich nicht lesen lässt
local function Contents(place)
    local api = C_Container
    local ids = api and api.GetContainerNumSlots and api.GetContainerItemInfo and place.ids()
    if not ids then return nil end
    local sum = {}
    for _, id in ipairs(ids) do
        for slot = 1, api.GetContainerNumSlots(id) or 0 do
            local stack = api.GetContainerItemInfo(id, slot)
            local item = stack and stack.itemID
            if type(item) == "number" then
                sum[item] = (sum[item] or 0) + (stack.stackCount or 1)
            end
        end
    end
    return sum
end

-- Der Taschenstand in diesem Augenblick (das Kontobuch vergleicht damit vorher und nachher)
function ns.BagCounts()
    return Contents(places.bags)
end

---------------------------------------------------------------------------
-- Lesen und speichern
---------------------------------------------------------------------------
local ownedTotals -- Summen über alle Charaktere dieses Markts; nil heißt: beim nächsten Abruf neu bilden

local function Store()
    if not (ns.db and ns.charKey) then return end
    local mine = ns.db.inventory[ns.charKey] or {}
    local read = false
    for name, place in pairs(places) do
        local items = place.open and Contents(place)
        if items then
            mine[name], mine[name .. "At"] = items, time()
            read = true
        end
    end
    if not read then return end
    ns.db.inventory[ns.charKey] = mine
    ownedTotals = nil
    ns.Fire("INVENTORY_UPDATED")
end

-- Beute und Handwerk lösen viele Ereignisse auf einmal aus: gelesen wird einmal, kurz nach dem ersten
local waiting = false
local function StoreSoon(delay)
    if waiting then return end
    waiting = true
    C_Timer.After(delay, function()
        waiting = false
        Store()
    end)
end

-- Nach dem Einloggen braucht der Client einen Moment, bis die Taschen gefüllt sind
ns.On("PLAYER_ENTERING_WORLD", function() StoreSoon(2.5) end)
ns.On("BAG_UPDATE_DELAYED", function() StoreSoon(0.5) end)
ns.On("PLAYERBANKSLOTS_CHANGED", function() StoreSoon(0.5) end)
ns.On("BANKFRAME_OPENED", function()
    places.bank.open = true
    StoreSoon(0.3)
end)
ns.On("BANKFRAME_CLOSED", function() places.bank.open = false end)

---------------------------------------------------------------------------
-- Abfragen
---------------------------------------------------------------------------
-- Gehört der Charakter zum Markt des gerade gespielten (gleicher Realm, gleiche Fraktion)?
function ns.SameMarket(charKey)
    local char = ns.db and ns.db.chars[charKey]
    return char ~= nil and char.realm == ns.realm and char.faction == ns.faction
end

-- Ruft fn(charKey, Bestand) für jeden Charakter dieses Markts auf
local function EachOwner(fn)
    for charKey, stock in pairs(ns.db and ns.db.inventory or {}) do
        if ns.SameMarket(charKey) then fn(charKey, stock) end
    end
end

-- Stück im Besitz aller Charaktere dieses Markts (Taschen und Bank)
function ns.Owned(itemID)
    if not ownedTotals then
        local sum = {}
        EachOwner(function(_, stock)
            for name in pairs(places) do
                for id, qty in pairs(stock[name] or {}) do sum[id] = (sum[id] or 0) + qty end
            end
        end)
        ownedTotals = sum
    end
    return ownedTotals[itemID] or 0
end

-- Wer hat wie viel davon: { { name, qty }, ... }, der meiste zuerst
function ns.OwnedBy(itemID)
    local owners = {}
    EachOwner(function(charKey, stock)
        local qty = 0
        for name in pairs(places) do qty = qty + (stock[name] and stock[name][itemID] or 0) end
        if qty > 0 then table.insert(owners, { name = ns.db.chars[charKey].name or "?", qty = qty }) end
    end)
    table.sort(owners, function(a, b)
        if a.qty == b.qty then return a.name < b.name end
        return a.qty > b.qty
    end)
    return owners
end

-- Wurde bei irgendeinem Charakter dieses Markts schon ein Bestand gelesen?
function ns.HasInventory()
    local any = false
    EachOwner(function(_, stock) any = any or stock.bags ~= nil or stock.bank ~= nil end)
    return any
end
