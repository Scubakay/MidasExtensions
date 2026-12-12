# Midas Auctions

Owned auction snapshots are saved in the addon SavedVariables, keyed by character and realm, so the page can show each character's latest auctions away from that character's Auction House. Opening the Auction House queries owned auctions, and owned-list updates replace that character's saved snapshot. The table and **Characters** filter only include characters of the current player's faction. Use the filter above the table to show all or selected characters; when exactly one character is selected, the character column is hidden.

A small World of Warcraft addon that adds an **Auctions** module tab to Midas. Its header shows the gold value currently on sale, active auction count, net incoming gold from sold auctions awaiting collection, and sold auction count. It requests your owner auction list, groups listings by item variant, shows the summed active quantity beside each item name in its rarity color, and lets you expand each item to its individual auctions. The page is split into an auction table and a read-only offer book built from Midas' public `MidasAPI.GetDepth` data. Selecting an item or its auction shows that item's offer book from the latest Midas scan; the first item is selected by default. Group rows show the latest lowest Auction House price observed by Midas; expanded auction rows show per-item sell price. Active modern listings are normalized as per-item or full-lot prices before totals and fees are calculated; sold rows use the winning amount as the full-lot sale total. The table also shows estimated net proceeds if active auctions sell and proceeds from sold auctions awaiting collection; sold rows are dimmed. Estimates use the Auction House NPC faction when available and otherwise assume the 5% faction cut. The grouped table follows the expandable **By Item** pattern in Midas' Trades tab.

## Development setup

- Install the current Midas addon, including its `Midas_UI` component.
- Copy the `MidasAuctions` folder into the game's `Interface/AddOns` directory.
- Start the game or run `/reload`, open the Auction House, then open the **Auctions** tab in Midas. Newly registered module tabs appear under **More** until moved.
- Edit `MidasAuctions/MidasAuctions.lua`; the addon uses the standard WoW Lua addon loader and requires no external libraries or build step.

The tab uses `MidasAPI.RegisterModule` (module API v4) and `MidasAPI.UI` for its widgets. It feature-detects the auction house API. On WoW Forever it calls `C_AuctionHouse.QueryOwnedAuctions()` and reads `GetNumOwnedAuctions` / `GetOwnedAuctionInfo`, updating on `OWNED_AUCTIONS_UPDATED`. On the legacy Auction House it calls `GetOwnerAuctionItems()` and reads `GetNumAuctionItems("owner")` / `GetAuctionItemInfo`, updating on `AUCTION_OWNED_LIST_UPDATE`. The right panel fills the price from Midas' latest live Auction House price into separate gold, silver and copper fields, saves a quantity per item, offers 2, 8 or 24-hour durations, and shows bag/listed stock plus the estimated posting deposit. The selling controls are disabled while the Auction House is closed. **Post** lists the chosen quantity; **Sell all** lists all matching stock in the current character's bags. The game's Auction House confirmation flow still applies.

## Project layout

- `MidasAuctions/MidasAuctions.toc` — addon metadata and load order.
- `MidasAuctions/MidasAuctions.lua` — tab registration and auction list UI.

The `.toc` currently declares the interface versions Midas supports upstream: `11509`, `16001`, and `20506`. Adjust these to the client's supported interface number if needed.
