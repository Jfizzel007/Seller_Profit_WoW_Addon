-- Ein erfundener Spieltag. Daraus entstehen die Bilder in docs/bilder und der Spielstand in beispiel/.
-- Aufruf aus dem Projektordner:
--   luajit tests/beispiel.lua bilder > fenster.html                    die Fenster des Addons als HTML-Seite
--   luajit tests/beispiel.lua spielstand > beispiel/SellerProfit.lua   die Datei, die das Spiel speichern würde
--   luajit tests/beispiel.lua ergebnis > beispiel/ergebnis.txt         was das Addon dafür ausrechnet
-- Es laufen die echten Addon-Dateien gegen die nachgebildete Spielwelt (tests/spielwelt.lua). Gegenstände und Rezepte
-- gibt es im Spiel; Preise, Mengen, Charaktere und der Realm sind erfunden. In den Bildern stehen farbige Kacheln statt
-- der Spielsymbole, und die Schrift ist eine andere als im Spiel.
local hier = arg and arg[0] and arg[0]:match("^(.*)[/\\][^/\\]*$") or "."
local welt = dofile(hier .. "/spielwelt.lua")

---------------------------------------------------------------------------
-- Beispieldaten
---------------------------------------------------------------------------
-- { itemID, Name, Händler-Verkaufspreis, AH-Preis, gelistete Menge }; ohne AH-Preis: nicht gelistet
local waren = {
    { 2770, "Kupfererz", 5, 92, 2140 }, { 2840, "Kupferbarren", 10, 131, 860 }, { 2771, "Zinnerz", 25, 74, 640 },
    { 3576, "Zinnbarren", 35, 121, 210 }, { 2841, "Bronzebarren", 50, 98, 430 }, { 2772, "Eisenerz", 150, 162, 318 },
    { 3575, "Eisenbarren", 200, 214, 540 }, { 3857, "Kohle", 125 }, { 3859, "Stahlbarren", 60, 612, 94 },
    { 7911, "Echtsilbererz", 500, 980, 36 }, { 6037, "Echtsilberbarren", 1250, 1560, 22 },
    { 5637, "Großer Fangzahn", 100, 121, 75 }, { 5635, "Scharfe Klaue", 30, 44, 160 },
    { 7915, "Barbarischer Eisenhelm", 3337, 5200, 6 }, { 7071, "Eiserne Gürtelschnalle", 100, 260, 41 },
    { 2836, "Grober Stein", 3, 8, 900 }, { 2863, "Grober Wetzstein", 10, 24, 120 },
    { 2319, "Mittleres Leder", 50, 58, 1320 }, { 4234, "Schweres Leder", 150, 236, 610 }, { 2321, "Feiner Faden", 25 },
    { 2320, "Grober Faden", 2 }, { 4340, "Grauer Farbstoff", 87 }, { 4461, "Raptorbalg", 125, 148, 88 },
    { 4455, "Raptorbalgharnisch", 3096, 4150, 9 }, { 5961, "Dunkle Lederhose", 1089, 1490, 12 },
    { 4247, "Lederhandschuhe des Hügelwächters", 1049, 1890, 5 }, { 2317, "Dunkle Ledertunika", 689, 940, 17 },
    { 2313, "Mittleres Rüstungsset", 200, 395, 64 }, { 2589, "Leinenstoff", 13, 17, 3800 },
    { 2996, "Leinenstoffballen", 40, 46, 720 }, { 4238, "Leinentasche", 200, 520, 33 },
    { 2576, "Weißes Leinenhemd", 75, 210, 8 }, { 2324, "Bleiche", 6 },
    { 2692, "Scharfe Gewürze", 10 }, { 2678, "Milde Gewürze", 2 }, { 4536, "Glänzender roter Apfel", 1 },
    { 12203, "Rotes Wolfsfleisch", 87, 172, 240 }, { 13851, "Scharfe Wolfrippchen", 312, 460, 58 },
    { 5470, "Donnerechsenschwanz", 35, 88, 130 }, { 5479, "Knuspriger Donnerechsenschwanz", 125, 190, 44 },
    { 3173, "Bärenfleisch", 15, 31, 260 }, { 3172, "Ebergedärme", 12, 14, 190 }, { 3174, "Spinnensekret", 16, 22, 85 },
    { 3220, "Blutwurst", 40, 75, 51 }, { 8959, "Roher Rückenflossenheilbutt", 160, 214, 73 },
    { 8957, "Rückenflossenheilbutt", 200, 385, 29 }, { 6291, "Roher glänzender Kleinfisch", 1, 12, 410 },
    { 6290, "Glänzender Kleinfisch", 1, 38, 96 }, { 6358, "Öliges Schwarzmaul", 4, 128, 145 },
}
local berufe = {
    Alrik = {
        { id = 186, name = "Bergbau", rezepte = {
            { id = 2657, name = "Kupfer verhütten", out = 2840, zutaten = { { 2770, 1 } } },
            { id = 3304, name = "Zinn verhütten", out = 3576, zutaten = { { 2771, 1 } } },
            { id = 2659, name = "Bronze verhütten", out = 2841, min = 2, zutaten = { { 2840, 1 }, { 3576, 1 } } },
            { id = 3307, name = "Eisen verhütten", out = 3575, zutaten = { { 2772, 1 } } },
            { id = 3569, name = "Stahl verhütten", out = 3859, zutaten = { { 3575, 1 }, { 3857, 1 } } },
            { id = 10098, name = "Echtsilber verhütten", out = 6037, zutaten = { { 7911, 1 } } } } },
        { id = 164, name = "Schmiedekunst", rezepte = {
            { id = 9814, name = "Barbarischer Eisenhelm", out = 7915, zutaten = { { 3575, 10 }, { 5637, 2 }, { 5635, 2 } } },
            { id = 8768, name = "Eiserne Gürtelschnalle", out = 7071, min = 2, zutaten = { { 3575, 1 } } },
            { id = 2665, name = "Grober Wetzstein", out = 2863, zutaten = { { 2836, 1 } } } } },
        { id = 185, name = "Kochkunst", rezepte = {
            { id = 15856, name = "Scharfe Wolfrippchen", out = 13851, zutaten = { { 12203, 1 }, { 2692, 1 } } },
            { id = 6418, name = "Knuspriger Donnerechsenschwanz", out = 5479, min = 2, zutaten = { { 5470, 1 }, { 2692, 1 } } },
            { id = 3371, name = "Blutwurst", out = 3220, min = 2, zutaten = { { 3173, 1 }, { 3172, 1 }, { 3174, 1 } } },
            { id = 7751, name = "Glänzender Kleinfisch", out = 6290, zutaten = { { 6291, 1 } } },
            { id = 1247741, name = "Rückenflossenheilbutt", out = 8957, gelernt = false, zutaten = { { 8959, 1 } } } } },
    },
    Brenna = {
        { id = 165, name = "Lederverarbeitung", rezepte = {
            { id = 4096, name = "Raptorbalgharnisch", out = 4455, zutaten = { { 4461, 6 }, { 4234, 4 }, { 2321, 2 } } },
            { id = 7135, name = "Dunkle Lederhose", out = 5961, zutaten = { { 2319, 12 }, { 4340, 1 }, { 2321, 1 } } },
            { id = 3764, name = "Lederhandschuhe des Hügelwächters", out = 4247, zutaten = { { 2319, 14 }, { 2321, 4 } } },
            { id = 2169, name = "Dunkle Ledertunika", out = 2317, zutaten = { { 2319, 6 }, { 2321, 1 }, { 4340, 1 } } },
            { id = 2165, name = "Mittleres Rüstungsset", out = 2313, zutaten = { { 2319, 4 }, { 2320, 1 } } } } },
        { id = 197, name = "Schneiderei", rezepte = {
            { id = 2963, name = "Leinenstoffballen", out = 2996, zutaten = { { 2589, 2 } } },
            { id = 3755, name = "Leinentasche", out = 4238, zutaten = { { 2996, 3 }, { 2320, 3 } } },
            { id = 2393, name = "Weißes Leinenhemd", out = 2576, zutaten = { { 2996, 1 }, { 2320, 1 }, { 2324, 1 } } } } },
    },
}
local haendlerpreise = { [2321] = 100, [2320] = 10, [4340] = 350, [2324] = 25, [3857] = 500, [2692] = 40, [2678] = 10, [4536] = 25 }
local verkauf, ahSeite, mengen = {}, {}, {}
for _, w in ipairs(waren) do
    local id, preis, menge = w[1], w[4], w[5]
    welt.gegenstaende[id], verkauf[id], mengen[id] = { w[2], w[3] }, w[3], menge
    if preis then
        ahSeite[#ahSeite + 1] = welt.Eintrag(id, preis, menge)
        local a, b = math.ceil(menge * 0.3), math.ceil(menge * 0.4)
        welt.ahAngebote[id] = { { preis, a }, { math.ceil(preis * 1.05), b }, { math.ceil(preis * 1.4), math.max(1, menge - a - b) } }
    end
end

---------------------------------------------------------------------------
-- Ein Spieltag
---------------------------------------------------------------------------
local ns = welt.LadeAddon(hier .. "/../addon/SellerProfit/")
welt.realm, welt.geld = "Beispielrealm", 4000000
local erster = true
for nr, name in ipairs({ "Brenna", "Alrik" }) do
    welt.guid, welt.name = "Player-1-0000000" .. nr, name
    if erster then welt.Melde("ADDON_LOADED", "SellerProfit") end
    erster = false
    welt.Melde("PLAYER_LOGIN")
    for _, beruf in ipairs(berufe[name]) do
        welt.beruf = beruf
        welt.Melde("TRADE_SKILL_SHOW")
        welt.Warte(2)
    end
    welt.taschen = nr == 1 and { { 2319, 64 }, { 2589, 120 }, { 4461, 6 }, { 4234, 5 } } or { { 3575, 23 }, { 5637, 4 }, { 5635, 5 }, { 2770, 38 } }
    welt.Melde("BAG_UPDATE_DELAYED")
    welt.Warte(2)
end
for id, preis in pairs(haendlerpreise) do
    welt.haendler[#welt.haendler + 1] = { id = id, info = { price = preis, stackCount = 1, numAvailable = -1 } }
end
welt.Melde("MERCHANT_SHOW")
welt.Warte(2)
welt.Melde("MERCHANT_CLOSED")

welt.Melde("AUCTION_HOUSE_SHOW")
welt.ahSeite = ahSeite
ns.StartScan()
welt.Warte(1)
welt.Melde("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
welt.BeantworteEinzelsuchen()

-- Käufe im AH und Abrechnungen aus der Post
local function Kaufe(id, menge, preis)
    C_AuctionHouse.StartCommoditiesPurchase(id, menge)
    welt.Melde("COMMODITY_PRICE_UPDATED", preis, preis * menge)
    C_AuctionHouse.ConfirmCommoditiesPurchase(id, menge)
    welt.Melde("COMMODITY_PURCHASE_SUCCEEDED")
    welt.Warte(400)
end
Kaufe(3575, 60, 212)
Kaufe(5637, 12, 121)
Kaufe(2319, 84, 58)
MailFrame:Show()
for _, v in ipairs({ { "Leinentasche", 1, 510 }, { "Mittleres Rüstungsset", 4, 1560 }, { "Scharfe Wolfrippchen", 10, 4500 }, { "Kupferbarren", 40, 5160 } }) do
    welt.post[#welt.post + 1] = { art = "seller", name = v[1], menge = v[2], betrag = v[3], gebuehr = math.floor(v[3] * 0.05), tage = 30 }
end
welt.Melde("MAIL_INBOX_UPDATE")
welt.Warte(2)
MailFrame:Hide()
-- sechs Eisenhelme beim Händler verkauft
welt.taschen = { { 7915, 6 } }
welt.Melde("BAG_UPDATE_DELAYED")
welt.Warte(2)
welt.Melde("MERCHANT_SHOW")
welt.Warte(2)
welt.taschen, welt.geld = { { 3575, 23 }, { 5637, 4 }, { 5635, 5 }, { 2770, 38 } }, welt.geld + 6 * 3337
welt.Melde("BAG_UPDATE_DELAYED")
welt.Warte(2)
welt.Melde("MERCHANT_CLOSED")

-- Angeln an zwei Orten
local zufall = 7
local function Wurf(n) zufall = (zufall * 1103 + 12345) % 65536 return zufall % n end
for _, ort in ipairs({ { "Brachland", "Die Oase", 46 }, { "Durotar", "Küste", 34 } }) do
    welt.gebiet, welt.untergebiet = ort[1], ort[2]
    for _ = 1, ort[3] do
        local w = Wurf(100)
        welt.Fange({ { w < 62 and 6291 or w < 88 and 6358 or 8959, 1 } }, 17 + Wurf(8))
        welt.Warte(3)
    end
end

SlashCmdList["SELLERPROFIT"]("koch 2")
SlashCmdList["SELLERPROFIT"]("")
assert(#welt.fehler == 0, welt.fehler[1])

---------------------------------------------------------------------------
-- Spielstand: so schreibt das Spiel gespeicherte Daten auf die Festplatte (hier mit fester Reihenfolge)
---------------------------------------------------------------------------
local function Lua(wert, tiefe)
    if type(wert) ~= "table" then return type(wert) == "string" and ("%q"):format(wert) or tostring(wert) end
    local schluessel, zeilen = {}, {}
    for k in pairs(wert) do schluessel[#schluessel + 1] = k end
    table.sort(schluessel, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == "number"
    end)
    local ein = ("\t"):rep(tiefe)
    for _, k in ipairs(schluessel) do
        zeilen[#zeilen + 1] = ("%s\t[%s] = %s,\n"):format(ein, Lua(k, 0), Lua(wert[k], tiefe + 1))
    end
    return "{\n" .. table.concat(zeilen) .. ein .. "}"
end
if arg[1] == "spielstand" then
    welt.zeige("\nSellerProfitDB = " .. Lua(SellerProfitDB, 0))
    os.exit(0)
end
-- Was das Addon für diesen Spielstand ausrechnet: Gegenstand;Gewinn;Anzahl;Gesamtgewinn (in Kupfer), höchster Gewinn zuerst.
-- tests/test_beispiel.py vergleicht das mit der Rechnung in Python.
if arg[1] == "ergebnis" then
    local rows = ns.BuildResults()
    ns.Calc.Sort(rows, "profitBest")
    for _, r in ipairs(rows) do
        if r.batch and not r.recipe.unlearned then
            welt.zeige(("%s;%d;%d;%d"):format(ns.ItemName(r.recipe.out), r.profitBest, r.batch.crafts, r.batch.profit))
        end
    end
    os.exit(0)
end

---------------------------------------------------------------------------
-- Zeichnen: aus Ankerpunkten werden feste Koordinaten
---------------------------------------------------------------------------
local function Bruch(punkt)
    local x = punkt:find("LEFT") and 0 or punkt:find("RIGHT") and 1 or 0.5
    local y = punkt:find("TOP") and 0 or punkt:find("BOTTOM") and 1 or 0.5
    return x, y
end
local SCHRIFT = { -- Größe und Farbe
    GameFontNormal = { 12, "#ffd100" }, GameFontNormalLarge = { 16, "#ffd100" },
    GameFontHighlight = { 12, "#fff" }, GameFontHighlightSmall = { 11, "#fff" },
}
local lage -- [Element] = { links, oben, Breite, Höhe }
local function Lage(e)
    if lage[e] then return lage[e] end
    local eltern = Lage(e.eltern)
    if e.deckend then
        lage[e] = eltern
        return eltern
    end
    local x0, y0, x1, y1, fx, fy
    for _, p in ipairs(e.punkte) do
        local zu = p[2] == e.eltern and eltern or Lage(p[2])
        local bx, by = Bruch(p[3])
        local x, y = zu[1] + bx * zu[3] + p[4], zu[2] + by * zu[4] - p[5]
        local ax, ay = Bruch(p[1])
        if not x0 then x0, y0, fx, fy = x, y, ax, ay else x1, y1 = x, y end
    end
    if not x0 then return { 0, 0, 0, 0 } end
    local b = e.breite or (x1 and math.abs(x1 - x0)) or 0
    local h = e.hoehe or (y1 and math.abs(y1 - y0)) or 0
    local l = (x1 and not e.breite) and math.min(x0, x1) or x0 - fx * b
    local o = (y1 and not e.hoehe) and math.min(y0, y1) or y0 - fy * h
    lage[e] = { l, o, b, h, fx = fx, fy = fy, ax = x0, ay = y0 }
    return lage[e]
end
local function Html(text)
    text = tostring(text):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    local offen = 0
    text = text:gsub("|c%x%x(%x%x%x%x%x%x)", function(rgb) offen = offen + 1 return '<span style="color:#' .. rgb .. '">' end)
    text = text:gsub("|r", function() if offen > 0 then offen = offen - 1 return "</span>" end return "" end)
    return text .. ("</span>"):rep(offen)
end
local function Rgb(f) return ("rgba(%d,%d,%d,%s)"):format(f[1] * 255, f[2] * 255, f[3] * 255, f[4] or 1) end

local aus = {}
local function Schreibe(...) aus[#aus + 1] = string.format(...) end
local RANG = { BACKGROUND = 1, BORDER = 2, ARTWORK = 3, OVERLAY = 4 }
local function Male(e)
    local teile, fenster = {}, {}
    for nr, k in ipairs(e.kinder) do
        if k.sichtbar and k.ebene ~= "HIGHLIGHT" then
            if k.ebene then teile[#teile + 1] = { RANG[k.ebene] * 1000 + nr, k } else fenster[#fenster + 1] = k end
        end
    end
    table.sort(teile, function(a, b) return a[1] < b[1] end)
    for _, t in ipairs(teile) do
        local k = t[2]
        local r = Lage(k)
        if k.art == "FontString" then
            if k.text and k.text ~= "" then
                local s = SCHRIFT[k.schrift] or SCHRIFT.GameFontHighlight
                local breite = k.breite and ("width:%gpx;"):format(k.breite) or ""
                local umbruch = (k.umbruch == false or not k.breite) and "white-space:pre;overflow:hidden;text-overflow:ellipsis;" or ""
                Schreibe('<div style="left:%gpx;top:%gpx;transform:translate(%g%%,%g%%);%s%stext-align:%s;font-size:%dpx;color:%s">%s</div>',
                    r.ax, r.ay, -100 * r.fx, -100 * r.fy, breite, umbruch, (k.buendig or "CENTER"):lower(), s[1],
                    k.farbe and Rgb(k.farbe) or s[2], Html(k.text))
            end
        elseif k.flaeche then
            Schreibe('<div style="left:%gpx;top:%gpx;width:%gpx;height:%gpx;background:%s"></div>', r[1], r[2], r[3], r[4], Rgb(k.flaeche))
        elseif k.datei then
            local id = tostring(k.datei):match("gegenstand:(%d+)")
            local art = id and ("background:linear-gradient(135deg,hsl(%d,45%%,58%%),hsl(%d,45%%,30%%));border-radius:3px"):format(id * 47 % 360, id * 47 % 360)
                or tostring(k.datei):find("GoldIcon") and "background:radial-gradient(circle at 35% 35%,#ffe98a,#c8901c);border-radius:50%"
                or "background:#444;border-radius:3px"
            Schreibe('<div style="left:%gpx;top:%gpx;width:%gpx;height:%gpx;%s"></div>', r[1], r[2], r[3], r[4], art)
        end
    end
    for _, k in ipairs(fenster) do Male(k) end
end
local function Fenster(f, id)
    lage = { [f] = { 0, 0, f.breite, f.hoehe } }
    Schreibe('<section id="%s" style="width:%gpx;height:%gpx">', id, f.breite, f.hoehe)
    Male(f)
    Schreibe("</section>")
end

-- Der Tooltip merkt sich hier zusätzlich die Farben
local tip = {}
function GameTooltip:SetOwner() tip = {} end
function GameTooltip:AddLine(text, r, g, b, umbruch) tip[#tip + 1] = { text, nil, { r or 1, g or 0.82, b or 0 }, umbruch = umbruch } end
function GameTooltip:AddDoubleLine(l, rechts, r, g, b, r2, g2, b2)
    tip[#tip + 1] = { l, rechts, { r or 1, g or 0.82, b or 0 }, { r2 or 1, g2 or 0.82, b2 or 0 } }
end
local function Tooltip(id)
    Schreibe('<aside id="%s">', id)
    for i, z in ipairs(tip) do
        Schreibe('<p style="color:%s;%s%s"><span>%s</span>%s</p>', Rgb(z[3]), i == 1 and "font-size:14px;" or "",
            z.umbruch and "white-space:pre-wrap;" or "", z[1] == " " and "&nbsp;" or Html(z[1]),
            z[2] and ('<span style="color:%s">%s</span>'):format(Rgb(z[4]), Html(z[2])) or "")
    end
    Schreibe("</aside>")
end

Schreibe([[<!doctype html><html lang="de"><meta charset="utf-8"><title>Seller Profit - gezeichnete Fenster</title><style>
body{margin:0;padding:24px;background:#1b1e26;font-family:"Segoe UI",Arial,sans-serif;line-height:1.2}
section{position:relative;margin-bottom:24px;overflow:hidden}
section div{position:absolute;box-sizing:border-box}
aside{display:inline-block;width:470px;padding:10px 12px;margin-bottom:24px;background:#0b0d14;border:1px solid #6b6f7a;border-radius:4px;font-size:12px}
aside p{margin:0;padding:1px 0;display:flex;justify-content:space-between;gap:16px;white-space:pre}
</style><body>]])

Fenster(SellerProfitFrame, "rezepte")
for _, f in ipairs(welt.fenster) do
    if f.res and f.res.recipe.id == 9814 and f:IsShown() then
        f.skripte.OnEnter(f)
        Tooltip("rechnung")
        welt.Klick(f)
        break
    end
end
Fenster(SellerProfitShoppingFrame, "einkaufszettel")
for _, p in ipairs({ { "farm", "Farm" }, { "angeln", "Fish" }, { "kochen", "Cook" }, { "bilanz", "Ledger" } }) do
    SlashCmdList["SELLERPROFIT"](p[1])
    Fenster(_G["SellerProfit" .. p[2] .. "Frame"], p[1])
end
Schreibe("</body></html>")
assert(#welt.fehler == 0, welt.fehler[1])
welt.zeige(table.concat(aus, "\n"))
