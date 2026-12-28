-- SellerProfit - UI.lua
-- Das Fenster "Seller Profit": jedes herstellbare Rezept mit Händlererlös, Materialkosten und Gewinn -
-- einmal mit gekauften Zutaten, einmal über den günstigsten Weg (z. B. Erz kaufen und selbst verhütten).
local ADDON, ns = ...
local Calc = ns.Calc
local S = ns.Style

local W, H = S.W, S.H
local ROWS, ROW_H = 19, 20
local LIST_TOP = -(S.TOP + 82)
local STALE = 24 * 3600 -- ab diesem Alter gelten AH-Preise als veraltet

local COLS = {
    { key = "name",  x = 12,  w = 215, justify = "LEFT",  title = "Gegenstand" },
    { key = "who",   x = 232, w = 100, justify = "LEFT",  title = "Hersteller" },
    { key = "sell",  x = 337, w = 88,  justify = "RIGHT", title = "Händler" },
    { key = "costA", x = 430, w = 88,  justify = "RIGHT", title = "Kosten" },
    { key = "profA", x = 523, w = 88,  justify = "RIGHT", title = "Gewinn" },
    { key = "costB", x = 616, w = 88,  justify = "RIGHT", title = "Kosten" },
    { key = "profB", x = 709, w = 88,  justify = "RIGHT", title = "Gewinn" },
    { key = "count", x = 802, w = 60,  justify = "RIGHT", title = "Anzahl" },
    { key = "total", x = 867, w = 88,  justify = "RIGHT", title = "Gewinn" },
    { key = "note",  x = 965, w = 145, justify = "LEFT",  title = "Hinweis" },
}

local GOLD, SILVER, COPPER = "|cffffd700", "|cffc7c7cf", "|cffeda55f"
local RED, GREY, ORANGE = "|cffff5555", "|cff909090", "|cffffa040"

-- 12345 -> farbiges "1g 23s 45c"; Verluste rot
local function Money(copper)
    if copper == nil then return GREY .. "?|r" end
    local neg, g, s, c = Calc.SplitMoney(copper)
    if neg then return RED .. Calc.FormatMoney(copper) .. "|r" end
    local text = COPPER .. c .. "c|r"
    if g > 0 or s > 0 then text = SILVER .. s .. "s|r " .. text end
    if g > 0 then text = GOLD .. g .. "g|r " .. text end
    return text
end

local frame, rows, offset = nil, {}, 0
-- allRows: alle bewerteten Rezepte; known / unlearned: die des gewählten Verkaufswegs (gelernt / noch nicht
-- gelernt); results: die angezeigte Auswahl; hidden: ohne Erlös auf diesem Weg
local allRows, known, unlearned, results, hidden, total = {}, {}, {}, {}, 0, 0
local summary = { profit = 0, loss = 0, incomplete = 0, noSell = 0, missing = {}, stock = 0 }
local unlearnedProfit = 0 -- wie viele der noch nicht gelernten Rezepte Gewinn brächten
local filter = "all"
local FILTERS = { "all", "profit", "stock", "unlearned", "incomplete" }
local FILTER_TEXT = {
    all = "Zeige: alle", profit = "Zeige: nur Gewinn", stock = "Zeige: aus Bestand",
    unlearned = "Zeige: nicht gelernt", incomplete = "Zeige: unvollständig",
}
-- Verkaufsweg: "vendor" = beim Händler (sicherer Erlös), "ah" = im Auktionshaus (nur wenn es sich verkauft)
local route = "vendor"
local ROUTE_TEXT = { vendor = "Verkauf: Händler", ah = "Verkauf: AH" }
local THIN = 20 -- weniger gelistete Stück des Produkts: der AH-Preis hängt an wenigen Angeboten

-- Die Ergebnisfelder des gewählten Verkaufswegs
local function Fields()
    return Calc.ROUTES[route]
end

-- Ausbeute als Text: "2", mit Meisterkoch der Durchschnitt, z. B. "1,5"
local function YieldText(res)
    if not res.bonusPct then return tostring(res.yield) end
    return (("%.1f"):format(res.yield + res.bonusPct / 100):gsub("%.", ","))
end

---------------------------------------------------------------------------
-- Tooltip einer Zeile: die ganze Rechnung
---------------------------------------------------------------------------
local function AddParts(tip, parts, indent)
    for _, p in ipairs(parts) do
        local left = indent .. p.qty .. " x " .. ns.ItemName(p.itemID)
        if p.missing then
            local last, age = ns.LastSeenPrice(p.itemID)
            tip:AddDoubleLine(left, "kein Preis", 1, 1, 1, 1, 0.33, 0.33)
            if last then
                tip:AddLine(indent .. "  gerade nicht im AH - zuletzt " .. Calc.FormatMoney(last) .. " vor " .. ns.AgeText(age), 0.6, 0.6, 0.6)
            end
        elseif p.how == "buy" then
            local where = p.src == "vendor" and " (Händler)" or " (AH)"
            -- über mehrere Preisstufen gekauft: der Durchschnitt statt des niedrigsten Preises
            local each = "  je " .. Calc.FormatMoney(p.unit)
            if p.cost ~= p.unit * p.qty then
                each = "  im Schnitt " .. Calc.FormatMoney(math.floor(p.cost / p.qty + 0.5))
            end
            tip:AddDoubleLine(left .. where, Money(p.cost) .. GREY .. each .. "|r", 1, 1, 1, 1, 1, 1)
            if p.short then
                tip:AddLine(indent .. "  nicht genug im AH gelistet - die Kosten sind eine Untergrenze", 1, 0.63, 0.25)
            elseif not p.exact then
                tip:AddLine(indent .. "  ohne Preisstufen: gerechnet mit dem niedrigsten Preis", 0.6, 0.6, 0.6)
            end
        else
            tip:AddDoubleLine(left .. " herstellen (" .. p.crafts .. " x " .. (p.recipe.name or "?") .. ")", Money(p.cost), 0.45, 0.9, 0.55, 1, 1, 1)
            if p.buyCost then
                tip:AddLine(indent .. "  statt kaufen für " .. Calc.FormatMoney(p.buyCost), 0.6, 0.6, 0.6)
            end
            if p.surplus and p.surplus > 0 then
                tip:AddLine(indent .. "  " .. p.surplus .. " bleiben übrig", 0.6, 0.6, 0.6)
            end
            AddParts(tip, p.parts, indent .. "    ")
        end
    end
end

local function ShowTip(row)
    local res = row.res
    if not res then return end
    local r = res.recipe
    local tip = GameTooltip
    tip:SetOwner(row, "ANCHOR_RIGHT")
    tip:AddLine(r.name or "?", 1, 0.82, 0)
    if r.unlearned then
        tip:AddLine((r.prof or "?") .. " - noch nicht gelernt", 1, 0.63, 0.25)
        if r.learners and #r.learners > 0 then
            tip:AddLine("Den Beruf hat: " .. table.concat(r.learners, ", "), 0.7, 0.7, 0.7, true)
        end
        if r.source then tip:AddLine("Woher: " .. r.source, 0.7, 0.7, 0.7, true) end
    else
        tip:AddLine((r.prof or "?") .. " - " .. table.concat(r.crafters or {}, ", "), 0.7, 0.7, 0.7)
    end
    if res.bonusPct then
        tip:AddLine(("Meisterkoch eingerechnet: %d %% Chance auf ein zusätzliches Stück. Erlös und Gewinn sind "
            .. "Durchschnittswerte über viele Herstellungen."):format(res.bonusPct), 0.45, 0.9, 0.55, true)
    end
    if res.revenue then
        tip:AddDoubleLine((res.bonusPct and "Händlererlös im Schnitt (" or "Händlererlös (") .. YieldText(res)
            .. " x " .. Calc.FormatMoney(res.sellUnit) .. ")", Money(res.revenue), 1, 1, 1, 1, 1, 1)
        if res.bonusPct then
            tip:AddLine("  ohne Bonus: " .. Calc.FormatMoney(res.revenueBase), 0.6, 0.6, 0.6)
        end
    elseif res.unsellable then
        tip:AddLine("Kein Händler kauft diesen Gegenstand.", 0.7, 0.7, 0.7)
    else
        tip:AddLine("Händlerpreis noch nicht geladen", 1, 0.33, 0.33)
    end
    if res.ahUnit then
        tip:AddDoubleLine(("AH-Erlös%s nach 5 %% Gebühr (%s x %s, %s gelistet)"):format(
            res.bonusPct and " im Schnitt" or "", YieldText(res), Calc.FormatMoney(res.ahUnit),
            tostring(res.ahListed or "?")), Money(res.ahRevenue), 1, 1, 1, 1, 1, 1)
        if res.bonusPct then
            tip:AddLine("  ohne Bonus: " .. Calc.FormatMoney(res.ahRevenueBase), 0.6, 0.6, 0.6)
        end
    else
        tip:AddLine("Im Auktionshaus gerade nicht gelistet.", 0.7, 0.7, 0.7)
    end
    if r.odd then
        tip:AddLine("Eine Pflichtzutat ist kein Gegenstand - die Kosten sind unbekannt.", 1, 0.33, 0.33, true)
    end

    tip:AddLine(" ")
    tip:AddDoubleLine("1) Alle Zutaten kaufen", res.buy.cost and Money(res.buy.cost) or (RED .. "unvollständig|r"), 1, 0.82, 0, 1, 1, 1)
    AddParts(tip, res.buy.parts, "  ")
    if res.profitBuy then tip:AddDoubleLine("  Gewinn beim Händler", Money(res.profitBuy), 1, 1, 1, 1, 1, 1) end
    if res.ahProfitBuy then tip:AddDoubleLine("  Gewinn im AH", Money(res.ahProfitBuy), 1, 1, 1, 1, 1, 1) end

    tip:AddLine(" ")
    tip:AddDoubleLine("2) Günstigster Weg", res.best.cost and Money(res.best.cost) or (RED .. "unvollständig|r"), 1, 0.82, 0, 1, 1, 1)
    AddParts(tip, res.best.parts, "  ")
    if res.profitBest then
        tip:AddDoubleLine("  Gewinn beim Händler", Money(res.profitBest), 1, 1, 1, 1, 1, 1)
        if res.roiBest then
            tip:AddLine(("  %.2f Gewinn pro eingesetztem Gold"):format(res.roiBest), 0.7, 0.7, 0.7)
        end
    end
    if res.ahProfitBest then
        tip:AddDoubleLine("  Gewinn im AH", Money(res.ahProfitBest), 1, 1, 1, 1, 1, 1)
        tip:AddLine("  Der AH-Gewinn gilt nur, wenn es sich zum niedrigsten gelisteten Preis verkauft.", 1, 0.63, 0.25, true)
        if res.ahListed and res.ahListed < THIN then
            tip:AddLine("  Nur wenige Angebote: der Preis ist unsicher.", 1, 0.63, 0.25, true)
        end
    end

    if res.batch then
        local b = res.batch
        tip:AddLine(" ")
        tip:AddDoubleLine(("Lohnt sich für %d Herstellungen"):format(b.crafts), Money(b.profit), 1, 0.82, 0, 1, 1, 1)
        tip:AddLine("  Einsatz dafür: " .. Calc.FormatMoney(b.cost), 0.7, 0.7, 0.7)
        if b.limit == "price" then
            tip:AddLine("  Danach ist das günstige Material aufgekauft und jede weitere Herstellung bringt Verlust.", 0.7, 0.7, 0.7, true)
        elseif b.limit == "stock" then
            tip:AddLine("  Für mehr ist nicht genug Material gelistet.", 0.7, 0.7, 0.7, true)
        else
            tip:AddLine("  Es lohnt sich für mindestens so viele (weiter wurde nicht gerechnet).", 0.7, 0.7, 0.7, true)
        end
        tip:AddLine("  Jedes Rezept ist für sich gerechnet - zwei Rezepte können dasselbe günstige Material brauchen.", 0.6, 0.6, 0.6, true)
    elseif res.profitBest and res.profitBest > 0 and res.best.inexact then
        tip:AddLine(" ")
        tip:AddLine("Ohne Preisstufen: der Gewinn gilt sicher nur für das günstigste Angebot. Nach einem neuen Scan steht hier, für wie viele Herstellungen es sich lohnt.", 1, 0.63, 0.25, true)
    end

    -- Was sich aus dem eigenen Bestand machen lässt - und ob das Material im AH mehr brächte
    local stock = res.stock
    if stock then
        tip:AddLine(" ")
        tip:AddLine(("Aus deinem Bestand: %d x ohne Zukauf"):format(stock.crafts), 1, 0.82, 0)
        for _, u in ipairs(stock.used) do
            local owners = {}
            for _, o in ipairs(ns.OwnedBy(u.itemID)) do owners[#owners + 1] = o.name .. " " .. o.qty end
            tip:AddLine(("  verbraucht %d x %s (%s)"):format(u.qty, ns.ItemName(u.itemID), table.concat(owners, ", ")), 0.8, 0.8, 0.8, true)
        end
        -- drei Möglichkeiten für dieses Material, die einträglichste wird genannt
        tip:AddDoubleLine("  Material roh im AH verkaufen (nach 5 % Gebühr)", Money(stock.material), 0.8, 0.8, 0.8, 1, 1, 1)
        local best, verdict = stock.material, "Am meisten bringt: das Material roh im AH verkaufen."
        if stock.revenue then
            tip:AddDoubleLine("  herstellen, beim Händler verkaufen", Money(stock.revenue), 0.8, 0.8, 0.8, 1, 1, 1)
            if stock.revenue > best then
                best, verdict = stock.revenue, "Am meisten bringt: herstellen und beim Händler verkaufen."
            end
        end
        if stock.ahRevenue then
            tip:AddDoubleLine("  herstellen, im AH verkaufen (nach 5 % Gebühr)", Money(stock.ahRevenue), 0.8, 0.8, 0.8, 1, 1, 1)
            if stock.ahRevenue > best then
                verdict = "Am meisten bringt: herstellen und im AH verkaufen - wenn es sich verkauft."
            end
        end
        tip:AddLine("  " .. verdict, 0.45, 0.9, 0.55, true)
        if stock.unpriced > 0 then
            tip:AddLine("  Für einen Teil des Materials gibt es keinen AH-Preis - sein Wert fehlt in der Rechnung.", 0.6, 0.6, 0.6, true)
        end
        tip:AddLine("  AH-Werte: niedrigster gelisteter Preis; ob es sich dort verkauft, ist nicht bekannt.", 0.6, 0.6, 0.6, true)
    end

    if res.profitBuy then
        tip:AddLine(" ")
        tip:AddLine("Höchster Einkaufspreis ohne Verlust (je Stück):", 1, 0.82, 0)
        for _, p in ipairs(res.buy.parts) do
            if p.maxUnit then
                tip:AddDoubleLine("  " .. ns.ItemName(p.itemID), p.maxUnit > 0 and Money(p.maxUnit) or (RED .. "keiner|r"), 1, 1, 1, 1, 1, 1)
            end
        end
    end
    if res.best.maxAge and res.best.maxAge > STALE then
        tip:AddLine(" ")
        tip:AddLine("AH-Preise sind " .. ns.AgeText(res.best.maxAge) .. " alt - bitte neu scannen.", 1, 0.63, 0.25, true)
    end
    tip:AddLine(" ")
    tip:AddLine("Klick: Einkaufszettel für dieses Rezept", 1, 0.82, 0)
    tip:Show()
end

---------------------------------------------------------------------------
-- Zeilen
---------------------------------------------------------------------------
local function Note(res)
    if route == "vendor" and res.sellUnknown then return GREY .. "Händlerpreis lädt|r" end
    if res.recipe.odd then return RED .. "Zutat unbekannt|r" end
    if not res.best.cost then
        return RED .. "fehlt: " .. ns.ItemName(res.best.missing[1]) .. "|r"
    end
    local text
    if res.best.crafted then
        text = "|cff73e68cherstellen: " .. ns.ItemName(res.best.crafted[1]) .. "|r"
    else
        text = "kaufen"
    end
    if res.best.short then text = ORANGE .. "! Menge|r " .. text end
    if res.best.maxAge and res.best.maxAge > STALE then text = ORANGE .. "! alt|r " .. text end
    if route == "ah" and res.ahListed and res.ahListed < THIN then text = ORANGE .. "! wenige|r " .. text end
    return text
end

-- Hinweis in der Ansicht "aus Bestand": wie oft herstellbar und was es gegenüber dem AH-Verkauf bringt
local function StockNote(res)
    local stock = res.stock
    -- Vorteil des Herstellens gegenüber dem Rohverkauf des Materials, auf dem gewählten Verkaufsweg
    local adv = stock.advantage
    if route == "ah" then adv = stock.ahAdvantage end
    if not adv then return GREY .. stock.crafts .. " x|r" end
    if adv > 0 then
        return ("|cff73e68c%d x, +%s|r"):format(stock.crafts, Calc.FormatMoney(adv))
    end
    return ORANGE .. stock.crafts .. " x, roh besser|r"
end

local function FillRow(row, res)
    row.res = res
    if not res then
        row:Hide()
        return
    end
    local r = res.recipe
    local out = ns.ItemName(r.out)
    S.SetItemIcon(row.icon, r.out)
    -- mit Meisterkoch steht die durchschnittliche Ausbeute davor ("1,5 x")
    row.cells.name:SetText((res.yield > 1 or res.bonusPct) and (YieldText(res) .. " x " .. out) or out)
    -- wer es herstellt; bei noch nicht gelernten Rezepten, wer den Beruf hat
    local names = r.unlearned and r.learners or r.crafters
    local who = names and names[1] or "?"
    if names and #names > 1 then who = who .. " +" .. (#names - 1) end
    row.cells.who:SetText(r.unlearned and (GREY .. who .. "|r") or who)
    local f = Fields()
    row.cells.sell:SetText(res[f.revenue] and Money(res[f.revenue]) or (GREY .. "?|r"))
    row.cells.costA:SetText(res.buy.cost and Money(res.buy.cost) or (GREY .. "-|r"))
    row.cells.profA:SetText(res[f.profitBuy] and Money(res[f.profitBuy]) or (GREY .. "-|r"))
    row.cells.costB:SetText(res.best.cost and Money(res.best.cost) or (GREY .. "-|r"))
    row.cells.profB:SetText(res[f.profitBest] and Money(res[f.profitBest]) or (GREY .. "-|r"))
    if route == "ah" then
        -- im AH: wie viele Stück des Produkts gelistet sind und zu welchem niedrigsten Preis
        row.cells.count:SetText(res.ahListed and tostring(res.ahListed) or (GREY .. "?|r"))
        row.cells.total:SetText(res.ahUnit and Money(res.ahUnit) or (GREY .. "-|r"))
    -- für wie viele Herstellungen es sich lohnt und der Gewinn dafür ("?": ohne Preisstufen nicht bekannt)
    elseif res.batch then
        row.cells.count:SetText(res.batch.crafts .. (res.batch.limit == "cap" and "+" or "") .. " x")
        row.cells.total:SetText(Money(res.batch.profit))
    elseif res.profitBest and res.profitBest > 0 then
        row.cells.count:SetText(ORANGE .. "?|r")
        row.cells.total:SetText(GREY .. "?|r")
    else
        row.cells.count:SetText(GREY .. "-|r")
        row.cells.total:SetText(GREY .. "-|r")
    end
    row.cells.note:SetText((filter == "stock" and res.stock) and StockNote(res) or Note(res))
    row:Show()
end

local function Text(parent, font, col, y)
    local fs = parent:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", col.x, y)
    fs:SetWidth(col.w)
    fs:SetJustifyH(col.justify)
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    return fs
end

-- (auch das Farm-Fenster benutzt diese beiden)
ns.MoneyText = Money
ns.MakeText = Text

local function StatusText()
    local parts = {}
    if total == 0 then
        return "Noch keine Rezepte erfasst: öffne bei jedem Charakter jedes Berufsfenster einmal (auch Verhüttung)."
    end
    parts[#parts + 1] = ("%d Rezepte: |cff73e68c%d mit Gewinn|r, %d ohne Gewinn, %s%d unvollständig|r"):format(
        #known, summary.profit, summary.loss, summary.incomplete > 0 and ORANGE or "|cffffffff", summary.incomplete)
    if #unlearned > 0 then
        parts[#parts + 1] = ("%d nicht gelernt (%d mit Gewinn)"):format(#unlearned, unlearnedProfit)
    end
    if summary.stock > 0 then parts[#parts + 1] = ("%d aus Bestand"):format(summary.stock) end
    if hidden > 0 then
        parts[#parts + 1] = (route == "ah" and "%d nicht im AH" or "%d ohne Händlerwert"):format(hidden)
    end
    return table.concat(parts, "   |   ")
end

-- Wie alt die Preise sind und welche Vermächtnis-Boni eingerechnet sind (Anfang der zweiten Zeile)
local function PriceText()
    local parts = {}
    local m = ns.Market(false)
    if ns.IsScanning() then
        parts[#parts + 1] = "AH-Scan läuft: " .. (ns.ScanProgress() or "")
    elseif m and m.lastScan then
        local age = time() - m.lastScan
        local text = ("Preise von vor %s"):format(ns.AgeText(age))
        if age > STALE then text = ORANGE .. text .. " - veraltet|r" end
        parts[#parts + 1] = text
    else
        parts[#parts + 1] = RED .. "noch kein AH-Scan für " .. ns.MarketKey() .. "|r"
    end
    local bonus = ns.BonusSummary()
    if bonus then parts[#parts + 1] = "|cff73e68c" .. bonus .. "|r" end
    return table.concat(parts, "   |   ")
end

-- Rest der zweiten Zeile: der Vorbehalt beim AH-Verkauf, sonst woran die unvollständigen Rezepte hängen
local function MissingText()
    if route == "ah" then
        return ORANGE .. "AH-Verkauf: niedrigster gelisteter Preis nach 5 % Gebühr - Gewinn nur, wenn es sich "
            .. "zu diesem Preis verkauft.|r"
    end
    if summary.incomplete == 0 then return "" end
    local parts = {}
    for i = 1, math.min(4, #summary.missing) do
        local m = summary.missing[i]
        parts[#parts + 1] = ("%s (%d)"):format(ns.ItemName(m.itemID), m.count)
    end
    local text = ""
    if #parts > 0 then
        text = "Kein Preis für: " .. table.concat(parts, ", ")
        if #summary.missing > 4 then text = text .. (" und %d weitere"):format(#summary.missing - 4) end
    end
    if summary.noSell > 0 then
        text = text .. (text ~= "" and "   |   " or "") .. ("Händlerpreis lädt noch: %d"):format(summary.noSell)
    end
    return GREY .. text .. "|r"
end

local function Draw()
    if not frame or not frame:IsShown() then return end
    local maxOffset = math.max(0, #results - ROWS)
    if offset > maxOffset then offset = maxOffset end
    if offset < 0 then offset = 0 end
    for i = 1, ROWS do FillRow(rows[i], results[offset + i]) end
    frame.status:SetText(StatusText())
    local info, missing = PriceText(), total > 0 and MissingText() or ""
    frame.missing:SetText(missing ~= "" and (info .. "   |   " .. missing) or info)
    frame.filter:SetText(FILTER_TEXT[filter])
    frame.route:SetText(ROUTE_TEXT[route])
    -- die Spaltenköpfe, die vom Verkaufsweg abhängen
    frame.heads.sell:SetText(route == "ah" and "AH-Erlös" or "Händler")
    frame.heads.count:SetText(route == "ah" and "gelistet" or "Anzahl")
    frame.heads.total:SetText(route == "ah" and "ab Preis" or "Gewinn")
    frame.groupC:SetText(route == "ah" and "Im AH" or "Lohnt sich für")
    if #results > 0 then
        frame.range:SetText(("%d-%d von %d"):format(offset + 1, math.min(offset + ROWS, #results), #results))
    else
        frame.range:SetText("")
    end
    frame.scan:SetOn(ns.ahOpen and not ns.IsScanning())
    frame.scan:SetText(ns.IsScanning() and "Scan läuft..." or "AH scannen")
end

-- Aus allen bewerteten Rezepten die Ansicht für den gewählten Verkaufsweg und die gewählte Auswahl bilden
local function ApplyView()
    local key = Fields().profitBest
    known, unlearned, hidden = Calc.Split(allRows, route)
    Calc.Sort(known, key)
    Calc.Sort(unlearned, key)
    summary = Calc.Summarize(known, key)
    unlearnedProfit = Calc.Summarize(unlearned, key).profit
    if filter == "unlearned" then
        results = unlearned
    else
        results = Calc.Filter(known, filter, key)
    end
    Draw()
end

local function Rebuild()
    if not frame or not frame:IsShown() then return end
    allRows, total = ns.BuildResults()
    ApplyView()
end

-- Mehrere Änderungen kurz hintereinander (nachgeladene Gegenstände) ergeben eine Neuberechnung
local queued = false
local function RequestRebuild()
    if queued or not frame or not frame:IsShown() then return end
    queued = true
    C_Timer.After(0.2, function()
        queued = false
        Rebuild()
    end)
end

---------------------------------------------------------------------------
-- Fenster
---------------------------------------------------------------------------
local function Build()
    frame = S.Window({ name = "SellerProfitFrame", title = "Seller Profit", w = W, h = H, nav = "recipes" })

    -- Knöpfe in der Kopfzeile, von rechts nach links
    frame.scan = S.Button(frame, "AH scannen", 120, 20, function() ns.StartScan() end)
    frame.scan:SetPoint("TOPRIGHT", frame.close, "TOPLEFT", -8, 0)

    -- Auswahl: alle Rezepte, nur die mit Gewinn, nur die unvollständigen
    frame.filter = S.Button(frame, FILTER_TEXT[filter], 160, 20, function()
        for i, key in ipairs(FILTERS) do
            if key == filter then
                filter = FILTERS[i % #FILTERS + 1]
                break
            end
        end
        offset = 0
        ApplyView()
    end)
    frame.filter:SetPoint("TOPRIGHT", frame.scan, "TOPLEFT", -8, 0)

    -- Verkaufsweg umschalten: beim Händler (sicher) oder im Auktionshaus (nur wenn es sich verkauft)
    frame.route = S.Button(frame, ROUTE_TEXT[route], 140, 20, function()
        route = route == "vendor" and "ah" or "vendor"
        offset = 0
        ApplyView()
    end)
    frame.route:SetPoint("TOPRIGHT", frame.filter, "TOPLEFT", -8, 0)

    frame.status = S.TextLine(frame, -(S.TOP + 8))
    frame.missing = S.TextLine(frame, -(S.TOP + 26))

    -- Spaltenköpfe: zwei Gruppen ("alles kaufen" / "günstigster Weg") über je Kosten und Gewinn
    local groupY, headY = -(S.TOP + 48), -(S.TOP + 64)
    local groupA = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    groupA:SetPoint("TOPLEFT", COLS[4].x, groupY)
    groupA:SetWidth(COLS[5].x + COLS[5].w - COLS[4].x)
    groupA:SetJustifyH("RIGHT")
    groupA:SetText("Zutaten kaufen")
    local groupB = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    groupB:SetPoint("TOPLEFT", COLS[6].x, groupY)
    groupB:SetWidth(COLS[7].x + COLS[7].w - COLS[6].x)
    groupB:SetJustifyH("RIGHT")
    groupB:SetText("Günstigster Weg")
    local groupC = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    groupC:SetPoint("TOPLEFT", COLS[8].x, groupY)
    groupC:SetWidth(COLS[9].x + COLS[9].w - COLS[8].x)
    groupC:SetJustifyH("RIGHT")
    groupC:SetText("Lohnt sich für")
    frame.groupC = groupC
    frame.heads = {}
    for _, col in ipairs(COLS) do
        local head = Text(frame, "GameFontNormal", col, headY)
        head:SetText(col.title)
        frame.heads[col.key] = head
    end
    S.Rule(frame, LIST_TOP + 3)

    for i = 1, ROWS do
        local row = S.Row(frame, i, W - 16, ROW_H)
        row:SetPoint("TOPLEFT", 8, LIST_TOP - (i - 1) * ROW_H)
        row.cells = {}
        for _, col in ipairs(COLS) do
            row.cells[col.key] = Text(row, "GameFontHighlight", { x = col.x - 8, w = col.w, justify = col.justify }, -4)
        end
        S.RowIcon(row, row.cells.name, COLS[1].x - 8, COLS[1].w)
        row:SetScript("OnEnter", ShowTip)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        -- Klick: der Einkaufszettel für dieses Rezept auf dem gewählten Verkaufsweg.
        -- Ein Fehler dabei wird im Chat gemeldet, damit er auch ohne Fehleranzeige des Spiels sichtbar ist.
        row:RegisterForClicks("LeftButtonUp")
        row:SetScript("OnClick", function(self)
            if not self.res then return end
            local ok, err = pcall(ns.OpenShopping, self.res, route)
            if not ok then ns.Print("Der Einkaufszettel ließ sich nicht öffnen: " .. tostring(err)) end
        end)
        rows[i] = row
    end

    frame.range = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.range:SetPoint("BOTTOMRIGHT", -12, 10)
    local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    hint:SetPoint("BOTTOMLEFT", 12, 10)
    hint:SetText("|cffffd100Klick auf eine Zeile: Einkaufszettel|r" .. GREY
        .. "   |   Maus auf eine Zeile: die ganze Rechnung   |   Mausrad: blättern|r")

    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta)
        offset = offset - delta * 3
        Draw()
    end)
    frame:SetScript("OnShow", Rebuild)
    return frame
end

S.Register("recipes", Build)

function ns.ToggleWindow()
    ns.TogglePanel("recipes")
end

for _, message in ipairs({ "RECIPES_UPDATED", "PRICES_UPDATED", "ITEMS_UPDATED", "INVENTORY_UPDATED", "BONUS_UPDATED" }) do
    ns.Listen(message, RequestRebuild)
end
ns.Listen("SCAN_STATE", Draw)

---------------------------------------------------------------------------
-- Ein Knopf am Auktionshaus, der das Fenster öffnet
---------------------------------------------------------------------------
local ahButton
ns.On("AUCTION_HOUSE_SHOW", function()
    if ahButton or not AuctionHouseFrame then return end
    ahButton = CreateFrame("Button", nil, AuctionHouseFrame, "UIPanelButtonTemplate")
    ahButton:SetSize(110, 22)
    ahButton:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", -30, 2)
    ahButton:SetText("Seller Profit")
    ahButton:SetScript("OnClick", function() ns.ToggleWindow() end)
end)
