# Annahmen, Grenzen und Module

Was hier als Annahme steht, ist im Spiel nicht oder nur teilweise nachgeprüft.

## Module

| Datei | Aufgabe |
|---|---|
| `Core.lua` | Start, Ereignisse, gespeicherte Daten, Chat-Befehle |
| `Calc.lua` | Rechenlogik ohne Spiel-API (deshalb außerhalb des Spiels testbar), Schnappschuss-Format |
| `Bonus.lua` | Vermächtnis-Boni: eingestellte Ränge, ihr Einfluss auf die Rechnung, Fenster „Boni" |
| `Items.lua` | Name und Händler-Verkaufspreis, Händler-Einkaufspreise, Einkaufsangebot je Gegenstand |
| `Inventory.lua` | Bestand aus Taschen und Bank |
| `Ledger.lua` | Kontobuch der eigenen Käufe und Verkäufe |
| `Recipes.lua` | Berufsfenster lesen, Rezepte aller Charaktere zusammenführen |
| `Auction.lua` | Auktionshaus-Scan, Preise je Markt, Schnappschüsse |
| `UI.lua` | Fenster, Liste, Tooltip, Knopf am Auktionshaus |
| `Style.lua` | gemeinsames Aussehen: Fenster, flache Knöpfe, Reiterleiste, Listenzeilen, Gegenstandssymbole |
| `Farm.lua` | Fenster „Farm" |
| `Panels.lua` | Listenfenster allgemein; Fenster „Einkaufszettel" und „Bilanz" |
| `Fish.lua` | Angelfänge mitzählen; Fenster „Angeln" |
| `Cook.lua` | Fenster „Kochen": Kochrezepte mit Hauptzutat, Preisen, Gewinn und Fundort der Zutat |
| `Minimap.lua` | Knopf an der Minikarte |

Gespeichert wird für alle Charaktere gemeinsam in `SellerProfitDB`; der Aufbau steht am Anfang von `Core.lua`.

## Was das Addon nicht kann

- **Rezeptübergreifend rechnen:** Die Stückzahl „Lohnt sich für" gilt je Rezept für sich. Brauchen zwei Rezepte
  dasselbe günstige Material, reicht es nicht für beide.
- **Material ohne Preisstufen:** Was beim Scan nicht einzeln abgefragt werden konnte, wird weiter mit dem
  niedrigsten Stückpreis gerechnet; die Stückzahl bleibt dann offen („?").
- Material im Briefkasten und in der accountweiten Bank zählt nicht zum Bestand.
- Die Bilanz ordnet Käufe und Verkäufe nicht einzelnen Herstellungen zu; sie zeigt Geldfluss je Gegenstand,
  keinen Gewinn je Rezept. Handel mit anderen Spielern, Nachnahme und Gebote ohne Sofortkauf fehlen.
- Händlermaterial (Flussmittel, Kohle …) hat erst einen Preis, nachdem du einmal einen Händler besucht hast,
  der es verkauft.
- **Vermächtnis-Ränge lesen:** Das Addon kann nicht aus dem Spiel lesen, welche Ränge vergeben sind (eine
  Funktion dafür ist mir nicht bekannt). Die Einstellung gilt für alle Charaktere
  gemeinsam, obwohl im Spiel jeder Charakter seine Punkte selbst verteilt.

## Annahmen und offene Fragen

- **Markt = Realmname + Fraktion.** Falls mehrere Realmnamen auf Forever ein gemeinsames Auktionshaus haben,
  müssten sie zusammengelegt werden.
- **`minPrice` bei Nicht-Stapelware** (Rüstung, Taschen): dass das der Sofortkaufpreis pro Stück ist,
  ist eine Annahme.
- **Preisstufen bei Einzelstücken:** Für nicht stapelbar gehandeltes Material gilt `buyoutAmount` als Stückpreis
  und `quantity` als Anzahl der Angebote zu diesem Preis – ebenfalls eine Annahme.
- **Kontobuch, Verkäufe im AH:** Die Abrechnungspost nennt nur den Namen des Gegenstands. Eine Item-ID bekommt
  der Eintrag nur, wenn das Addon den Gegenstand kennt (Zutaten und Produkte der Rezepte). Lernt es ihn erst
  später kennen, ordnet das Fenster „Bilanz" den Verkauf nachträglich zu. Zwei Abrechnungen
  mit gleichem Gegenstand, Betrag und gleicher Menge innerhalb von fünf Minuten, die nie gleichzeitig im
  Briefkasten lagen, zählen als eine.
- **Kontobuch, Verkäufe beim Händler:** gezählt wird nur, wenn der Geldzuwachs genau dem Händlerwert der
  verschwundenen Gegenstände entspricht. Kommt im selben Augenblick eine Reparatur oder ein Kauf dazu, fehlt
  der Eintrag.
- **Einkaufszettel:** rechnet jedes Rezept für sich und zieht den eigenen Bestand nicht ab (er steht daneben).
- **Abgang ist kein Verkauf:** Der „Abgang" zählt, was zwischen zwei Scans aus den Preisstufen verschwunden
  ist. Das kann verkauft, abgelaufen oder zurückgezogen sein; was zwischen zwei Scans eingestellt und sofort
  gekauft wurde, ist unsichtbar.
- **Farm kennt nur Rezepte aus dem Berufsfenster:** Aufgeführt sind Rohstoffe der Koch- und
  Verhüttungsrezepte, die das Berufsfenster nennt (gelernt oder noch nicht gelernt). „Bester Wert" zählt nur,
  was sich mit gelernten Rezepten machen lässt. Wo man was angelt oder abbaut, weiß das Addon nicht.
- **Angeln, Fang-Erkennung:** Ein Fang wird gezählt, wenn das Spiel Beute zeigt und `IsFishingLoot` sie als
  Angelbeute ausweist. Verrät das Spiel das nicht, zählt die Beute nur, wenn in den letzten zwei Sekunden ein
  Angelwurf endete. Gezählt wird einmal je Beutefenster. Im Spiel ungeprüft: ob bei schnellem automatischem
  Plündern alle Plätze lesbar sind, und ob ein Fang doppelt oder gar nicht gezählt werden kann.
- **Angeln, Gebiete:** Der Ort ist der Name von Gebiet und Untergebiet beim Auswerfen. Das Spiel legt die
  Fischtabellen selbst fest; ob sie genau an diesen Namen hängen, ist nicht bekannt.
- **Angeln, Anteile:** Die Anteile sind die eigenen Zählungen. Bei wenigen Fängen sind sie ungenau (das
  Fenster warnt unter 30 Fängen). Tageszeit und Jahreszeit werden nicht unterschieden.
- **Angeln, Zeit:** „Fänge je Stunde" misst nur die Abstände zwischen zwei Fängen im selben Gebiet, die höchstens
  60 Sekunden auseinanderliegen. Laufwege, Pausen und das Verkaufen sind nicht enthalten.
- **Kochen, Hauptzutat:** Das Fenster „Kochen" nennt je Rezept eine Zutat als die gesammelte. Vorrang hat eine
  selbst gefangene, dann eine, die kein (bisher besuchter) Händler verkauft, dann die mit dem höchsten Wert.
  Das Addon weiß nicht, was ein Fisch ist; bei Rezepten mit zwei gesammelten Zutaten steht die zweite nur im
  Tooltip. Händlerware, die noch bei keinem Händler gesehen wurde, kann fälschlich als Hauptzutat gelten.
- **Kochen, Fundort:** nur eigene Angelfänge. Ein Gebiet mit weniger als zehn gezählten Stück gilt als unsicher
  und steht hinter den anderen. Fundorte anderer Spieler oder aus Listen kennt das Addon nicht.
- **Ködermeister:** laut Warcraft Wiki „While fishing with a Lure active, you have a 25/50% chance to catch an
  extra fish". Ob der Köder aktiv ist, liest das Addon aus der Waffenverzauberung der Angel. Bei jedem Fang mit
  Köder merkt es sich den gerade eingestellten Rang, um auf den Wert „ohne Bonus" zurückrechnen zu können.
  Annahme: der Bonus vervielfacht alles am Haken, nicht nur Fische. Wer mit dem Bonus angelt, ohne den Rang
  einzustellen, bekommt zu hohe Werte „ohne Bonus".
- **Keine Fischtabelle:** Das Addon bringt keine Liste mit, welcher Fisch wo vorkommt. Es kennt nur die eigenen
  Fänge und berechnet die Anteile daraus.
- **Meisterkoch:** Wortlaut laut Warcraft Wiki (Stand November 2026, dort als möglicherweise veraltet
  markiert): „Your cooking recipes have a 10/20/30/40/50% chance to create an extra result." Gerechnet wird mit
  der vorsichtigen Lesart: **ein** Stück mehr je Treffer, auch bei Rezepten, die mehrere Stück herstellen. Im
  Spiel nicht nachgemessen. Der Bonus gilt im Addon für alle Rezepte des Berufs Kochkunst (auch für solche, die
  kein Essen herstellen). Als Zwischenprodukt zählt weiter nur die sichere Ausbeute. Gewinne mit Bonus sind
  Durchschnittswerte, kein sicherer Erlös je Herstellung.
- **Feilschen** (englisch „Bartering"): laut Warcraft Wiki „Reduces the gold price of items from all vendors
  by 5/10%" – es senkt, was Händler verlangen, nicht was sie zahlen. Das Addon rechnet damit **nicht**: es
  übernimmt den Preis, den ein Händler zuletzt gezeigt hat. Annahme: der Händler zeigt den Preis schon mit
  allen Nachlässen (Feilschen, Ruf). Dafür spricht, dass die am 22.11.2026 gespeicherten Preise für Faden und
  Farbstoffe 10 % unter den üblichen lagen; im Spiel direkt verglichen wurde es nicht. Einschränkungen: Der
  Preis gilt für den Charakter, der den Händler zuletzt besucht hat – ein Charakter ohne den Bonus zahlt mehr,
  als das Addon ansetzt, und umgekehrt. Nach dem Skillen von Feilschen bleibt der alte Preis stehen, bis der
  Händler erneut besucht wurde. (0.6.0 und 0.7.0 rechneten mit einem von Hand eingestellten Rang um; das zog
  den Nachlass doppelt ab und wurde in 0.7.1 entfernt.)
- **Herkunft ungelernter Rezepte:** `C_TradeSkillUI.GetRecipeSourceText` wird nur benutzt, wenn der Client es
  hat. Im Test am 18.11.2026 lieferte er keine Texte, die Herkunft blieb leer.
- **Preisstufen sind eine Momentaufnahme:** Zwischen Überblick und Einzelsuche vergehen bis zu einigen Minuten.
- **Varianten:** Bei Gegenständen mit Zufallssuffix zählt der niedrigste Preis über alle Varianten.
- **Mindestausbeute:** Gerechnet wird mit `quantityMin`. Mehrausbeute bleibt unberücksichtigt.
- **Unverkäufliches mit Preis:** Einzelne Gegenstände nimmt trotz Verkaufspreis kein Händler. Eine Ausnahmeliste
  dafür gibt es hier nicht.
- **Leeres Auktionshaus** ist von einer ausgebliebenen Antwort nicht unterscheidbar: ein Scan ohne Ergebnis
  wird nicht gespeichert.

## Benutzte Spielfunktionen

Originaldateien von Blizzard lagen nicht vor. Benutzt werden nur Funktionen, die auch ein veröffentlichtes Addon auf
diesem Client aufruft. Bevor das Addon eine Funktion aufruft, die fehlen könnte, prüft es, ob es sie gibt.

| Modul | Funktionen und Ereignisse |
|---|---|
| Recipes.lua | `C_TradeSkillUI.GetAllRecipeIDs`, `GetRecipeInfo` (`learned`), `GetRecipeSchematic` (`outputItemID`, `quantityMin`, `reagentSlotSchematics`), `GetBaseProfessionInfo`, `GetProfessionInfoByRecipeID` |
| Recipes.lua | `IsTradeSkillReady`, `IsDataSourceChanging`, `IsTradeSkillLinked`, `IsTradeSkillGuild`, `IsNPCCrafting`; Feld `required` |
| Recipes.lua | `TRADE_SKILL_SHOW`, `TRADE_SKILL_LIST_UPDATE`, `TRADE_SKILL_DATA_SOURCE_CHANGED` |
| Items.lua | `C_Item.GetItemInfo` (11. Wert = Händler-Verkaufspreis), `C_Item.RequestLoadItemDataByID`, `GET_ITEM_INFO_RECEIVED` |
| Items.lua | `MERCHANT_SHOW`, `GetMerchantNumItems`, `GetMerchantItemID`, `C_MerchantFrame.GetItemInfo` (`price`, `stackCount`, `numAvailable`, `hasExtendedCost`) |
| Auction.lua | `C_AuctionHouse.SendBrowseQuery`, `GetBrowseResults`, `RequestMoreBrowseResults`, `HasFullBrowseResults`, `IsThrottledMessageSystemReady` |
| Auction.lua | `C_AuctionHouse.SendSearchQuery`, `MakeItemKey`, `GetNumCommoditySearchResults`, `GetCommoditySearchResultInfo` (`unitPrice`, `quantity`), `HasFullCommoditySearchResults`, `GetNumItemSearchResults`, `GetItemSearchResultInfo` (`buyoutAmount`, `quantity`), `HasFullItemSearchResults`, `Enum.AuctionHouseSortOrder.Price`; Ereignisse `COMMODITY_SEARCH_RESULTS_UPDATED`, `ITEM_SEARCH_RESULTS_UPDATED` |
| Auction.lua | `AUCTION_HOUSE_SHOW`, `AUCTION_HOUSE_CLOSED`, `AUCTION_HOUSE_BROWSE_RESULTS_UPDATED`, `…_ADDED`, `AUCTION_HOUSE_BROWSE_FAILURE`; `hooksecurefunc(C_AuctionHouse, …)` |
| Inventory.lua | `C_Container.GetContainerNumSlots`, `GetContainerItemInfo` (`itemID`, `stackCount`), `NUM_TOTAL_EQUIPPED_BAG_SLOTS`, `C_Bank.FetchPurchasedBankTabIDs`, `Enum.BankType.Character`; Ereignisse `PLAYER_ENTERING_WORLD`, `BAG_UPDATE_DELAYED`, `BANKFRAME_OPENED`, `BANKFRAME_CLOSED`, `PLAYERBANKSLOTS_CHANGED` |
| Auction.lua | `C_AuctionHouse.GetItemKeyInfo` (vor jeder Einzelsuche) |
| Ledger.lua | Käufe: `hooksecurefunc` auf `C_AuctionHouse.StartCommoditiesPurchase`, `ConfirmCommoditiesPurchase`, `PlaceBid` (nur zuschauen); `C_AuctionHouse.GetAuctionInfoByID`; Ereignisse `COMMODITY_PRICE_UPDATED`, `COMMODITY_PURCHASE_SUCCEEDED`, `COMMODITY_PURCHASED`, `COMMODITY_PURCHASE_FAILED`, `AUCTION_HOUSE_PURCHASE_COMPLETED`; `GetMoney` |
| Ledger.lua | Verkäufe im AH: `GetInboxNumItems`, `GetInboxHeaderInfo` (7. Wert = Tage bis zum Verfall), `GetInboxInvoiceInfo` (Art, Name, Gebot, Gebühr, Menge), `MailFrame`, Ereignis `MAIL_INBOX_UPDATE` |
| Ledger.lua | Verkäufe beim Händler: `MERCHANT_SHOW`, `MERCHANT_CLOSED`, `BAG_UPDATE_DELAYED`, `PLAYER_MONEY`, `GetMoney` |
| Core.lua | `UnitGUID`, `GetRealmName`, `UnitFactionGroup`, `GetBuildInfo`, `GetLocale`, `SlashCmdList`, `C_Timer.After`, `issecretvalue` |
| UI.lua | `CreateFrame`, `UIPanelButtonTemplate`, `SetColorTexture`, `UISpecialFrames`, `GameTooltip`, Schriften `GameFontNormal` / `GameFontHighlight` |
| Style.lua | Fenster aus `CreateFrame`, `CreateTexture`, `SetColorTexture`, `SetTexture`, `SetTexCoord`, `ClearAllPoints`, `GetPoint`; Symbole über `C_Item.GetItemIconByID` (sonst `GetItemIcon`), Ersatzbild `Interface\Icons\INV_Misc_QuestionMark`; Münzbild `Interface\MoneyFrame\UI-GoldIcon` |
| Fish.lua | Angelwurf: `UNIT_SPELLCAST_CHANNEL_START` / `…_STOP` (Einheit, Zauber-ID 131474 / 131476 / 7620), `GetProfessions`, `GetProfessionInfo`, `C_Spell.GetSpellName` |
| Fish.lua | Beute lesen: `LOOT_READY`, `LOOT_OPENED`, `LOOT_CLOSED`, `IsFishingLoot`, `GetNumLootItems`, `GetLootSlotLink` (Item-ID aus dem Link), `GetLootSlotInfo` (3. Wert = Menge), `GetLootSlotType` |
| Fish.lua | Ort, Köder, Angelwert: `GetRealZoneText`, `GetZoneText`, `GetSubZoneText`, `C_Map.GetBestMapForUnit`, `GetWeaponEnchantInfo` (1. Wert), `C_TradeSkillUI.GetProfessionInfoBySkillLineID(356)` (`skillLevel`, `maxSkillLevel`, `skillModifier`) |
| Minimap.lua | eigener Knopf: `CreateFrame("Button", …, Minimap)`, `SetFrameLevel`, `RegisterForClicks`, `RegisterForDrag`, `SetHighlightTexture`, `Minimap:GetCenter`, `GetCursorPosition`, `GetEffectiveScale`; Bilder `Interface\Minimap\MiniMap-TrackingBorder`, `UI-Minimap-Background`, `UI-Minimap-ZoomButton-Highlight` |
