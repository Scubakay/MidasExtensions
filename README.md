# Midas Auctions

Owned auction snapshots are saved in the addon SavedVariables, keyed by character and realm, so the page can show each character's latest auctions away from that character's Auction House. Opening the Auction House queries owned auctions, and owned-list updates replace that character's saved snapshot. The table and **Characters** filter only include characters of the current player's faction. Use the filter above the table to show all or selected characters; when exactly one character is selected, the character column is hidden.

A small World of Warcraft addon that adds an **Auctions** module tab to Midas. Its header shows the gold value currently on sale, active auction count, estimated incoming payouts, sold auction count, and auction gold in the mailbox. It requests your owner auction list, groups listings by item variant, shows the summed active quantity beside each item name in its rarity color, and lets you expand each item to its individual auctions. The page pairs the auction table with an offer book from targeted Auction House searches. The first item is selected by default. Group rows compare the cheapest competing unit buyout with your own lowest unit buyout. On modern Auction House clients, active commodity buyouts are per unit, active item buyouts are lot totals, and sold rows use the winning amount as the sale total. **On Sale** shows the listed buyout before fees. Active rows show a blank price when the client supplies no buyout or leaves its price type unknown. Sold rows are dimmed and show estimated incoming proceeds until matched to a delivered payout, using the Auction House NPC faction when available and otherwise assuming the 5% faction cut. The grouped table follows the expandable **By Item** pattern in Midas' Trades tab.

## Development setup

- Install the current Midas addon, including its `Midas_UI` component.
- Copy the `MidasAuctions` folder into the game's `Interface/AddOns` directory.
- Start the game or run `/reload`, open the Auction House, then open the **Auctions** tab in Midas. Newly registered module tabs appear under **More** until moved.
- Edit `MidasAuctions/MidasAuctions.lua`; the addon uses the standard WoW Lua addon loader and requires no external libraries or build step.

The tab uses `MidasAPI.RegisterModule` (module API v4) and `MidasAPI.UI` for its widgets. It feature-detects the auction house API. On WoW Forever it calls `C_AuctionHouse.QueryOwnedAuctions()` and reads `GetNumOwnedAuctions` / `GetOwnedAuctionInfo`, updating on `OWNED_AUCTIONS_UPDATED`. On the legacy Auction House it calls `GetOwnerAuctionItems()` and reads `GetNumAuctionItems("owner")` / `GetAuctionItemInfo`, updating on `AUCTION_OWNED_LIST_UPDATE`. Click an offer-book row or enter a unit price in the gold, silver and copper fields. The selling form saves a quantity per item, offers 2, 8 or 24-hour durations, and shows bag/listed stock plus the estimated posting deposit. The selling controls are disabled while the Auction House is closed. Click **Sell × quantity** to list the displayed number of items. **Sell all** uses the matching bag stock. The game's Auction House confirmation flow still applies.

## Live Auction House prices

Uncheck **Group auctions** next to the character selector to show one row per auction, with its own quantity, unit price, proceeds, and time left. Check it to restore the expandable item groups. Grouping is enabled by default, and the addon remembers your choice across sessions.

While the Auction House is open, click the red **×** at the far right of one of your character's active listings to cancel it. Expand a group with multiple listings first. The confirmation shows which listing will be canceled, warns that the deposit is forfeited, and shows any cancellation fee the client provides. The table requests a fresh owned-auction list after cancellation.

Click a sortable auction table header to sort, and click it again to reverse the order. Amounts start highest first, and **Time left** starts with the soonest expiry. The arrow shows the current direction. **Sold** sorts by proceeds awaiting collection, using the item group's total in grouped view. The other auction values used for sorting item groups come from active listings. Expanded rows stay under their item group and follow the selected sort for columns that show per-auction values. In ungrouped view and within expanded groups, sold rows appear first in both directions, and the selected column sorts within the sold and active rows. **Undercut** sorts by the signed price difference, **Ahead** sorts by the number of units ahead, and missing values stay at the bottom of their section.

The auctions table shows the current character's bag count under **Bags** and personal bank count under **Bank**. Click either header to sort by that count. Zero counts and unavailable counts appear as blank cells. **Active** counts open auctions, and the **Sold** column shows proceeds awaiting collection. Grouped **Item** labels show the number of units sold. A plus sign means some sold quantities are missing from the snapshot.

The last column, **Time left**, counts down to expiry for active auctions and to the estimated payout for sold auctions when the client supplies that timer. The countdown uses the saved snapshot even while the Auction House is closed. **Mail due** means the estimate has elapsed. **Delivered** means the addon matched the sale to gold attached to an inbox message. Group rows show the earliest recorded active expiry, or the next payout status for a sold-only group. Click **+** to see each auction's status. A **≤** prefix marks an estimated countdown.

Open the mailbox to refresh **In Mailbox**, the gold attached to seller invoices for the selected characters. Payouts marked **Mail due** count toward **In Mailbox** instead of **Incoming**. The **≈** marker means the total includes payouts the addon has yet to match to an inbox message. A tilde marks a cached total, and a plus sign marks a partial total, for example when a selected character's mailbox has never been checked or the client has only loaded part of the inbox. Hover the total to see the oldest inbox check included and the amount from rows marked **Mail due**.

Observed sales stay visible after they disappear from the Auction House. A payout matched to a seller invoice moves out of the **Incoming** header total. The **Sold** column still shows its amount until collection is verified during a mailbox visit. The addon leaves ambiguous matches pending because seller invoices lack auction IDs. If a listing disappears without a confirmed sale, it leaves the active list without adding any incoming gold.

Separate sale rows from the same listing count toward the sold quantity and payout.

A combined seller invoice can settle several sold rows when the item, total quantity, and total sale price agree. To clear older rows when the addon missed collection, refresh the Auction House and then open the mailbox. Once the delivery window has passed, a full Auction House scan showing the sold rows gone and a full inbox showing no seller or pending invoice for that item can clear the old records.

The **Bags** panel below the table shows the current character's unbound items, including those in the equipped reagent bag on WoW Forever. Matching stacks share one icon. Selecting a bag icon or an auction row highlights the matching entries in both lists and opens the item's offer book and selling form. You can post directly from your bags before you have any active auctions. After you post the last copy, the bag icon disappears and the item stays selected with zero bag stock.

Right-click a bag icon to add or remove a favorite. Favorites are saved across sessions and appear in a separate section above the other bag items whenever they are in your bags.

Above the selling form, the selected item shows its bag and listed counts, Midas current and fair prices, sell odds at fair, and crafting costs and returns where available. The one-week chart plots daily scan lows, the current fair-price reference, and scanned quantities. Use **Hide chart** or **Show chart** to give the offer book more room or restore the chart. The addon remembers your choice. Hover the item icon to see its full tooltip.

**Chart** opens the selected item in Midas Charts. The **Tree**, **Book**, **Heat**, **Trades**, and **Stock** chips are dimmed until direct links are available. Right-click any chip for item-specific actions, including adding or removing the item from the watchlist. **Watched** indicates that the item is on the watchlist.

The deposit appears beside the duration selector and uses the quantity in the form, even when those items are still listed and unavailable in your bags. It previews the deposit for posting at the selected duration. The unit price affects sale proceeds, while the deposit is independent of the asking price. On WoW Forever, a tilde marks a vendor-value estimate when the client cannot quote a deposit. Estimates made with the Auction House closed use the last observed auction house type, with faction rates as the default.

After the Auction House confirms a post from the selling form, the auction appears in the table immediately. A fresh owned-auction request verifies the row and enables cancellation. The posted item gets the next available offer-book search if it is still selected.

The **Sell × quantity** button dims and shows **Posting…** while awaiting a response, or **Confirm…** if the game opens a confirmation dialog. A colored status strip shows what posted or why the attempt needs attention. If confirmation times out, check your auctions before retrying.

**Batch size** shows your saved quantity for the item, shared between its auction rows and bag icon. The bag count beside it shows how many items are available. The sell button and the unit-price multiplier show how many items will actually be listed. **Sell all** uses the full bag count for the listing while preserving the displayed batch size. **Total** shows what you would receive after the Auction House cut if that posting quantity sells at the entered unit price.

With the Auction House open, click **Scan undercuts** to check competing prices and quantities for each distinct item with an active priced auction in the current character filter. The button shows progress and **Undercut** shows the difference between the lowest competing unit price and yours. **Ahead** sums the units in listings ahead of yours, including lower-priced listings and same-price listings with newer auction IDs when queue position is available. Group rows use your frontmost listing at the lowest active unit price. An asterisk marks partial results or an uncertain queue count. A tilde marks older or cached results. Only the selected item gets a detailed offer book. Other items get price checks only during a manual scan, which stops when the Auction House closes.

Between manual scans, the selected item becomes eligible for a refresh every 5 seconds while the Auction House and Auctions tab are open. The addon sends one market search at a time with at least 1.5 seconds between searches. On the modern Auction House, owned listings and market searches can refresh while Midas waits for a full market snapshot. Market searches pause during Midas quick and price scans because those use the search interface. Legacy requests still wait during scans. The addon also rechecks your owned list about every 10 seconds while the tab is visible.

Enable **Auto-refresh** beside **Scan undercuts** to repeat the scan for the current character filter while the Auction House and Auctions tab are open. Each pass uses the same search limits and waits at least 10 seconds after the previous pass finishes. The option starts off and remembers your choice.

The **Undercut** cell background blends from green at no undercut through yellow at 2% below your unit price to red at 10% or more. **Ahead** uses the same background gradient, with green at zero units, yellow at 5, and red at 25 or more. **Undercut** uses the same gold, silver, and copper text colors as the price columns. **Ahead** shows the unit count in the standard text color.

The table and offer book use the same search results. The offer book shows when the selected item was checked, and results become stale after 20 seconds. Legacy searches show the first matching page and mark incomplete results as partial. **Refresh** prioritizes a fresh check for the selected item and requests the owned list as soon as the query cooldown allows. Market prices are cached for display when the Auction House closes.

Open the Auction House once on each character to refresh older saved listings with the exact item key used by the modern search API. Other characters' owned counts and sale status still come from their last saved snapshots.

While the Auction House is closed, the tab uses saved owned listings and cached offer-book prices. **Refresh** only redraws the tab in this state. Live auction queries, Auction House item lookups, and deposit quotes resume when you open the Auction House.

The scrollable offer book shows the cheapest 20 unit prices. **Units** counts the individual items offered in that row. **Supply** is the running total of units through that row, including earlier rows at the same price and your own listings. Supply sits to the left of the bars, Units appears at their start, and Unit Price has its own column with coin icons at the far right. When you switch items, the selling form fills in the lowest available unit price once. You can enter a price while waiting for results or click any row to copy its unit price. Later market refreshes preserve the price in the form. Each of your listings appears on its own row with a green bar. At each price, modern results are ordered by descending auction ID so newer listings appear above older ones. Competing listings are grouped between your rows. The colored part of each bar represents that row's units, and the gray part represents supply in earlier rows. Results without individual auction IDs, including legacy browse results, show **Age unknown**.

## Project layout

- `MidasAuctions/MidasAuctions.toc` — addon metadata and load order.
- `MidasAuctions/MidasAuctions.lua` — tab registration and auction list UI.

The `.toc` currently declares the interface versions Midas supports upstream: `11509`, `16001`, and `20506`. Adjust these to the client's supported interface number if needed.
