# Midas module reference

For Midas 1.4.0 (`MidasAPI.API_VERSION` 4, `MidasAPI.UI.API_VERSION` 1). This file is the whole interface
a module may use. Anything not listed here does not exist or is internal to Midas and must not be used.
The same content, with guides, is at https://midasmarket.app/#/modules.

## How a module works

- A module is its own addon folder `Interface\AddOns\<Folder>` with `<Folder>.toc` and Lua files.
- The toc names `## Dependencies: Midas` and `## OptionalDeps: Midas_UI`, and its own `## SavedVariables` table if it stores anything.
- The Lua file calls `MidasAPI.RegisterModule(desc)` once when it loads. `desc` declares everything: tab, tile, settings, help, slash commands, item menu rows, events.
- The only way into Midas is the global `MidasAPI` (and `MidasAPI.UI`, the widget kit, also handed to `Build` as `ui`).
- "Nothing but MidasAPI" is about Midas only: the normal addon API of the game (`CreateFrame`, `C_Timer.After`, `print` and so on) is yours to use.
- The game runs Lua 5.1: no `goto`, no `//`, no bit operators, no `utf8` library, `unpack` instead of `table.unpack`, no `require`, no file access.

## Minimal module

`Midas_Hello\Midas_Hello.toc`:

```toc
## Interface: 11509, 16001, 20506
## Title: Midas Hello
## Author: Your name
## Version: 1.0.0
## Dependencies: Midas
## OptionalDeps: Midas_UI
## SavedVariables: MidasHelloDB

Hello.lua
```

`Midas_Hello\Hello.lua`:

```lua
-- Midas Hello: a tab that shows how many items Midas has prices for
if not (MidasAPI and MidasAPI.Has and MidasAPI.Has("modules")) then return end

local line                                   -- the text on the tab, made in Build

local function fill()
  if not line then return end                -- the tab was not opened yet
  local keys = MidasAPI.GetItemKeys()
  line:SetText("Midas has prices for " .. #keys .. " items on this realm.")
end

local ok, err, field = MidasAPI.RegisterModule({
  id = "hello",
  name = "Hello",
  version = "1.0.0",
  author = "Your name",
  api = 3,                                   -- RegisterModule came with API version 3

  tab = {
    label = "Hello",
    Build = function(panel, ui)              -- once, the first time the tab opens
      line = ui.Text(panel, "h2", "text")
      line:SetPoint("TOPLEFT", 16, -16)
      fill()
    end,
    Refresh = function() fill() end,         -- whenever Midas redraws the open tab
  },

  slash = {
    { verb = "hello", help = "/midas hello  -  open the Hello tab",
      run = function()
        if MidasAPI.UI then
          MidasAPI.UI.OpenTab("hello")
        else
          print("Midas Hello: the Midas window is not loaded.")
        end
      end },
  },

  events = {
    SCAN_COMPLETE = function() fill() end,   -- new prices: draw again
  },
})

if not ok then
  print("Midas Hello: not registered (" .. tostring(err) .. ", " .. tostring(field) .. ")")
end
```

## Rules

- **Only actions switch the tab.** A command, an item menu row, a help link function, a setting's `set`, a button option and a visible widget the player used may open a tab or a chart. `Build`, `Refresh`, `OnShow`, `OnHide`, `Hint`, `get`, help bodies, `shown`, events and tile functions only read and draw; a switch from there is dropped and counts as an error. Why: the player decides where the window goes, and a redraw must never pull them away.
- **From your own timers and scripts, only through your `ui`.** The `ui` handed to `Build` opens a tab or chart while the window shows your own tab; the global `MidasAPI.UI` returns `false` there. Why: a timer runs when the player is somewhere else.
- **Errors are trapped and counted.** Every callback runs protected. An error goes to the game's error handler, shows an error card in your tab or tile, and counts; after 10 errors the module is stopped for the session (`/midas modules reset <id>` starts it again). Why: Midas keeps running whatever a module does.
- **Limits.** 32 modules per session, 64 options, 64 help entries, 8 commands, 8 menu rows, 24 events, 500 items for a tab's Quick Scan, and a length for every text (see the reference). Why: the window stays usable with many modules.
- **Texts you declare are shown as written.** In the fields of `RegisterModule` and in the texts you pass to `MidasAPI.UI` functions, a `|` stays a `|`: color, texture and link codes do not work there. Why: what Midas shows for a module in its own lists, menus and help cannot pass for a message of Midas. Text you set on your own widgets with `SetText` is shown as you set it.
- **Tiles keep their frame levels.** While the player arranges the Start page, Midas lays a cover over each tile that takes the clicks. A widget raised to a frame level of its own lies above the cover. Why: arranging must work on every tile.
- **Own saved data.** Midas saves nothing for a module. Name your table in `## SavedVariables` and read it inside callbacks. Why: the game loads saved data after your file has run.
- **Nothing of Midas but `MidasAPI`.** Do not read `MidasDB`, change the Midas window or its frames, or change `MidasAPI`; `MidasAPI.UI` is read-only. Why: only `MidasAPI` stays stable between versions. What a module gets (payloads, returned tables) are copies. The normal addon API of the game (`CreateFrame`, `C_Timer.After`, `print` and so on) is yours to use.
- **Register when the file loads.** Commands and events work at once; Midas builds the tab, tile, settings and help as soon as its window is loaded and the saved data are ready, at once if both are already the case. Why: the result is the same whatever order the game loads the addons in.
- **Keep `Refresh`, `get` and events light.** They run often. Do the heavy part once, after `SCAN_COMPLETE` or on a click.
- **A refusal is silent.** `RegisterModule` never prints. Print `err` and `field` yourself, as every example here does.

## Mistakes to avoid

- **Invented functions.** A call such as `MidasAPI.GetPrice` or `MidasAPI.AddToWatchlist` looks right but does not exist; the game reports "attempt to call a nil value". Everything that exists is in the reference.
- **Midas internals.** Code that reads `MidasDB`, reaches the Midas window through `panel:GetParent()` or changes `MidasAPI` may work today and break with the next Midas version. Only `MidasAPI` is the interface.
- **Global names.** A function or variable without `local` becomes a global of the whole game and can collide with other addons. Only the SavedVariables table should be global, with a name nobody else uses.
- **Lua 5.1.** The game runs Lua 5.1: no `goto`, no `//` and no bit operators like `&` or `<<`, no `utf8` library, `unpack` instead of `table.unpack`, no `require`, no files.
- **Saved data at load time.** The game loads the SavedVariables after the file has run. Code at file level sees `nil`; read them inside `Build`, `get` or an event.
- **Switching tabs from the wrong place.** A tab switch from `Refresh`, `Build`, an event or a tile is dropped and counts as an error. See Rules.
- **Event arguments.** A module's `events` functions get only the payload, `fn(payload)`. `MidasAPI.RegisterCallback` hands over `fn(event, payload)`. Assistants mix the two.

## RegisterModule

```lua
local ok, err, field = MidasAPI.RegisterModule(desc)   -- true, or false plus a word and the field
```

### Head

| Field | Type | Limit | Notes |
|---|---|---|---|
| `id` | string | `^[a-z][a-z0-9_]+$`, 2-24 | Required. Once per session. Not `core`, `ui`, `midas`, `ledger`, `crafting`, a command of Midas or a name of Midas (both listed below). |
| `name` | string | 40 | Default: `id`. Not a name of Midas. Shown in Settings, Help, menus and on the tile. |
| `version` | string or number | 24 | Shown in `/midas modules`. |
| `author` | string | 40 |  |
| `api` | whole number | 1 to `MidasAPI.API_VERSION` | The lowest API version the module needs; a higher one is refused with `api`. |

### tab

| Field | Type | Limit | Notes |
|---|---|---|---|
| `tab.label` | string | 24 | Default: `name` if it fits, else `id`. Not a name of Midas. |
| `tab.order` | number | finite | Place in the More menu, lower first, until the player arranges the tabs. |
| `tab.Build` | fn(panel, ui) |  | Required. Once, the first time the tab opens. `panel` is the tab's frame, `ui` is `MidasAPI.UI` bound to the module. |
| `tab.Refresh` | fn() |  | Whenever Midas redraws the open tab. |
| `tab.OnShow`, `tab.OnHide` | fn() |  | The tab is shown or left. |
| `tab.Hint` | string or fn() -> string | 200 | The hint line under the tab. |
| `tab.nav.Capture` | fn() -> state |  | Midas' Back button: remember where the tab is. |
| `tab.nav.Restore` | fn(state) |  | Go back there. |
| `tab.nav.Title` | fn(state) -> string | 80 | The label of the Back button. |
| `tab.scan.keys` | fn() -> list of item ids | 500 | Required with `scan`: what the Quick Scan button scans on this tab (modern auction house). Plain item ids; more are cut. |
| `tab.scan.shown` | fn() -> boolean |  | Whether the button shows. |
| `tab.scan.btn`, `tab.scan.tip` | string | 24, 200 | Button text and tooltip. |

### tile (API 4)

| Field | Type | Limit | Notes |
|---|---|---|---|
| `tile.title` | string | 24 | Default: the module's name. Shown as written. |
| `tile.sizes` | list | 1-3 of `1`/`"S"`, `2`/`"M"`, `3`/`"L"` | The widths the tile allows (a third, two thirds, the whole row), each once. Default: all three. |
| `tile.size` | 1-3 or `"S"`/`"M"`/`"L"` | one of `sizes` | The width before the player picks one. Default: the smallest. |
| `tile.tall` | boolean |  | A tall tile makes its row a tall row. Tall rows share the height the panel has left, each at least as tall as the bottom row at the smallest window size; other rows are as tall as the top row of the Start page. |
| `tile.Build` | fn(frame, ui) |  | Required. Once, the first time the tile is on the page. `frame` is the body below the title row. |
| `tile.Refresh` | fn(frame, width, height) |  | Every fill of the Start page while the tile is on it; `width` and `height` of the body in pixels. |

### settings

| Field | Type | Limit | Notes |
|---|---|---|---|
| `settings.group.name` | string | 40 | Default: the module's name. Not a name of Midas. The group's id is `<id>.module`. |
| `settings.group.blurb` | string | 600 | The line under the group name. |
| `settings.options` | list | 64 | The options, fields below. |

### settings.options[n]

| Field | Type | Limit | Notes |
|---|---|---|---|
| `id` | string | `^[a-z0-9_]+$`, 24 | Required, unique in the module. Becomes `<module id>.<id>`. |
| `kind` | string |  | Required: `switch`, `seg`, `slider` or `button`. |
| `title`, `sec` | string | 80 | Title; `sec` starts a sub-heading. |
| `desc` | string | 600 | The line under the title. |
| `btn`, `minL`, `maxL` | string | 24 | A button's caption; labels at the ends of a slider. |
| `badge` | string | 12 | A small label beside the title. |
| `cmd` | string | 80 | The matching command, shown in the row. |
| `def` | value |  | Default: boolean (switch), a key of `opts` (seg), a number from `min` to `max` (slider); not for a button. Changed and Reset compare and use it. |
| `get` | fn() -> value |  | Required except for a button. |
| `set` | fn(value) |  | Required except for a button. |
| `run` | fn() |  | Required for a button. |
| `opts` | list of `{ key = ..., label = ... }` | 1-12, label 24 | Required for `seg`. Named fields; `label` required. Keys are strings or numbers, each once. |
| `min`, `max` | number | finite, `min < max` | Required for `slider`. |
| `fmt` | fn(value) -> string |  | How a slider shows its value. |
| `live` | fn(value) |  | Called while a slider moves. |
| `tags` | string or list | 24 x 40 | Search words. |
| `help` | list of strings | 8 x 600 | Paragraphs of the option's help tip. |
| `parent` | string |  | The id of an option of this module listed before; shown indented under it. |
| `confirm`, `sub`, `noReset` | boolean |  | Ask twice; indent; not touched by Reset all. |
| `status`, `btnShown`, `changed`, `hidden`, `reset` | fn |  | Status text of the row; button shown; counts as changed; row hidden; reset of your own. |

### help[n]

| Field | Type | Limit | Notes |
|---|---|---|---|
| `help` | list | 64 | Entries in the Help topic Tabs, in a section named after the module. |
| `id` | string | `^[a-z0-9_]+$`, 24 | Required, unique. Becomes `<module id>.<id>`. |
| `title` | string | 80 | Required. No `\|` in the title of a `cmd` entry. |
| `body` | string or fn() -> string | 4000 | A function is called when the entry is drawn; its text is cut to 4000. |
| `kind` | string |  | `article` (default): the title with the body below it. `term` and `key`: a row with the title in a left column and the body beside it. `cmd`: the same row with the title in the accent color; a click on the row puts the title into the chat line. |
| `cmd` | string | 80 | No `\|`. |
| `badge` | string | 12 |  |
| `tags` | string or list | 24 x 40 | Search words. |
| `go` | list of `{ label, target }` | 4, label 40 | Links under the entry. Each link by position `{ "Label", target }` or with named fields `{ label = ..., target = ... }`. Shown under `article` entries only. |
| `target` | see notes |  | A function; `{ tab = "<module id or tab name>" }` (1-24 characters); `{ setting = "<option id of this module>" }`; `{ cmd = "/..." }` (80, starts with `/`, no `\|`); `"@<entry id of this module>"`. |

### slash, itemMenu, events

| Field | Type | Limit | Notes |
|---|---|---|---|
| `slash` | list | 8 | Commands under `/midas`. |
| `slash[n].verb` | string | 40 | Required: the module's `id` or `<id>-<word>` (word `^[a-z0-9_]+$`). |
| `slash[n].help` | string | 200 | One line in `/midas help`; no `\|`, no line break. |
| `slash[n].run` | fn(rest) |  | Required. `rest` is the text after the verb. Returning `false` means "not mine": Midas prints Unknown command and the list. |
| `itemMenu` | list | 8 | Rows in Midas' right-click menu of an item, under a line with the module's name. |
| `itemMenu[n].label` | string | 40 | Required. |
| `itemMenu[n].shown` | fn(item) -> boolean |  | Whether the row shows; an error hides it. |
| `itemMenu[n].run` | fn(item) |  | Required. `item` is an itemKey. |
| `events` | table | 24 | `{ EVENT_NAME = fn(payload) }` for the events below. The function gets the payload only, as a copy. |

### Limits and text rules

| Topic | Rule |
|---|---|
| Modules per session | 32; the 33rd is refused with `limit`. Refused calls do not count. |
| Errors | 10 errors of a module stop it for the session; `/midas modules reset <id>` starts it again. |
| Item menu | At most 24 module rows in one item menu, all modules together. |
| Texts | Valid UTF-8, at most the given number of characters and 4 bytes per character. Too long or empty: `long`. Not UTF-8: `value`. In these fields a `\|` is shown as it is: no color, texture or link codes. Text you set on your own widgets with `SetText` is shown as you set it. |
| Names of Midas | Refused as `id`, `name`, `tab.label` and `settings.group.name` (any case, spaces trimmed): `ui`, `tip`, `ah`, `chart`, `fair`, `feat`, `share`, `adv`, `Interface`, `Tooltips`, `Auction house`, `Charts`, `Fair price`, `Features`, `Data sharing`, `Advanced`, `Start`, `Watchlist`, `Net Worth`, `Trades`, `Ledger`, `Ledger (beta)`, `Crafting`, `Crafting (beta)`, `Settings`, `Help`, `More`, `Midas`, `The window`. |
| Commands of Midas | Refused as `id` (`reserved`): `alerts`, `api`, `auto`, `band`, `commprobe`, `commstatus`, `config`, `datalink`, `discord`, `help`, `history`, `import`, `ingest`, `keys`, `ledger`, `lines`, `market`, `modules`, `news`, `options`, `perf`, `prices`, `prune`, `quick`, `realmmerge`, `realms`, `scan`, `scanbtn`, `sells`, `set`, `settings`, `share`, `status`, `sync`, `syncstatus`, `tabs`, `tiles`, `timer`, `trades`, `tree`, `trust`, `ttchart`, `vendor`, `vicinity`, `worth`. Later Midas versions may add commands: pick an id with a word of your own, such as `myname_prices`. |
| Other fields | Unknown fields are ignored; `itemPages` is reserved and ignored. Fields are read raw: a metatable of your table is not used. The table is copied at registration; functions stay references. |

### Refusals

`RegisterModule` returns `false, err, field`; `field` names the place, for example `"tab.label"` or `"settings.options[2].def"`. Midas prints nothing: print them yourself.

| err | Meaning |
|---|---|
| `desc` | The argument is not a table. |
| `id` | `id` missing or malformed; an option or help entry id malformed. |
| `reserved` | The id, name, tab label or group name is one of Midas' own, or the id is a `/midas` command. |
| `duplicate` | The id is taken this session; or an option, entry, verb, seg key or tile size twice. |
| `limit` | 32 modules this session. |
| `api` | `api` is higher than this Midas offers. |
| `type` | A field of the wrong type. |
| `missing` | A required field is missing, or `tile.sizes` is an empty list. |
| `long` | A text over its limit, or empty. |
| `many` | More entries than allowed. |
| `kind` | Unknown option or entry kind; `seg` without `opts` or with an empty list; `slider` without `min < max`. |
| `value` | A value out of range: `def`, a link target, `parent`, a tile size, an `api` that is not a whole number of 1 or more, a number that is not finite, a text that is not UTF-8, a `\|` or line break in a command text. |
| `verb` | A verb outside the module's name space. |
| `event` | An unknown event name. |

## MidasAPI functions

`item` is an item id, an item link or an itemKey (`"1529"`, or `"gr:<id>:<suffix>"` for gear with a random suffix). Prices are copper. Getters return `nil` without data, and returned tables are copies. The first column is the API version that brought the function; check newer ones with `MidasAPI.Has`. A table written `{ a, b }` here has the named fields `a` and `b` (read `t.a`, `t.b`); a list of them is written `{ { a, b } }`.

| API | Function | Returns | Notes |
|---|---|---|---|
| 1 | `MidasAPI.GetFairPrice(item)` | copper or nil | Fair price. |
| 1 | `MidasAPI.GetCurrentPrice(item)` | copper or nil | Current price. |
| 1 | `MidasAPI.GetQuickSellPrice(item)` | copper or nil | Quick sell price. |
| 1 | `MidasAPI.GetSellOdds(item, ask?)` | 0..1 or nil | Chance that one 48 h auction at `ask` sells; without `ask` at the current price. |
| 1 | `MidasAPI.GetScore(item)` | number or nil | Opportunity score (for ranking). |
| 1 | `MidasAPI.GetMarketInfo(item)` | table or nil | `{ itemKey, fair, current, quick, median, min, max, floor7, base, odds, oddsAtFair, oddsAtQuick, score, margin, confidence, delta, avgQty, days, lastDay, lastSeen, liquidity, soldPerDay }` |
| 1 | `MidasAPI.GetHistory(item, days?)` | list or nil | Daily prices `{ day, time, low, qty }`, oldest first; `days` keeps the last N days. |
| 1 | `MidasAPI.GetTradeStats(item)` | table or nil | Your record: `{ itemKey, sold, expired, sellThrough, avgBuyPrice, boughtUnits, medianSellPrice, soldListings, soldPerDay, sellability, sellRate }` |
| 1 | `MidasAPI.GetDepth(item)` | table or nil | Offer book of the newest scan: `{ ts, units, listed, auctions, levels = { { price, qty, auctions, cum } } }`, cheapest 20 prices. |
| 1 | `MidasAPI.GetDepthSnapshot()` | table or nil | The whole newest offer book: `{ ts, market, items = { [itemID] = { auctions, listed, levels } } }` |
| 1 | `MidasAPI.GetLastScanRows()` | table or nil | Rows of the newest price scan this session: `{ ts, depth = false, market, items = { [itemID] = { low, qty } } }`; nil once a full scan followed. |
| 1 | `MidasAPI.GetItemKeys()` | list | Every archive key of this realm (a copy; do not call it on every redraw). |
| 1 | `MidasAPI.GetNetWorth()` | table or nil | `{ total, money, items, auctions, graveyard, graveyardCount, characters, graveyardChars }` |
| 1 | `MidasAPI.GetLastScanDay()` | day or nil | Midas day index (days since 2020-01-01). |
| 1 | `MidasAPI.GetLastScanTime()` | epoch or nil | Your last full scan. |
| 1 | `MidasAPI.GetVersion()` | version, API_VERSION | For example `"1.4.0", 4`. |
| 1 | `MidasAPI.IsReady()` | boolean | false before login. |
| 1 | `MidasAPI.RegisterCallback(event, fn)` | boolean | `fn(event, payload)` after the event; errors are trapped. For modules the `events` field is simpler. |
| 1 | `MidasAPI.UnregisterCallback(event, fn)` |  |  |
| 1 | `MidasAPI.RegisterImportSource(def)` | ok, err | Feed your addon's price history into Midas: `def = { name, Available, Ready, Fingerprint, Keys, Rows }`. |
| 1 | `MidasAPI.API_VERSION` | number | 4 in Midas 1.4.0. |
| 2 | `MidasAPI.Has(feature)` | boolean | true when this Midas offers the feature (names below). |
| 2 | `MidasAPI.GetMarket()` | table or nil | This character's auction house: `{ client, region, realm, faction, ruleset }` |
| 2 | `MidasAPI.GetIntraday(item, hours?)` | list or nil | Your own scans `{ time, day, low, qty }`, oldest first, a short tail of the last days; plain item ids only. |
| 2 | `MidasAPI.GetLivePrice(item)` | table or nil | Newest price the auction house showed after your last full scan: `{ low, qty, time, day, listed, current }` |
| 2 | `MidasAPI.GetServerInfo()` | table or nil | Server prices (midasmarket.app, Midas Companion): `{ enabled, app, checked, market, time, itemCount }` |
| 2 | `MidasAPI.GetServerIntraday(item, hours?)` | list or nil | Server prices per time bucket `{ time, day, low, qty, from, to }`, up to 7 days; plain item ids only. |
| 2 | `MidasAPI.GetWatchlist()` | table or nil | `{ items = { { itemKey, group } }, groups = { "name", ... } }` |
| 2 | `MidasAPI.IsWatched(item)` | boolean |  |
| 2 | `MidasAPI.GetAlerts()` | table or nil | `{ [itemKey] = { below, above, belowFired, aboveFired, belowAt, aboveAt } }` |
| 2 | `MidasAPI.GetCraftCost(item)` | table or nil | Cost to make one: `{ now, fair, complete, spellID, yield }` |
| 3 | `MidasAPI.GetServerHistory(item, days?)` | list or nil | Server daily prices `{ day, time, low, qty }`; plain item ids only; nil while server prices are off. |
| 3 | `MidasAPI.GetScanState()` | table or nil | `{ active, kind, frac, label, ahOpen, cooldown }`; `kind` is `"full"`, `"quick"` or `"price"`. |
| 3 | `MidasAPI.RequestScan(kind?, items?)` | ok, reason | Start a scan like the Scan button: `"full"` (default), `"quick"` (up to 500 item ids) or `"price"`. Reasons: `invalid`, `unsupported`, `closed`, `busy`, `cooldown`, `fresh`, `empty`. Call it on a click. |
| 3 | `MidasAPI.RegisterModule(desc)` | true, or false, err, field | Fields above. API 4 adds `tile`. |

### Fields of GetMarketInfo

Prices are copper; the daily low is the cheapest buyout of a day.

| Field | Meaning |
|---|---|
| `itemKey` | The item in key form: `"1529"`, or `"gr:<id>:<suffix>"` for gear with a random suffix. |
| `fair` | Fair price: the base, lifted by up to 10% when measured sell odds show that buyers pay more. |
| `current` | The cheapest buyout of the newest scan, or a newer price the auction house showed since. |
| `quick` | Quick sell price: 2% under the lower of `current` and `fair`. |
| `median`, `min`, `max` | Median, lowest and highest daily low of the days with data in the 60 days up to the newest one. |
| `floor7` | Median of the daily lows of the 7 calendar days up to the newest day; with fewer than 2 such days 14 days, then the newest daily low. |
| `base` | Trimmed, recency-weighted average of the daily lows over 14 days: Fair before the sell odds lift it. With fewer than 4 days in that window: `floor7`. |
| `odds`, `oddsAtFair`, `oddsAtQuick` | Estimated chance (0 to 1) that one 48-hour auction sells at `current`, `fair` and `quick`; `nil` without a 7-day floor. |
| `margin` | The upper quartile of the daily lows over the lower quartile, minus 1 (same 60 days): `0.4` is 40%. |
| `confidence` | 0 to 1, from the number of days with data: 0 up to 3 days, 1 from 10 days on. |
| `score` | Opportunity score: `margin` (at most 1.5) times liquidity (average quantity over 20, at most 1) times `confidence`. |
| `delta` | `current` / `fair` - 1: `-0.2` is 20% under Fair. |
| `avgQty` | Average quantity listed on the days with data in the same 60 days. |
| `days` | Number of days with a price, over the whole history. |
| `lastDay` | Midas day index of the newest day with a price (days since 2020-01-01). |
| `lastSeen` | The start of that day as a time (epoch seconds). |
| `liquidity` | `"Fast"`, `"Steady"`, `"Slow"` or `"Illiquid"`, from `avgQty`: at least 300, 100 or 20, or fewer. |
| `soldPerDay` | Your own sold auctions of the item per day, over the last 60 days on this realm (the part your trade log covers); `nil` with fewer than 3 such sales. |

## Events

In a module: `events = { EVENT_NAME = function(payload) ... end }` (payload only, a copy; a payload written `{ a, b }` has the named fields `a` and `b`). With `MidasAPI.RegisterCallback(event, fn)`: `fn(event, payload)`. Events run after the fact; they only read and draw.

| Event | Payload | When |
|---|---|---|
| `SCAN_COMPLETE` | `{ day, items, ts, market, depth }` | Your own scan is stored; `depth = false` for a price scan. |
| `ANALYSIS_COMPLETE` | `{}` | Background analysis finished. |
| `IMPORT_COMPLETE` | `{ source, items, rows }` | Prices of another addon merged. |
| `READY` | `{ version, api }` | Saved data loaded after login; a later registration gets it at once. |
| `SCAN_STARTED` | `{ kind }` | A scan started. |
| `SCAN_PROGRESS` | `{ frac, label, kind }` | At most 4 per second. |
| `SCAN_STOPPED` | `{ kind }` | The scan ended (stored, aborted or failed); always its last event. |
| `PRICE_ALERT` | `{ item, price, limit, below }` | One of your price alerts fired. |
| `TRADE_RECORDED` | `{ kind, item, name, count, gross, fee, net, src, time, day, realm, faction }` | A new entry of your trade record; `kind` is `sold`, `bought`, `returned`, `cancelled`, `outbid`, `given` or `received`. |
| `AH_SHOW` | `{}` | The auction house opened. |
| `AH_CLOSED` | `{}` | The auction house closed. |
| `SERVER_PRICES_LOADED` | `{ time, itemCount }` | Once after READY, when server prices for this market are loaded and switched on. |

## Feature names for MidasAPI.Has

Lower case, compared exactly; unknown names return `false`. Ask for a feature, not for a version number.

| API | Names |
|---|---|
| 1 | `prices`, `history`, `depth`, `scanrows`, `trades`, `networth`, `events`, `import` |
| 2 | `market`, `intraday`, `live`, `server`, `watchlist`, `alerts`, `craftcost`, `ready` |
| 3 | `server.history`, `scan.state`, `scan.request`, `events.scan`, `events.alert`, `events.trade`, `events.ah`, `events.server`, `modules`, `modules.ui` (only while the Midas window, `Midas_UI`, is loaded) |
| 4 | `tiles` |

## MidasAPI.UI

The widgets of the Midas window, global as `MidasAPI.UI` while `Midas_UI` is loaded, and handed to `Build` as `ui`. Read-only. Every function checks its arguments and raises a Lua error at the caller on a wrong one. Texts you pass follow the text rules above; text you set later with `SetText` is shown as you set it. Not offered: the chart of Midas (use `OpenChart`).

| Function | Returns | Notes |
|---|---|---|
| `API_VERSION` | `1` | Version of the widget kit, separate from `MidasAPI.API_VERSION`. |
| `Text(parent, size?, color?, weight?)` | FontString | size `"h1"`, `"h2"`, `"body"`, `"small"`, `"tiny"` or 6-40; color a key of `Colors()`; weight `"regular"`, `"medium"`, `"semi"`. |
| `Surface(parent, fill?, border?)` | Frame | A flat card; color keys. |
| `Button(parent, label, width?, height?)` | Button | label required (80, may be empty); width and height 1-2000; `.text` is the label; set `OnClick` yourself. |
| `Chip(parent, height?, compact?)` | Button | height 1-200; `chip:Set(label?, extra?, color?, noArrow?)` returns the width; label 80, extra 40. |
| `Checkbox(parent, label?, onToggle?)` | Button | label 80; `:SetChecked(v)`, `.checked`; `onToggle(checked)`. |
| `Segment(parent, options, onSelect?)` | seg | 1-12 `{ key = ..., label = ... }` (named fields), label 40; `seg.frame`, `seg:Select(key)`; `onSelect(key)`. |
| `Input(parent, width?, height?, placeholder?, onChanged?)` | Frame | width 1-2000, height 1-200, placeholder 80; `.edit` is the edit box; `onChanged(text)`. |
| `Slider(parent, width, min, max, onChange?)` | Frame | width 20-2000; whole numbers, `min < max`, at most 1000000 steps; `:Set(v)`, `.value`; `onChange(value, done)`. |
| `Scrollbar(parent)` | scrollFrame, content | Fills `parent` (14 px on the right for the bar); put rows into `content` and set its height. |
| `HelpTip(owner, title?, lines?, anchor?)` | owner | A hover tooltip; title 80, up to 20 lines of 600; anchor such as `"ANCHOR_RIGHT"`. |
| `Colors()` | table | A copy: `bg0 bg1 bg2 border borderlt accent green red blue teal mint purple neutral text sub muted`, each `{ r, g, b, a }` by position and by name. |
| `Money(copper, plain?)` | string | `"12g 05s"`, gold tinted unless `plain`. |
| `ItemName(item)` | string or nil |  |
| `ShowItemTip(owner, item)`, `HideTip()` |  | The item tooltip beside the Midas window. |
| `ItemMenu(item)` | boolean | Midas' right-click menu of the item; true when it is shown. |
| `OpenChart(item)` | boolean | The item on the Charts tab; true when it is shown after the call. |
| `OpenTab(name)` | boolean | A module tab by its id or a tab of Midas by name: `Start`, `Watchlist`, `Net Worth`, `Trades`, `Ledger`, `Charts`, `Crafting`, `Settings`, `Help`. |
| `RequestRefresh()` |  | A redraw of the open tab soon. |

## Versioning

- Ask for a feature with `MidasAPI.Has(name)` before you use it, not for a version number. Unknown names return `false`.
- Set `api` in your table to the lowest version your module needs. A Midas that is too old refuses it with `api`.
- The widget kit has a version of its own, `MidasAPI.UI.API_VERSION` (1). Check it in `Build` before you use a widget function that came later.
- A Midas without the module interface has no `MidasAPI.Has("modules")`, and a Midas before version 2 has no `MidasAPI.Has` at all. The first line of every example covers both.
- Only what this page and the reference name is part of the promise. Other tables, frames and functions of Midas can change in any version.
