-- SellerProfit - Panels.lua
-- Zwei weitere Fenster:
--   Einkaufszettel  für ein Rezept und eine Stückzahl: was zu kaufen ist und bis zu welchem Preis
--   Bilanz          das Kontobuch der eigenen Käufe und Verkäufe (siehe Ledger.lua)
local ADDON, ns = ...
local Calc = ns.Calc
local S = ns.Style

local GREY, ORANGE, GREEN, RED = "|cff909090", "|cffffa040", "|cff73e68c", "|cffff5555"
local ROW_H = 20

---------------------------------------------------------------------------
-- Ein Listenfenster: Titelzeile, Kopfzeilen, Spalten und blätterbare Zeilen.
-- opts = { name, title, w, h, cols, rows, top (y der ersten Zeile), fill(row, entry), tip(row) oder nil,
--          hint, r, g, b (Farbe der Titelzeile) }
-- Das Fenster bekommt: list (die Einträge), Redraw(), lines[1..3] (Textzeilen über der Liste)
---------------------------------------------------------------------------
-- (auch das Angel-Fenster benutzt diese Funktion; dazu opts.nav = Schlüssel eines Hauptfensters,
--  opts.icon = true für ein Gegenstandssymbol vor der ersten Spalte (oder der Schlüssel einer anderen
--  Spalte, z. B. "name"), opts.click(row) für Klicks.
--  Das Fenster bekommt außerdem heads[key] - die Texte der Spaltenköpfe.)
local function NewWindow(opts)
    local f = S.Window({ name = opts.name, title = opts.title, w = opts.w, h = opts.h, nav = opts.nav,
        strata = opts.nav and "HIGH" or "DIALOG", y = opts.nav and 0 or 30 })
    local base = opts.nav and S.TOP or S.HEAD

    -- drei Textzeilen über der Liste
    f.lines = {}
    for i = 1, 3 do
        f.lines[i] = S.TextLine(f, -(base + 8 + (i - 1) * 18))
    end

    f.heads = {}
    for _, col in ipairs(opts.cols) do
        local head = ns.MakeText(f, "GameFontNormal", col, opts.top + 18)
        head:SetText(col.title)
        f.heads[col.key] = head
    end
    S.Rule(f, opts.top + 3)

    f.list, f.offset, f.rowFrames = {}, 0, {}
    for i = 1, opts.rows do
        local row = S.Row(f, i, opts.w - 16, ROW_H)
        row:SetPoint("TOPLEFT", 8, opts.top - (i - 1) * ROW_H)
        row.cells = {}
        for _, col in ipairs(opts.cols) do
            row.cells[col.key] = ns.MakeText(row, "GameFontHighlight", { x = col.x - 8, w = col.w, justify = col.justify }, -4)
        end
        if opts.icon then
            -- das Symbol steht vor der ersten Spalte - oder vor der Spalte, deren Schlüssel opts.icon nennt
            local col = opts.cols[1]
            for _, c in ipairs(opts.cols) do
                if c.key == opts.icon then col = c end
            end
            S.RowIcon(row, row.cells[col.key], col.x - 8, col.w)
        end
        if opts.click then
            row:RegisterForClicks("LeftButtonUp")
            row:SetScript("OnClick", opts.click)
        end
        if opts.tip then
            row:SetScript("OnEnter", opts.tip)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
        f.rowFrames[i] = row
    end

    f.range = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.range:SetPoint("BOTTOMRIGHT", -12, 10)
    f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.hint:SetPoint("BOTTOMLEFT", 12, 10)
    f.hint:SetWidth(opts.w - 140)
    f.hint:SetJustifyH("LEFT")
    if f.hint.SetWordWrap then f.hint:SetWordWrap(false) end
    f.hint:SetText(GREY .. (opts.hint or "") .. "|r")

    function f.Redraw()
        if not f:IsShown() then return end
        local maxOffset = math.max(0, #f.list - opts.rows)
        if f.offset > maxOffset then f.offset = maxOffset end
        if f.offset < 0 then f.offset = 0 end
        for i = 1, opts.rows do
            local row, entry = f.rowFrames[i], f.list[f.offset + i]
            row.entry = entry
            if entry then
                opts.fill(row, entry)
                row:Show()
            else
                row:Hide()
            end
        end
        if #f.list > opts.rows then
            f.range:SetText(("%d-%d von %d"):format(f.offset + 1, math.min(f.offset + opts.rows, #f.list), #f.list))
        else
            f.range:SetText("")
        end
    end

    f:EnableMouseWheel(true)
    f:SetScript("OnMouseWheel", function(_, delta)
        f.offset = f.offset - delta * 3
        f.Redraw()
    end)
    return f
end
ns.NewListWindow = NewWindow

---------------------------------------------------------------------------
-- Einkaufszettel
---------------------------------------------------------------------------
local SHOP_COLS = {
    { key = "name",  x = 12,  w = 210, justify = "LEFT",  title = "Material" },
    { key = "qty",   x = 227, w = 70,  justify = "RIGHT", title = "Menge" },
    { key = "owned", x = 302, w = 80,  justify = "RIGHT", title = "im Bestand" },
    { key = "upTo",  x = 387, w = 95,  justify = "RIGHT", title = "kaufen bis" },
    { key = "cost",  x = 487, w = 100, justify = "RIGHT", title = "Kosten" },
    { key = "limit", x = 592, w = 105, justify = "RIGHT", title = "lohnt bis (Schnitt)" },
    { key = "note",  x = 707, w = 185, justify = "LEFT",  title = "Hinweis" },
}
local ROUTE_NAME = { vendor = "Verkauf beim Händler", ah = "Verkauf im AH" }

local shop       -- das Fenster
local shopState  -- { recipe, route, revenueEach, max, crafts }

local function ShopFill(row, b)
    row.cells.name:SetText(ns.ItemName(b.itemID))
    S.SetItemIcon(row.icon, b.itemID)
    row.cells.qty:SetText(tostring(b.qty))
    local owned = ns.Owned(b.itemID)
    row.cells.owned:SetText(owned > 0 and tostring(owned) or (GREY .. "-|r"))
    row.cells.upTo:SetText(ns.MoneyText(b.upTo))
    row.cells.cost:SetText(ns.MoneyText(b.cost))
    if b.limit == nil then
        row.cells.limit:SetText(GREY .. "?|r")
    elseif b.limit > 0 then
        row.cells.limit:SetText(ns.MoneyText(b.limit))
    else
        row.cells.limit:SetText(RED .. "keiner|r")
    end
    local note
    if b.src == "vendor" then
        note = "beim Händler kaufen"
    elseif b.short then
        note = ORANGE .. "nicht genug gelistet|r"
    elseif not b.exact then
        note = ORANGE .. "ohne Preisstufen|r"
    else
        note = "im AH kaufen"
    end
    row.cells.note:SetText(note)
end

local function ShopRefresh()
    if not (shop and shop:IsShown() and shopState) then return end
    local s = shopState
    local yield = (s.recipe.yield and s.recipe.yield > 1) and (s.recipe.yield .. " x ") or ""
    shop.title:SetText("Einkaufszettel: " .. yield .. ns.ItemName(s.recipe.out))
    local list = ns.ShoppingFor(s.recipe, s.crafts, s.revenueEach)
    if not list then
        shop.list = {}
        shop.lines[1]:SetText(RED .. "Für eine Zutat gibt es gerade keinen Preis - kein Einkaufszettel möglich.|r")
        shop.lines[2]:SetText("")
        shop.lines[3]:SetText("")
        shop.Redraw()
        return
    end
    shop.list = list.items
    local profit = ""
    if list.profit then
        profit = ("   |   Erlös %s   |   Gewinn %s"):format(ns.MoneyText(list.revenue), ns.MoneyText(list.profit))
    end
    shop.lines[1]:SetText(("%d %s, %s   |   Kosten %s%s"):format(
        list.crafts, list.crafts == 1 and "Herstellung" or "Herstellungen", ROUTE_NAME[s.route] or "?",
        ns.MoneyText(list.cost), profit))
    local steps = {}
    for _, step in ipairs(list.steps) do
        steps[#steps + 1] = step.crafts .. " x " .. (step.recipe.name or "?")
    end
    shop.lines[2]:SetText("Herstellen: " .. table.concat(steps, ", dann "))
    if s.route == "ah" then
        shop.lines[3]:SetText(ORANGE .. "Der Gewinn im AH gilt nur, wenn sich alles zum niedrigsten gelisteten Preis verkauft.|r")
    else
        shop.lines[3]:SetText(GREY .. "Kosten für die ganze Menge über die Preisstufen. Was du schon hast, steht unter \"im Bestand\".|r")
    end
    shop.Redraw()
end

local function ShopSet(crafts)
    if not shopState then return end
    if crafts < 1 then crafts = 1 end
    if crafts > 5000 then crafts = 5000 end
    shopState.crafts = crafts
    ShopRefresh()
end

local function ShopBuild()
    shop = NewWindow({
        name = "SellerProfitShoppingFrame", title = "Einkaufszettel", w = 905, h = 400, cols = SHOP_COLS,
        rows = 12, top = -118, fill = ShopFill, icon = true,
        hint = "kaufen bis: bis zu diesem Stückpreis kaufen   |   lohnt bis: so viel darf es im Schnitt kosten",
    })
    -- Stückzahl ändern
    local buttons = {
        { "-10", function() ShopSet(shopState.crafts - 10) end },
        { "-1", function() ShopSet(shopState.crafts - 1) end },
        { "+1", function() ShopSet(shopState.crafts + 1) end },
        { "+10", function() ShopSet(shopState.crafts + 10) end },
        { "+100", function() ShopSet(shopState.crafts + 100) end },
        { "Max", function() ShopSet(shopState.max or shopState.crafts) end },
    }
    local anchor = shop.close
    for i = #buttons, 1, -1 do
        local b = S.Button(shop, buttons[i][1], 46, 20, buttons[i][2])
        b:SetPoint("TOPRIGHT", anchor, "TOPLEFT", -6, 0)
        anchor = b
    end
end

-- Den Einkaufszettel für ein bewertetes Rezept öffnen. route: "vendor" oder "ah".
-- Start mit der Stückzahl, für die es sich lohnt (falls bekannt), sonst mit einer Herstellung.
function ns.OpenShopping(res, route)
    if not res or not res.recipe then return end
    if not shop then ShopBuild() end
    local fields = Calc.ROUTES[route] or Calc.ROUTES.vendor
    local revenueEach = res[fields.revenue]
    local max = res.batch and res.batch.crafts or nil
    shopState = {
        recipe = res.recipe, route = route, revenueEach = revenueEach, max = max,
        crafts = (route == "vendor" and max) or 1,
    }
    shop.offset = 0
    shop:Show()
    ShopRefresh()
end

---------------------------------------------------------------------------
-- Bilanz
---------------------------------------------------------------------------
local LEDGER_COLS = {
    { key = "time",   x = 12,  w = 120, justify = "LEFT",  title = "Zeit" },
    { key = "kind",   x = 137, w = 150, justify = "LEFT",  title = "Art" },
    { key = "name",   x = 292, w = 300, justify = "LEFT",  title = "Gegenstand" },
    { key = "qty",    x = 597, w = 70,  justify = "RIGHT", title = "Menge" },
    { key = "amount", x = 672, w = 130, justify = "RIGHT", title = "Betrag" },
    { key = "each",   x = 807, w = 110, justify = "RIGHT", title = "je Stück" },
    { key = "who",    x = 937, w = 170, justify = "LEFT",  title = "Charakter" },
}
local KIND_TEXT = { buy = "Kauf im AH", sale = "Verkauf im AH", vendor = "Verkauf Händler" }

local ledger

local function LedgerFill(row, e)
    row.cells.time:SetText(date("%d.%m. %H:%M", e.t))
    row.cells.kind:SetText(KIND_TEXT[e.k] or "?")
    -- die Abrechnungspost nennt nur den Namen: vielleicht kennt das Addon den Gegenstand erst inzwischen
    local itemID = e.i or ns.ItemIDByName(e.n)
    row.cells.name:SetText(itemID and ns.ItemName(itemID) or (e.n or "?"))
    S.SetItemIcon(row.icon, itemID)
    row.cells.qty:SetText(tostring(e.q))
    -- Kauf: bezahlt (rot); Verkauf im AH: nach Abzug der Gebühr; Verkauf beim Händler: der Erlös
    local amount = e.c
    if e.k == "sale" then amount = e.c - (e.f or 0) end
    if e.k == "buy" then
        row.cells.amount:SetText(RED .. "-" .. Calc.FormatMoney(amount) .. "|r")
    else
        row.cells.amount:SetText(ns.MoneyText(amount))
    end
    row.cells.each:SetText(Calc.FormatMoney(math.floor(amount / e.q + 0.5)))
    local c = ns.db.chars[e.ch]
    row.cells.who:SetText(c and c.name or "?")
end

local function TotalsText(label, since)
    local s = ns.LedgerTotals(since)
    local net = s.net < 0 and (RED .. Calc.FormatMoney(s.net) .. "|r") or (GREEN .. "+" .. Calc.FormatMoney(s.net) .. "|r")
    return ("%s: gekauft %s   |   verkauft AH %s (nach %s Gebühr)   |   verkauft Händler %s   |   Ergebnis %s"):format(
        label, Calc.FormatMoney(s.bought), Calc.FormatMoney(s.soldAH - s.fees), Calc.FormatMoney(s.fees),
        Calc.FormatMoney(s.soldVendor), net)
end

local function LedgerRefresh()
    if not (ledger and ledger:IsShown()) then return end
    ledger.list = ns.LedgerEntries()
    local today = date("*t")
    today.hour, today.min, today.sec = 0, 0, 0
    ledger.lines[1]:SetText(TotalsText("Heute", time(today)))
    ledger.lines[2]:SetText(TotalsText("7 Tage", time() - 7 * 86400))
    ledger.lines[3]:SetText(TotalsText("Gesamt", nil))
    ledger.Redraw()
end

S.Register("ledger", function()
    ledger = NewWindow({
        name = "SellerProfitLedgerFrame", title = "Seller Profit - Bilanz", w = S.W, h = S.H, cols = LEDGER_COLS,
        rows = 19, top = -(S.TOP + 84), fill = LedgerFill, nav = "ledger", icon = "name",
        hint = "Verkäufe im AH erscheinen, sobald der Briefkasten mit der Abrechnung offen war.",
    })
    ledger:SetScript("OnShow", LedgerRefresh)
    return ledger
end)

function ns.ToggleLedger()
    ns.TogglePanel("ledger")
end

-- Ein geänderter Bonus ändert den Erlös: der offene Einkaufszettel wäre veraltet
ns.Listen("BONUS_UPDATED", function()
    if shop and shop:IsShown() then shop:Hide() end
end)
ns.Listen("LEDGER_UPDATED", LedgerRefresh)
ns.Listen("PRICES_UPDATED", ShopRefresh)
ns.Listen("ITEMS_UPDATED", function()
    ShopRefresh()
    LedgerRefresh()
end)
