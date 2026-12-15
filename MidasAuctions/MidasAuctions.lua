local MODULE_ID = "midas_auctions"
local MODULE_NAME = "Auctions"
local ROW_HEIGHT = 24
local GROUP_HEIGHT = 24
local TIME_COLUMN_WIDTH = 62
local CANCEL_COLUMN_WIDTH = 18
local ACTIVE_COLUMN_WIDTH = 44
local TIME_BAND_MAX = { 30 * 60, 2 * 3600, 12 * 3600, 48 * 3600 }
local refreshTab
local flushTabRefresh
local MARKET_BATCH_SIZE = 100
local scanRevision = 0
local bagRevision = 0
local auctionGroups
local modernAH = C_AuctionHouse ~= nil and C_AuctionHouse.ReplicateItems ~= nil
  and _G.QueryAuctionItems == nil
  and not (IsUsingLegacyAuctionClient and IsUsingLegacyAuctionClient())
local interfaceVersion = GetBuildInfo and select(4, GetBuildInfo()) or 0
local foreverClient = interfaceVersion >= 16000 and interfaceVersion < 17000
local foreverDepositRates = { 5, 20, 60 }
local auctionHouseOpen = false
local auctionSupportsCopper = false
local legacyAuctionIndices = {}
local cancelDialog = "MIDAS_AUCTIONS_CONFIRM_CANCEL"
local auctionCut = 0.05
local captureAuctions
local cancelSavedAuction
local captureMailbox
local mailboxOpen, mailboxRefreshAt, previousInbox
local cancelledAuctions = {}
local recordPostedAuction
local updateMarket
local handleMarketEvent
local marketQuotes = {}
local undercutQuotes = {}
local undercutScan
local marketErrors = {}
local marketRequest
local postingGroup
local showPostFeedback
local POST_RESPONSE_TIMEOUT = 15
local POST_CONFIRMATION_TIMEOUT = 60
local postedRefreshes = {}
local nextOwnedQuery = 0
local ownedQueryPending = false
local ownedReloadAt
local nextMarketQuery = 0
local lastMarketQuery = {}
local sendingLegacySearch = false
local OWNED_REFRESH_INTERVAL = 10
local SELECTED_REFRESH_INTERVAL = 5
local AUTO_UNDERCUT_INTERVAL = 10
local MARKET_STALE_AFTER = 20
local COIN_ICONS = {
  gold = "Interface\\MoneyFrame\\UI-GoldIcon",
  silver = "Interface\\MoneyFrame\\UI-SilverIcon",
  copper = "Interface\\MoneyFrame\\UI-CopperIcon",
}

local function searchConflictsWithMidasScan()
  local api = _G.MidasAPI
  local scan = api and api.Has and api.Has("scan.state") and api.GetScanState and api.GetScanState()
  -- Modern full scans use a separate snapshot. Quick and price scans use
  -- search buffers, as do full scans on the legacy Auction House.
  return scan and scan.active and (not modernAH or scan.kind ~= "full")
end

local function isNeutralAuctionHouse()
  -- The game exposes the auctioneer's faction through the interacted NPC.
  -- Do not infer the AH type from the player's zone: neutral AHs occupy only
  -- small parts of otherwise faction-mixed zones.
  return UnitExists and UnitFactionGroup and UnitExists("npc")
    and UnitFactionGroup("npc") == "Neutral" or false
end

local function updateAuctionCut()
  auctionCut = isNeutralAuctionHouse() and 0.15 or 0.05
end

local function netProceeds(gross)
  gross = tonumber(gross) or 0
  if gross <= 0 then return 0 end
  return gross - math.floor(gross * auctionCut)
end

local function formatCopper(copper)
  copper = math.max(0, math.floor(tonumber(copper) or 0))
  local gold = math.floor(copper / 10000)
  local silver = math.floor(copper / 100) % 100
  local copperPart = copper % 100
  if gold > 0 then return gold .. "g " .. string.format("%02d", silver) .. "s " .. string.format("%02d", copperPart) .. "c" end
  if silver > 0 then return silver .. "s " .. string.format("%02d", copperPart) .. "c" end
  return copperPart .. "c"
end

local function requestAuctions()
  local now = GetTime()
  if not auctionHouseOpen or marketRequest or now < (ownedReloadAt or nextOwnedQuery) then return end
  if modernAH then
    if not C_AuctionHouse.QueryOwnedAuctions then return end
    if C_AuctionHouse.IsThrottledMessageSystemReady
      and not C_AuctionHouse.IsThrottledMessageSystemReady() then return end
    nextOwnedQuery = GetTime() + OWNED_REFRESH_INTERVAL
    ownedQueryPending = false
    local sent = pcall(C_AuctionHouse.QueryOwnedAuctions, {})
    if not sent and ownedReloadAt then
      ownedReloadAt = now + 1
      return
    end
  elseif type(GetOwnerAuctionItems) == "function" then
    if searchConflictsWithMidasScan() then return end
    nextOwnedQuery = GetTime() + OWNED_REFRESH_INTERVAL
    ownedQueryPending = false
    GetOwnerAuctionItems()
  else
    return
  end
  ownedReloadAt = nil
  nextMarketQuery = math.max(nextMarketQuery, GetTime() + 1)
end

local auctionEvents = CreateFrame("Frame")
local function safeRegister(event)
  pcall(auctionEvents.RegisterEvent, auctionEvents, event)
end
safeRegister("AUCTION_HOUSE_SHOW")
safeRegister("AUCTION_HOUSE_CLOSED")
local ownedUpdateEvent = modernAH and "OWNED_AUCTIONS_UPDATED" or "AUCTION_OWNED_LIST_UPDATE"
safeRegister(ownedUpdateEvent)
safeRegister("GET_ITEM_INFO_RECEIVED")
safeRegister("BAG_UPDATE_DELAYED")
safeRegister("BANKFRAME_OPENED")
safeRegister("PLAYERBANKSLOTS_CHANGED")
safeRegister("MAIL_SHOW")
safeRegister("MAIL_INBOX_UPDATE")
safeRegister("MAIL_CLOSED")
if modernAH then
  safeRegister("ITEM_SEARCH_RESULTS_UPDATED")
  safeRegister("ITEM_SEARCH_RESULTS_ADDED")
  safeRegister("COMMODITY_SEARCH_RESULTS_UPDATED")
  safeRegister("COMMODITY_SEARCH_RESULTS_ADDED")
  safeRegister("AUCTION_HOUSE_NEW_RESULTS_RECEIVED")
  safeRegister("AUCTION_HOUSE_AUCTION_CREATED")
  safeRegister("AUCTION_HOUSE_POST_ERROR")
  safeRegister("AUCTION_CANCELED")
else
  safeRegister("AUCTION_ITEM_LIST_UPDATE")
end
auctionEvents:SetScript("OnEvent", function(_, event, ...)
  if event == "AUCTION_HOUSE_SHOW" then
    auctionHouseOpen = true
    auctionSupportsCopper = false
    if modernAH and C_AuctionHouse.SupportsCopperValues then
      local ok, supported = pcall(C_AuctionHouse.SupportsCopperValues)
      auctionSupportsCopper = ok and supported
    end
    bagRevision = bagRevision + 1
    ownedQueryPending = true
    nextOwnedQuery = GetTime() + (modernAH and 1 or 0.1)
    marketQuotes, lastMarketQuery, marketRequest = {}, {}, nil
    undercutQuotes, undercutScan = {}, nil
    marketErrors = {}
    nextMarketQuery = nextOwnedQuery
    auctionGroups = nil
    updateAuctionCut()
    if refreshTab then refreshTab() end
    if C_Timer and C_Timer.After then
      C_Timer.After(modernAH and 1 or 0.1, function()
        if auctionHouseOpen and ownedQueryPending then requestAuctions() end
      end)
    else
      nextOwnedQuery = GetTime()
      requestAuctions()
    end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    auctionHouseOpen = false
    ownedReloadAt = nil
    legacyAuctionIndices = {}
    if StaticPopup_Hide then StaticPopup_Hide(cancelDialog) end
    ownedQueryPending = false
    marketRequest, postingGroup, postedRefreshes = nil, nil, {}
    if showPostFeedback then showPostFeedback() end
    undercutScan = nil
    if refreshTab then refreshTab() end
  elseif event == ownedUpdateEvent then
    if not auctionHouseOpen then return end
    nextOwnedQuery = GetTime() + OWNED_REFRESH_INTERVAL
    ownedQueryPending = false
    if captureAuctions then captureAuctions() end
    if refreshTab then refreshTab() end
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    if not auctionHouseOpen then return end
    local posted = postingGroup
    postingGroup = nil
    ownedReloadAt = GetTime()
    if posted then
      recordPostedAuction(posted, ...)
      showPostFeedback("success", "Posted " .. posted.auction.count .. " × " .. posted.auction.name .. ".")
      if posted.searchKey then postedRefreshes[posted.searchKey] = posted.group end
      bagRevision = bagRevision + 1
      if refreshTab then refreshTab() end
    end
    requestAuctions()
  elseif event == "AUCTION_HOUSE_POST_ERROR" then
    if postingGroup then
      postingGroup = nil
      showPostFeedback("error", "Posting failed. Check the Auction House message.")
    end
  elseif event == "AUCTION_CANCELED" then
    cancelSavedAuction(...)
    if auctionHouseOpen then ownedReloadAt = GetTime() end
  elseif event == "MAIL_SHOW" then
    mailboxOpen, previousInbox = true, nil
  elseif event == "MAIL_INBOX_UPDATE" then
    -- Let the inbox and the player's gold balance settle before comparing them.
    if mailboxOpen and not previousInbox then
      captureMailbox()
    elseif mailboxOpen and not mailboxRefreshAt then
      mailboxRefreshAt = GetTime() + 0.1
    end
  elseif event == "MAIL_CLOSED" then
    mailboxOpen, mailboxRefreshAt, previousInbox = false, nil, nil
    if refreshTab then refreshTab() end
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    bagRevision = bagRevision + 1
    if refreshTab then refreshTab() end
  elseif event == "BAG_UPDATE_DELAYED" then
    bagRevision = bagRevision + 1
    if refreshTab then refreshTab() end
  elseif event == "BANKFRAME_OPENED" or event == "PLAYERBANKSLOTS_CHANGED" then
    if refreshTab then refreshTab() end
  elseif handleMarketEvent then
    handleMarketEvent(event, ...)
  end
end)

local function auctionCount()
  if modernAH then
    local count = C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions()
    return tonumber(count) or 0
  end
  if type(GetNumAuctionItems) ~= "function" then return 0 end
  local batch, total = GetNumAuctionItems("owner")
  return math.max(tonumber(batch) or 0, tonumber(total) or 0)
end

local function readAuction(index, ui)
  if modernAH then
    local info = C_AuctionHouse.GetOwnedAuctionInfo and C_AuctionHouse.GetOwnedAuctionInfo(index)
    if not info then return nil end
    local sold = tonumber(info.status) == 1
    local quantity = tonumber(info.quantity) or (sold and 0 or 1)
    local itemID = info.itemKey and info.itemKey.itemID
    local item = info.itemLink or itemID
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    local name, _, quality
    if item and getItemInfo then name, _, quality = getItemInfo(item) end
    if not name and item and ui and type(ui.ItemName) == "function" then
      local ok, resolved = pcall(ui.ItemName, item)
      if ok then name = resolved end
    end
    local isCommodity
    if (not name or (not sold and quantity > 1)) and info.itemKey and C_AuctionHouse.GetItemKeyInfo then
      local ok, keyInfo = pcall(C_AuctionHouse.GetItemKeyInfo, info.itemKey)
      if ok and type(keyInfo) == "table" then
        name = name or keyInfo.itemName
        isCommodity = keyInfo.isCommodity
      end
    end
    if not name and itemID and C_Item and C_Item.RequestLoadItemDataByID then
      pcall(C_Item.RequestLoadItemDataByID, itemID)
    end
    if quality == nil and itemID and C_Item and C_Item.GetItemQualityByID then
      quality = C_Item.GetItemQualityByID(itemID)
    end
    local bid, buyout = tonumber(info.bidAmount) or 0, tonumber(info.buyoutAmount) or 0
    local auctionID = tonumber(info.auctionID)
    local price, unitPrice = 0, 0
    if sold then
      price = bid > 0 and bid or buyout
    elseif quantity == 1 or isCommodity == false then
      price = buyout
      if quantity > 0 then unitPrice = math.floor(price / quantity) end
    elseif isCommodity then
      unitPrice, price = buyout, buyout * quantity
    end
    return {
      name = name or (itemID and ("Item " .. itemID)) or "Unknown item",
      quality = tonumber(quality),
      key = info.itemLink or itemID or name,
      auctionID = auctionID and auctionID > 0 and auctionID or nil,
      itemID = itemID,
      auctionItemKey = info.itemKey,
      link = info.itemLink,
      marketKey = info.itemLink or itemID,
      count = quantity,
      price = price,
      unitPrice = unitPrice,
      sold = sold,
      timeLeft = info.timeLeft,
      timeLeftSeconds = info.timeLeftSeconds,
    }
  end

  if type(GetAuctionItemInfo) ~= "function" then return nil end

  local name, _, count, quality, _, _, _, _, _, buyoutPrice, bidAmount,
    _, _, _, _, saleStatus, itemID =
    GetAuctionItemInfo("owner", index)

  local sold = tonumber(saleStatus) == 1 or tonumber(count) == 0
  local bid, buyout = tonumber(bidAmount) or 0, tonumber(buyoutPrice) or 0
  local price = sold and bid > 0 and bid or buyout

  local link = type(GetAuctionItemLink) == "function" and GetAuctionItemLink("owner", index) or nil
  itemID = tonumber(itemID) or (link and tonumber(link:match("|Hitem:(%d+)")))
  if not name and link then
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    if getItemInfo then
      local resolvedName, _, resolvedQuality = getItemInfo(link)
      name, quality = resolvedName, quality or resolvedQuality
    end
  end
  if not name and itemID and ui and type(ui.ItemName) == "function" then
    local ok, resolved = pcall(ui.ItemName, itemID)
    if ok then name = resolved end
  end
  if not name and itemID and C_Item and C_Item.RequestLoadItemDataByID then
    pcall(C_Item.RequestLoadItemDataByID, itemID)
  end
  return {
    name = name or "Unknown item",
    quality = tonumber(quality),
    key = link or itemID or name,
    itemID = itemID,
    link = link,
    marketKey = link or itemID,
      count = tonumber(count) or 1,
    price = tonumber(price) or 0,
      unitPrice = (tonumber(count) or 0) > 0 and math.floor((tonumber(price) or 0) / tonumber(count))
        or (tonumber(price) or 0),
    sold = sold,
    bidAmount = bid,
    timeLeft = type(GetAuctionItemTimeLeft) == "function" and GetAuctionItemTimeLeft("owner", index) or nil,
  }
end

local function currentCharacter()
  local name = UnitName and UnitName("player") or "Unknown"
  local realm = GetRealmName and GetRealmName() or "Unknown realm"
  return tostring(name) .. " - " .. tostring(realm), tostring(name), tostring(realm)
end

local function cancelTarget(auction)
  if not auctionHouseOpen or auction.sold or auction.characterKey ~= currentCharacter() then return end
  if modernAH then
    local id = auction.auctionID
    if id and id > 0 and C_AuctionHouse.CancelAuction and C_AuctionHouse.CanCancelAuction
      and C_AuctionHouse.CanCancelAuction(id) then
      local cost = C_AuctionHouse.GetCancelCost and C_AuctionHouse.GetCancelCost(id)
      return id, tonumber(cost)
    end
    return
  end

  local index = legacyAuctionIndices[auction]
  if not index or not CancelAuction or not CanCancelAuction or not CanCancelAuction(index) then return end
  local live = readAuction(index)
  if not live or live.sold or live.key ~= auction.key or live.count ~= auction.count
    or live.price ~= auction.price or live.bidAmount ~= auction.bidAmount then return end
  local rate = tonumber(AUCTION_CANCEL_COST)
  return index, rate and math.floor(live.bidAmount * rate / 100)
end

if StaticPopupDialogs then
  StaticPopupDialogs[cancelDialog] = {
    text = "Cancel your auction for %s?\n%s",
    button1 = "Cancel auction",
    button2 = "Keep auction",
    timeout = 0,
    hideOnEscape = true,
    showAlert = true,
    OnAccept = function(_, data)
      local target, cost = cancelTarget(data.auction)
      if target ~= data.target or cost ~= data.cost then
        print("Midas Auctions: This listing changed. Choose it again from the refreshed auction list.")
        return
      end
      ownedReloadAt = GetTime() + 1
      if modernAH then
        C_AuctionHouse.CancelAuction(target)
      else
        -- Owner indices can shift after a cancellation.
        legacyAuctionIndices = {}
        CancelAuction(target)
      end
      if refreshTab then refreshTab() end
    end,
  }
end

local function confirmCancelAuction(auction)
  local target, cost = cancelTarget(auction)
  if not target then
    print("Midas Auctions: This listing is no longer available to cancel. Refresh the auction list and try again.")
    return
  end
  local label = string.format("%d × %s", auction.count or 0, auction.name)
  if auction.price and auction.price > 0 then
    label = label .. " (" .. formatCopper(auction.price) .. ")"
  end
  local warning = "The auction deposit will be forfeited."
  if cost and cost > 0 then
    warning = warning .. " Cancellation fee " .. formatCopper(cost) .. "."
  elseif cost == nil then
    warning = warning .. " A cancellation fee may also apply."
  end
  StaticPopup_Show(cancelDialog, label, warning, { auction = auction, target = target, cost = cost })
end

local function playerFaction()
  return UnitFactionGroup and UnitFactionGroup("player") or nil
end

local function itemLinkPayload(link)
  return type(link) == "string" and link:match("|H(item:[^|]+)|h") or nil
end

local function itemSuffix(link)
  local payload = itemLinkPayload(link) or ""
  return tonumber(payload:match("^item:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:([^:]*)")) or 0
end

local function auctionClock()
  return GetServerTime and GetServerTime() or time()
end

local function auctionExpiry(auction, group)
  if not auction then return end
  if auction.sold and auction.payoutAt then return auction.payoutAt, true end
  if auction.postedExpiry then return auction.postedExpiry, false end
  if not group.capturedAt or group.capturedAt <= 0 then return end
  local seconds = tonumber(auction.timeLeftSeconds)
  if seconds and seconds >= 0 then return group.capturedAt + seconds, false end
  if auction.sold then return end
  local band = tonumber(auction.timeLeft)
  if not band then return end
  local maximum = TIME_BAND_MAX[group.modernSnapshot and band + 1 or band]
  if maximum then return group.capturedAt + maximum, true end
end

local function remainingText(expires, estimated, now, sold, delivered)
  if delivered then return "Delivered" end
  if not expires then return "" end
  local seconds = math.max(0, math.ceil(expires - now))
  if seconds == 0 then return sold and "Mail due" or "Elapsed" end
  local prefix = estimated and "≤" or ""
  if seconds < 60 then return prefix .. seconds .. "s" end
  local minutes = (estimated and math.ceil or math.floor)(seconds / 60)
  if minutes < 60 then return prefix .. minutes .. "m" end
  return string.format("%s%dh %02dm", prefix, math.floor(minutes / 60), minutes % 60)
end

local function ownedSnapshots()
  if not MidasAuctionsDB then MidasAuctionsDB = {} end
  if type(MidasAuctionsDB.characters) ~= "table" then MidasAuctionsDB.characters = {} end
  return MidasAuctionsDB.characters
end

local function saleKey(auction, occurrences)
  if auction.auctionID and auction.auctionID > 0 then
    local id = tostring(auction.auctionID)
    occurrences[id] = (occurrences[id] or 0) + 1
    -- Multiple sold rows can refer to the same original listing.
    return occurrences[id] == 1 and id or (id .. ":" .. occurrences[id])
  end
  local signature = table.concat({ tostring(auction.key or auction.name), auction.price or 0, auction.count or 0 }, "\031")
  occurrences[signature] = (occurrences[signature] or 0) + 1
  return "legacy:" .. signature .. "\031" .. occurrences[signature]
end

local function prepareSale(auction, snapshot)
  if not auction.saleObservedAt then
    auction.saleObservedAt = auction.payoutAt and math.min(auction.payoutAt, snapshot.updated or auction.payoutAt)
      or snapshot.updated
  end
  local seconds = tonumber(auction.timeLeftSeconds)
  if not auction.payoutAt and seconds and seconds >= 0 and tonumber(snapshot.updated) then
    auction.payoutAt = tonumber(snapshot.updated) + seconds
  end
  auction.payoutEstimate = auction.payoutEstimate or netProceeds(auction.price)
end

captureAuctions = function()
  if not auctionHouseOpen then return end
  legacyAuctionIndices = {}
  local characters = ownedSnapshots()
  local key, name, realm = currentCharacter()
  local snapshot = { name = name, realm = realm, faction = playerFaction(), auctions = {},
    updated = auctionClock(), modern = modernAH }
  local previous = characters[key]
  snapshot.mailbox = previous and previous.mailbox
  local settled = previous and previous.settledSales or {}
  local seenIDs, seenSales, occurrences = {}, {}, {}
  local complete = modernAH and C_AuctionHouse.HasFullOwnedAuctionResults
    and C_AuctionHouse.HasFullOwnedAuctionResults()
  snapshot.settledSales = {}
  local total = auctionCount()
  for i = 1, total do
    local auction = readAuction(i)
    if auction and (auction.sold or not cancelledAuctions[auction.auctionID]) then
      auction.characterKey, auction.characterName = key, name
      if auction.auctionID then seenIDs[auction.auctionID] = true end
      if auction.sold then
        local id = saleKey(auction, occurrences)
        if settled[id] then snapshot.settledSales[id] = true end
        if not settled[id] and not seenSales[id] then
          prepareSale(auction, snapshot)
          seenSales[id] = auction
          snapshot.auctions[#snapshot.auctions + 1] = auction
        end
      else
        snapshot.auctions[#snapshot.auctions + 1] = auction
        if not modernAH then legacyAuctionIndices[auction] = i end
      end
    end
  end
  occurrences = {}
  for _, auction in ipairs(previous and previous.auctions or {}) do
    if auction.sold then
      local legacyKey = not auction.auctionID and (auction.liveSaleKey or saleKey(auction, occurrences))
      local id = auction.saleKey or (auction.auctionID and saleKey(auction, occurrences)) or legacyKey
      local liveKey = legacyKey or id
      local current = (auction.saleVisible ~= false or not legacyKey) and seenSales[liveKey]
      prepareSale(auction, previous)
      if current then
        current.saleKey = id
        current.saleObservedAt = auction.saleObservedAt or current.saleObservedAt
        current.payoutAt = auction.payoutAt or current.payoutAt
        if (current.price or 0) <= 0 and (auction.price or 0) > 0 then
          current.price = auction.price
          current.payoutEstimate = auction.payoutEstimate
        elseif current.price == auction.price and (auction.payoutEstimate or 0) > 0 then
          current.payoutEstimate = auction.payoutEstimate
        end
        current.mailInvoice, current.mailMoney = auction.mailInvoice, auction.mailMoney
        current.mailBundle = auction.mailBundle
      elseif not settled[liveKey] or auction.saleVisible == false then
        auction.saleKey, auction.liveSaleKey = id, legacyKey
        if complete then
          auction.saleVisible = false
          auction.saleAbsentAt = snapshot.updated
        end
        snapshot.auctions[#snapshot.auctions + 1] = auction
      end
    elseif auction.awaitOwnedUntil and auction.awaitOwnedUntil > snapshot.updated
      and not seenIDs[auction.auctionID] and not cancelledAuctions[auction.auctionID] then
      snapshot.auctions[#snapshot.auctions + 1] = auction
    end
  end
  for id, auction in pairs(seenSales) do
    auction.saleVisible = true
    if not auction.auctionID then auction.liveSaleKey = id end
    auction.saleKey = auction.saleKey or (auction.liveSaleKey and (id .. "\031" .. snapshot.updated)) or id
  end
  characters[key] = snapshot
  auctionGroups = nil
end

cancelSavedAuction = function(auctionID)
  if type(auctionID) ~= "number" or auctionID <= 0 then return end
  cancelledAuctions[auctionID] = true
  local snapshot = ownedSnapshots()[currentCharacter()]
  for i = #(snapshot and snapshot.auctions or {}), 1, -1 do
    local auction = snapshot.auctions[i]
    if auction.auctionID == auctionID and not auction.sold then
      table.remove(snapshot.auctions, i)
      auctionGroups = nil
      if refreshTab then refreshTab() end
      break
    end
  end
end

local function saleMatchKey(name, gross)
  return name and gross and gross > 0 and (name .. "\031" .. gross) or nil
end

captureMailbox = function()
  if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxInvoiceInfo and GetMoney) then return end
  local loaded, total = GetInboxNumItems()
  if type(loaded) ~= "number" then return end
  local now = auctionClock()
  local inbox = { invoices = {}, saleNames = {}, money = GetMoney(),
    complete = type(total) == "number" and loaded >= total }
  local mailboxGold = 0
  for index = 1, loaded do
    local _, _, sender, subject, money, _, daysLeft = GetInboxHeaderInfo(index)
    if not sender and not subject then inbox.complete = false end
    local kind, name, _, bid, buyout, _, _, _, _, _, count = GetInboxInvoiceInfo(index)
    if kind == "seller" or kind == "seller_temp_invoice" then
      if name then inbox.saleNames[name] = true else inbox.unknownSale = true end
      if kind == "seller" and money and money > 0 then
        mailboxGold = mailboxGold + money
        local gross = bid and bid > 0 and bid or buyout
        local match = saleMatchKey(name, gross)
        if match then
          local key = match .. "\031" .. (count or 0) .. "\031" .. money
          local invoice = inbox.invoices[key]
          if not invoice then
            invoice = { match = match, name = name, gross = gross, quantity = count,
              money = money, count = 0, expiresAt = math.huge }
            inbox.invoices[key] = invoice
          end
          invoice.count = invoice.count + 1
          invoice.expiresAt = math.min(invoice.expiresAt, now + (daysLeft or 0) * 86400)
        end
      end
    end
  end

  local characters = ownedSnapshots()
  local character, name, realm = currentCharacter()
  local snapshot = characters[character]
  if not snapshot then
    snapshot = { name = name, realm = realm, faction = playerFaction(), auctions = {} }
    characters[character] = snapshot
  end
  snapshot.mailbox = { gold = mailboxGold, checked = now, complete = inbox.complete }

  local collected = {}
  if previousInbox and previousInbox.complete and inbox.complete then
    local decrease, uncertain = 0, false
    for key, old in pairs(previousInbox.invoices) do
      local remaining = inbox.invoices[key]
      local removed = old.count - (remaining and remaining.count or 0)
      if removed > 0 then
        collected[key] = removed
        decrease = decrease + removed * old.money
        uncertain = uncertain or old.expiresAt <= now + 60
      end
    end
    -- A missing letter alone also fits expiration or a changing inbox page.
    if uncertain or inbox.money - previousInbox.money < decrease then collected = {} end
  end
  previousInbox = inbox

  snapshot.settledSales = snapshot.settledSales or {}
  local candidates, matched = {}, {}
  local candidatesByName, collectedBundles, matchedBundles = {}, {}, {}
  local occurrences = {}
  for _, auction in ipairs(snapshot.auctions) do
    if auction.sold and not auction.saleKey then
      local id = saleKey(auction, occurrences)
      auction.saleKey, auction.saleVisible = id, true
      if not auction.auctionID then auction.liveSaleKey = id end
      prepareSale(auction, snapshot)
    end
  end
  for i = #snapshot.auctions, 1, -1 do
    local auction = snapshot.auctions[i]
    if auction.sold then
      local key = auction.mailInvoice
      local bundle = auction.mailBundle
      local wasCollected = key and ((collected[key] or 0) > 0 or (bundle and collectedBundles[bundle]))
      -- Recover records left by a missed collection after both sources agree
      -- and the usual delivery window has passed.
      local observed = auction.saleObservedAt
      local graceUntil = observed and math.max(observed + 3600, auction.payoutAt or 0)
      local noOutstandingPayout = inbox.complete and not inbox.unknownSale and graceUntil
        and now >= graceUntil and (auction.saleAbsentAt or 0) >= graceUntil
        and not inbox.saleNames[auction.name]
      if wasCollected or noOutstandingPayout then
        if wasCollected and not (bundle and collectedBundles[bundle]) then
          collected[key] = collected[key] - 1
          if bundle then collectedBundles[bundle] = true end
        end
        local id = auction.liveSaleKey or auction.saleKey
        if id and auction.saleVisible then snapshot.settledSales[id] = true end
        table.remove(snapshot.auctions, i)
      elseif key then
        if not bundle or not matchedBundles[bundle] then
          matched[key] = (matched[key] or 0) + 1
          if bundle then matchedBundles[bundle] = true end
        end
      elseif not key then
        local match = saleMatchKey(auction.name, auction.price)
        if match then
          candidates[match] = candidates[match] or {}
          table.insert(candidates[match], auction)
          candidatesByName[auction.name] = candidatesByName[auction.name] or {}
          table.insert(candidatesByName[auction.name], auction)
        end
      end
    end
  end

  if inbox.complete then
    local invoicesBySale = {}
    for key, invoice in pairs(inbox.invoices) do
      local unmatched = invoice.count - (matched[key] or 0)
      if unmatched > 0 and candidates[invoice.match] then
        local compatible = {}
        for _, auction in ipairs(candidates[invoice.match]) do
          if not invoice.quantity or invoice.quantity <= 0 or not auction.count
            or auction.count <= 0 or invoice.quantity == auction.count then
            compatible[#compatible + 1] = auction
          end
        end
        if #compatible > 0 then
          local match = invoice.match
          if invoicesBySale[match] == nil and #compatible == unmatched then
            invoicesBySale[match] = { auctions = compatible, key = key, money = invoice.money }
          else
            invoicesBySale[match] = false
          end
        end
      end
    end
    for _, match in pairs(invoicesBySale) do
      if match then
        for _, auction in ipairs(match.auctions) do
          auction.mailInvoice, auction.mailMoney = match.key, match.money
        end
        matched[match.key] = (matched[match.key] or 0) + #match.auctions
      end
    end
    local unmatchedByName = {}
    for key, invoice in pairs(inbox.invoices) do
      local unmatched = invoice.count - (matched[key] or 0)
      if unmatched > 0 then
        unmatchedByName[invoice.name] = unmatchedByName[invoice.name] == nil
          and unmatched == 1 and key or false
      end
    end
    for name, key in pairs(unmatchedByName) do
      local invoice = key and inbox.invoices[key]
      local sales, gross, quantity = {}, 0, 0
      if invoice and invoice.quantity and invoice.quantity > 1 then
        for _, auction in ipairs(candidatesByName[name] or {}) do
          if not auction.mailInvoice and (auction.count or 0) > 0 then
            sales[#sales + 1] = auction
            gross = gross + auction.price
            quantity = quantity + auction.count
          end
        end
        if #sales > 1 and gross == invoice.gross and quantity == invoice.quantity then
          local allocated, runningGross = 0, 0
          for _, auction in ipairs(sales) do
            runningGross = runningGross + auction.price
            local payout = math.floor(invoice.money * runningGross / gross)
            auction.mailInvoice, auction.mailBundle = key, key
            auction.mailMoney = payout - allocated
            allocated = payout
          end
        end
      end
    end
  end
  auctionGroups = nil
  if refreshTab then refreshTab() end
end

local function marketKey(itemKey)
  return table.concat({ itemKey.itemID, itemKey.itemLevel or 0, itemKey.itemSuffix or 0,
    itemKey.battlePetSpeciesID or 0 }, ":")
end

local function groupMarketKey(group)
  if modernAH then
    return group.auctionItemKey and marketKey(group.auctionItemKey)
  end
  if group.itemID then return group.marketKey or group.itemID end
end

local function matchesSelection(item, selected)
  if not selected then return false end
  if item.key and item.key == selected.key then return true end
  if not item.itemID or item.itemID ~= selected.itemID then return false end
  if item.auctionItemKey and selected.auctionItemKey then
    return marketKey(item.auctionItemKey) == marketKey(selected.auctionItemKey)
  end
  local payload, selectedPayload = itemLinkPayload(item.link), itemLinkPayload(selected.link)
  if not modernAH then return itemSuffix(item.link) == itemSuffix(selected.link) end
  return payload ~= nil and payload == selectedPayload
end

recordPostedAuction = function(posted, auctionID)
  if type(auctionID) ~= "number" or auctionID <= 0 then return end
  local key, name, realm = currentCharacter()
  local characters = ownedSnapshots()
  local now = auctionClock()
  local snapshot = characters[key]
  if not snapshot then
    snapshot = { name = name, realm = realm, faction = playerFaction(), auctions = {}, updated = now, modern = true }
    characters[key] = snapshot
  end
  local auction = posted.auction
  local selected = posted.group
  local existing
  local preferredKey = selected.characterKey == key and selected.key
  for _, owned in ipairs(snapshot.auctions) do
    if owned.auctionID == auctionID then return end
    if matchesSelection(auction, owned) then
      local itemKey = owned.key or owned.itemID or owned.link or owned.name
      local rank = (tostring(itemKey) .. "::" .. key) == preferredKey and 3
        or (itemKey == auction.key and 2 or 1)
      if not existing or rank > existing.rank then existing = { key = itemKey, rank = rank } end
    end
  end
  if existing then auction.key = existing.key end
  auction.auctionID = auctionID
  auction.characterKey, auction.characterName = key, name
  auction.postedExpiry = now + auction.timeLeftSeconds
  auction.awaitOwnedUntil = now + 20
  snapshot.auctions[#snapshot.auctions + 1] = auction
  auctionGroups = nil
end

local function knownAuctionItemKey(auction, knownKeys)
  local key = auction.auctionItemKey or knownKeys[auction.marketKey]
  if key or not (auctionHouseOpen and auction.itemID and C_AuctionHouse.GetItemKeyInfo) then return key end
  local baseKey = { itemID = auction.itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
  local info = C_AuctionHouse.GetItemKeyInfo(baseKey)
  if info and not info.isEquipment and not info.isPet then return baseKey end
end

local function quoteStatus(quote)
  if not auctionHouseOpen then return quote and "Cached" or "AH closed" end
  if not quote then return "Waiting for prices" end
  if GetTime() - quote.checked >= MARKET_STALE_AFTER then return "Stale" end
  return quote.partial and "Partial results" or "Live"
end

local function incompleteResults(check, key)
  if not check then return false end
  local ok, full = pcall(check, key)
  return not ok or not full
end

local function matchesMarketItem(request, resultKey)
  if type(resultKey) ~= "table" or resultKey.itemID ~= request.itemID then return false end
  if marketKey(resultKey) == request.key then return true end
  local itemKey = request.itemKey
  if (resultKey.itemSuffix or 0) ~= (itemKey.itemSuffix or 0)
    or (resultKey.battlePetSpeciesID or 0) ~= (itemKey.battlePetSpeciesID or 0) then return false end
  -- The client can return a different level for a plain item. Gear must match
  -- the exact level because it changes which other auctions are comparable.
  local info = C_AuctionHouse.GetItemKeyInfo and C_AuctionHouse.GetItemKeyInfo(resultKey)
  return info and not info.isEquipment and not info.isPet
end

local function readMarketResults(request, event, resultKey)
  local listings = request.fullBook and {} or nil
  local levels, lowestCompetitor = {}, nil
  local function add(price, quantity, ownQuantity, auctionID, accountAuction)
    if not price or price <= 0 or not quantity or quantity <= 0 then return end
    ownQuantity = math.min(quantity, ownQuantity or 0)
    local otherQuantity = quantity - ownQuantity
    if otherQuantity > 0 and (not lowestCompetitor or price < lowestCompetitor) then
      lowestCompetitor = price
    end
    local level = levels[price]
    if not level then
      level = { units = 0, ids = {}, quantities = {} }
      levels[price] = level
    end
    level.units = level.units + quantity
    if auctionID and auctionID > 0 and (ownQuantity == 0 or otherQuantity == 0) then
      level.ids[#level.ids + 1] = auctionID
      level.quantities[auctionID] = quantity
      if ownQuantity > 0 or accountAuction then
        level.owned = level.owned or {}
        level.owned[auctionID] = true
      end
    elseif modernAH then
      level.unknown = true
    end
    if not listings then return end
    if ownQuantity > 0 and ownQuantity < quantity then
      -- A mixed result has no separate queue position for either portion.
      listings[#listings + 1] = { price = price, qty = ownQuantity, own = true,
        auctionID = 0, index = #listings + 1 }
      listings[#listings + 1] = { price = price, qty = otherQuantity, own = false,
        auctionID = 0, index = #listings + 1 }
      return
    end
    listings[#listings + 1] = { price = price, qty = quantity, own = ownQuantity > 0,
      auctionID = auctionID and auctionID > 0 and auctionID or 0, index = #listings + 1 }
  end

  local partial
  if modernAH then
    local ah = C_AuctionHouse
    if (event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED")
      and resultKey == request.itemID then
      for i = 1, ah.GetNumCommoditySearchResults(resultKey) do
        local result = ah.GetCommoditySearchResultInfo(resultKey, i)
        if result then
          add(result.unitPrice, result.quantity, result.numOwnerItems, result.auctionID, result.containsAccountItem)
        end
        if i % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
      end
      partial = incompleteResults(ah.HasFullCommoditySearchResults, resultKey)
    elseif (event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED")
      and matchesMarketItem(request, resultKey) then
      for i = 1, ah.GetNumItemSearchResults(resultKey) do
        local result = ah.GetItemSearchResultInfo(resultKey, i)
        if result and result.buyoutAmount then
          local quantity = math.max(1, result.quantity or 1)
          add(math.floor(result.buyoutAmount / quantity), quantity,
            result.containsAccountItem and quantity or (result.containsOwnerItem and quantity or 0), result.auctionID)
        end
        if i % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
      end
      partial = incompleteResults(ah.HasFullItemSearchResults, resultKey)
    else
      return
    end
  elseif event == "AUCTION_ITEM_LIST_UPDATE" then
    local batch, total = GetNumAuctionItems("list")
    local player = UnitName("player")
    for i = 1, batch do
      local name, _, quantity, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, itemID =
        GetAuctionItemInfo("list", i)
      -- The legacy result event is shared with the Browse tab and other addons.
      if name and name ~= request.name then return end
      local link = type(GetAuctionItemLink) == "function" and GetAuctionItemLink("list", i)
      if tonumber(itemID) == request.itemID and itemSuffix(link) == request.suffix
        and quantity and quantity > 0 and buyout then
        add(math.floor(buyout / quantity), quantity, owner == player and quantity or 0)
      end
    end
    -- Legacy browse results only expose one page at a time.
    partial = (total or batch) > batch
  else
    return
  end

  local prices, supply, positions = {}, {}, {}
  for price in pairs(levels) do
    prices[#prices + 1] = price
    if modernAH and #prices % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
  end
  table.sort(prices)
  local cumulative = 0
  for i, price in ipairs(prices) do
    local level = levels[price]
    if level.owned then
      table.sort(level.ids, function(a, b) return a > b end)
      local ahead = cumulative
      for j, id in ipairs(level.ids) do
        if level.owned[id] then
          positions[id] = { price = price, ahead = ahead, uncertain = level.unknown }
        end
        ahead = ahead + level.quantities[id]
        if modernAH and j % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
      end
    end
    cumulative = cumulative + level.units
    supply[i] = cumulative
    if modernAH and i % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
  end
  local quote = { competitor = lowestCompetitor, prices = prices, supply = supply,
    positions = positions, partial = partial }
  if listings then
    -- Queue positions use all prices, while the book only shows the cheapest 20.
    local cutoff = prices[20]
    if cutoff then
      local kept = 0
      for i = 1, #listings do
        local listing = listings[i]
        listings[i] = nil
        if listing.price <= cutoff then
          kept = kept + 1
          listings[kept] = listing
        end
        if modernAH and i % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
      end
    end

    -- At the same price, higher auction IDs are treated as newer listings.
    table.sort(listings, function(a, b)
      if a.price ~= b.price then return a.price < b.price end
      if a.auctionID ~= b.auctionID then return a.auctionID > b.auctionID end
      if a.auctionID == 0 and a.own ~= b.own then return a.own end
      return a.index < b.index
    end)
    local rows, row = {}
    local price, priceCount, units = nil, 0, 0
    for i, listing in ipairs(listings) do
      if listing.price ~= price then
        price = listing.price
        priceCount = priceCount + 1
        row = nil
      end
      local ageUnknown = listing.auctionID == 0
      if not row or row.own or listing.own or row.ageUnknown ~= ageUnknown then
        row = { price = price, priceIndex = priceCount, qty = 0, own = listing.own,
          ageUnknown = ageUnknown, previous = units }
        rows[#rows + 1] = row
      end
      row.qty = row.qty + listing.qty
      units = units + listing.qty
      row.cum = units
      if modernAH and i % MARKET_BATCH_SIZE == 0 then coroutine.yield() end
    end
    quote.rows, quote.priceCount, quote.units = rows, priceCount, units
    quote.low = prices[1]
    marketQuotes[request.key] = quote
  end
  quote.checked = GetTime()
  undercutQuotes[request.key] = quote
  marketErrors[request.key] = nil
  marketRequest = nil
  if listings and refreshTab then refreshTab() end
end

handleMarketEvent = function(event, resultKey)
  local request = marketRequest
  if not request or not auctionHouseOpen then return end
  if not modernAH then
    readMarketResults(request, event, resultKey)
    return
  end
  if event == "AUCTION_HOUSE_NEW_RESULTS_RECEIVED" then
    if not matchesMarketItem(request, resultKey) then return end
    C_Timer.After(0, function()
      if not auctionHouseOpen or marketRequest ~= request or request.reader then return end
      local ah = C_AuctionHouse
      local info = ah.GetItemKeyInfo and ah.GetItemKeyInfo(resultKey)
      if info and info.isCommodity then
        handleMarketEvent("COMMODITY_SEARCH_RESULTS_UPDATED", resultKey.itemID)
      else
        handleMarketEvent("ITEM_SEARCH_RESULTS_UPDATED", resultKey)
      end
    end)
    return
  end
  local commodity = event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED"
  local item = event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED"
  if not ((commodity and resultKey == request.itemID) or (item and matchesMarketItem(request, resultKey))) then
    return
  end
  -- A new matching update can change the indices in the client's result buffer.
  request.reader = coroutine.create(function()
    readMarketResults(request, event, resultKey)
  end)
end

local function competingPosition(quote, ownPrice, auctionID)
  if not quote or not ownPrice then return end
  local difference = quote.competitor and (quote.competitor - ownPrice)
  local position = quote.positions[auctionID]
  if position and position.price == ownPrice then
    return difference, position.ahead, position.uncertain
  end
  local lowest, highest = 1, #quote.prices
  while lowest <= highest do
    local middle = math.floor((lowest + highest) / 2)
    if quote.prices[middle] < ownPrice then
      lowest = middle + 1
    else
      highest = middle - 1
    end
  end
  return difference, quote.supply[highest] or 0, quote.prices[lowest] == ownPrice
end

auctionEvents:SetScript("OnUpdate", function(self, elapsed)
  if mailboxOpen and mailboxRefreshAt and GetTime() >= mailboxRefreshAt then
    mailboxRefreshAt = nil
    captureMailbox()
  end
  if flushTabRefresh then flushTabRefresh() end
  if not auctionHouseOpen then return end
  if postingGroup and GetTime() >= postingGroup.responseDeadline then
    postingGroup = nil
    ownedReloadAt = GetTime()
    showPostFeedback("error", "No confirmation received. Check your auctions before retrying.")
  end
  local request = marketRequest
  if request and request.reader then
    if searchConflictsWithMidasScan() then
      marketRequest = nil
    else
      local ok, err = coroutine.resume(request.reader)
      if not ok then
        marketErrors[request.key] = "Auction House results failed: " .. tostring(err)
        marketRequest = nil
        if refreshTab then refreshTab() end
      elseif coroutine.status(request.reader) == "dead" then
        request.reader = nil
      end
    end
  end
  self.marketElapsed = (self.marketElapsed or 0) + elapsed
  if self.marketElapsed < 0.25 then return end
  self.marketElapsed = 0
  if marketRequest and not marketRequest.reader and GetTime() >= marketRequest.deadline then
    marketErrors[marketRequest.key] = "Auction House did not return results"
    if marketRequest.fullBook then lastMarketQuery[marketRequest.key] = GetTime() end
    marketRequest = nil
    if refreshTab then refreshTab() end
  end
  if ownedReloadAt then requestAuctions() end
  local waitingForPostRefresh = updateMarket and updateMarket()
  if ownedQueryPending and not waitingForPostRefresh then requestAuctions() end
end)

if not modernAH and hooksecurefunc and type(QueryAuctionItems) == "function" then
  hooksecurefunc("QueryAuctionItems", function()
    if not sendingLegacySearch and auctionHouseOpen then
      marketRequest = nil
      nextMarketQuery = GetTime() + 5
    end
  end)
end

local function colorText(color, text)
  return string.format("|cff%02x%02x%02x%s|r",
    math.floor(color[1] * 255 + 0.5), math.floor(color[2] * 255 + 0.5),
    math.floor(color[3] * 255 + 0.5), text)
end

local function makePriceChart(parent, ui, palette)
  local chart = ui.Surface(parent, "bg1", "border")
  chart:SetHeight(76)
  local title = ui.Text(chart, "small", "muted", "semi")
  title:SetPoint("TOPLEFT", 6, -4)
  title:SetText("MIDAS · 1W   " .. colorText(palette.teal, "Daily low")
    .. "   " .. colorText(palette.purple, "Fair"))
  local high = ui.Text(chart, "small", "muted")
  high:SetPoint("TOPLEFT", chart, "TOPRIGHT", -67, -16)
  local low = ui.Text(chart, "small", "muted")
  low:SetPoint("BOTTOMLEFT", chart, "BOTTOMRIGHT", -67, 14)
  local firstDate = ui.Text(chart, "small", "muted")
  firstDate:SetPoint("BOTTOMLEFT", 6, 2)
  local lastDate = ui.Text(chart, "small", "muted")
  lastDate:SetPoint("BOTTOMRIGHT", chart, "BOTTOMRIGHT", -72, 2)
  local empty = ui.Text(chart, "small", "muted")
  empty:SetPoint("CENTER")
  empty:SetText("No Midas scan history for this item")

  local bars, lines = {}, {}
  for i = 1, 7 do
    bars[i] = chart:CreateTexture(nil, "ARTWORK")
    bars[i]:SetColorTexture(0.55, 0.58, 0.63, 0.25)
    if i < 7 then
      lines[i] = chart:CreateLine(nil, "OVERLAY", nil, 1)
      lines[i]:SetColorTexture(palette.teal[1], palette.teal[2], palette.teal[3], 1)
      lines[i]:SetThickness(2)
    end
  end
  local fairLine = chart:CreateLine(nil, "OVERLAY")
  fairLine:SetColorTexture(palette.purple[1], palette.purple[2], palette.purple[3], 1)
  fairLine:SetThickness(1)
  local point = chart:CreateTexture(nil, "OVERLAY", nil, 2)
  point:SetColorTexture(palette.teal[1], palette.teal[2], palette.teal[3], 1)
  point:SetSize(4, 4)

  local item, revision, fair, samples
  local function draw()
    for _, bar in ipairs(bars) do bar:Hide() end
    for _, line in ipairs(lines) do line:Hide() end
    fairLine:Hide()
    point:Hide()
    local count = samples and #samples or 0
    empty:SetShown(count == 0)
    high:SetShown(count > 0)
    low:SetShown(count > 0)
    firstDate:SetShown(count > 0)
    lastDate:SetShown(count > 1)
    if count == 0 then return end

    local latest = samples[count]
    local minPrice, maxPrice, maxQty = fair or latest.low, fair or latest.low, 1
    for _, sample in ipairs(samples) do
      minPrice = math.min(minPrice, sample.low)
      maxPrice = math.max(maxPrice, sample.low)
      maxQty = math.max(maxQty, sample.qty or 0)
    end
    local function y(price)
      if maxPrice == minPrice then return 36 end
      return 16 + 40 * (price - minPrice) / (maxPrice - minPrice)
    end
    high:SetText(formatCopper(maxPrice))
    low:SetText(formatCopper(minPrice))
    firstDate:SetText(date("%b %d", latest.time - 6 * 86400))
    lastDate:SetText(date("%b %d", latest.time))
    local left, width = 8, math.max(1, chart:GetWidth() - 84)
    local previousX, previousY
    for i, sample in ipairs(samples) do
      local x = left + width * (1 - (latest.day - sample.day) / 6)
      local priceY = y(sample.low)
      local qty = sample.qty or 0
      if qty > 0 then
        local bar = bars[i]
        bar:ClearAllPoints()
        bar:SetPoint("BOTTOM", chart, "BOTTOMLEFT", x, 14)
        bar:SetSize(math.min(14, width / 8), 24 * qty / maxQty)
        bar:Show()
      end
      if previousX then
        local line = lines[i - 1]
        line:SetStartPoint("BOTTOMLEFT", chart, previousX, previousY)
        line:SetEndPoint("BOTTOMLEFT", chart, x, priceY)
        line:Show()
      end
      previousX, previousY = x, priceY
    end
    if fair then
      fairLine:SetStartPoint("BOTTOMLEFT", chart, left, y(fair))
      fairLine:SetEndPoint("BOTTOMLEFT", chart, left + width, y(fair))
      fairLine:Show()
    end
    point:ClearAllPoints()
    point:SetPoint("CENTER", chart, "BOTTOMLEFT", previousX, previousY)
    point:Show()
  end
  chart:HookScript("OnSizeChanged", draw)
  return chart, function(nextItem, nextFair)
    if item ~= nextItem or revision ~= scanRevision then
      item, revision = nextItem, scanRevision
      local history = item and MidasAPI.Has("history") and MidasAPI.GetHistory(item, 7) or {}
      samples = {}
      local latest = history[#history]
      if latest then
        for i = math.max(1, #history - 6), #history do
          local sample = history[i]
          if sample.day >= latest.day - 6 and sample.low > 0 then
            samples[#samples + 1] = sample
          end
        end
      end
    elseif fair == nextFair then
      return
    end
    fair = nextFair
    draw()
  end
end

local function makeItemLinks(parent, ui)
  local bar = CreateFrame("Frame", nil, parent)
  bar:SetHeight(20)
  local descriptors = {
    { "Chart", "Chart", true },
    { "Tree", "Craft tree" },
    { "Book", "Offer book" },
    { "Heat", "Heat map" },
    { "Trades", "Your trades" },
    { "Stock", "Your stock" },
  }
  local item
  local chips = {}
  for i, descriptor in ipairs(descriptors) do
    local label, destination, direct = unpack(descriptor)
    local chip = ui.Chip(bar, 20, true)
    chip.width = chip:Set(label, nil, direct and "accent" or "muted", not direct)
    if direct then
      chip:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    else
      chip:RegisterForClicks("RightButtonUp")
    end
    chip:SetScript("OnClick", function(_, mouseButton)
      if not item then return end
      if mouseButton == "RightButton" then
        ui.ItemMenu(item)
      elseif direct then
        ui.OpenChart(item)
      end
    end)
    local tip = direct and "Open the item's price history."
      or ("Right-click and choose " .. destination .. " when available.")
    ui.HelpTip(chip, destination, { tip })
    chips[i] = chip
  end
  local watchStatus = ui.Text(bar, "tiny", "accent", "semi")
  watchStatus:SetText("Watched")
  watchStatus:Hide()
  local function layout()
    local width = bar:GetWidth()
    if width <= 0 then return end
    local x, y = 0, 0
    for _, chip in ipairs(chips) do
      if x > 0 and x + chip.width > width then x, y = 0, y + 26 end
      chip:ClearAllPoints()
      chip:SetPoint("TOPLEFT", bar, "TOPLEFT", x, -y)
      x = x + chip.width + 6
    end
    if watchStatus:IsShown() then
      if x > 0 and x + watchStatus:GetStringWidth() > width then x, y = 0, y + 26 end
      watchStatus:ClearAllPoints()
      watchStatus:SetPoint("LEFT", bar, "TOPLEFT", x, -y - 10)
    end
    if bar:GetHeight() ~= y + 20 then bar:SetHeight(y + 20) end
  end
  bar:SetScript("OnSizeChanged", layout)
  return bar, function(selected)
    item = selected
    bar:SetShown(item ~= nil)
    if not item then return end
    local watched = MidasAPI.Has("watchlist") and MidasAPI.IsWatched(item) == true
    if watchStatus:IsShown() ~= watched then
      watchStatus:SetShown(watched)
      layout()
    end
  end
end

local function submitAuction(posted, post, location, duration, isCommodity)
  posted.responseDeadline = GetTime() + POST_RESPONSE_TIMEOUT
  postingGroup = posted
  -- Submit directly from the click before changing the button's state.
  local quantity, copper = posted.auction.count, posted.auction.unitPrice
  local ok, needsConfirmation
  if isCommodity then
    ok, needsConfirmation = pcall(post, location, duration, quantity, copper)
  else
    ok, needsConfirmation = pcall(post, location, duration, quantity, nil, copper)
  end
  if postingGroup ~= posted then return end
  if not ok then
    postingGroup = nil
    showPostFeedback("error", "Could not post: " .. tostring(needsConfirmation))
  elseif needsConfirmation then
    posted.responseDeadline = GetTime() + POST_CONFIRMATION_TIMEOUT
    showPostFeedback("confirm", "Confirm the auction in the game's dialog.")
  else
    showPostFeedback("posting", "Waiting for the Auction House…")
  end
end

local function buildTab(panel, ui)
  local refresh
  local refreshButton = ui.Button(panel, "Refresh", 88, 24)
  refreshButton:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, -1)

  local metricLabels, metricValues = {}, {}
  local metricNames = { "On Sale", "Incoming", "In Mailbox", "Auctions", "Sold" }
  local function moneyWithCoins(copper, padChange)
    local gold = math.floor(copper / 10000)
    local silver = math.floor(copper / 100) % 100
    local changeFormat = padChange and "%02d |T%s:12:12|t" or "%d |T%s:12:12|t"
    local coins = {}
    if gold > 0 then coins[#coins + 1] = string.format("%d |T%s:12:12|t", gold, COIN_ICONS.gold) end
    if padChange or silver > 0 or gold > 0 then
      coins[#coins + 1] = string.format(changeFormat, silver, COIN_ICONS.silver)
    end
    coins[#coins + 1] = string.format(changeFormat, copper % 100, COIN_ICONS.copper)
    return table.concat(coins, "  ")
  end
  for i, name in ipairs(metricNames) do
    metricLabels[i] = ui.Text(panel, "tiny", "muted", "semi")
    metricLabels[i]:SetText(name)
    metricLabels[i]:SetJustifyH("CENTER")
    metricValues[i] = ui.Text(panel, "h2", "text", "semi")
    metricValues[i]:SetJustifyH("CENTER")
  end
  local mailboxMetric = CreateFrame("Frame", nil, panel)
  mailboxMetric:SetPoint("TOPLEFT", metricLabels[3], "TOPLEFT")
  mailboxMetric:SetPoint("BOTTOMRIGHT", metricValues[3], "BOTTOMRIGHT")
  mailboxMetric:EnableMouse(true)
  mailboxMetric:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:SetText("Auction sale gold in mail")
    if self.lastChecked then
      GameTooltip:AddLine("Oldest inbox check: " .. date("%Y-%m-%d %H:%M", self.lastChecked), 1, 1, 1)
    else
      GameTooltip:AddLine("Open the mailbox to check for payouts.", 1, 1, 1)
    end
    if self.estimatedGold > 0 then
      GameTooltip:AddLine("Sales marked Mail due: " .. formatCopper(self.estimatedGold), 1, 1, 1)
    end
    GameTooltip:AddLine("~ Cached   + Partial", 1, 1, 1)
    GameTooltip:Show()
  end)
  mailboxMetric.estimatedGold = 0
  mailboxMetric:SetScript("OnLeave", function() GameTooltip:Hide() end)
  local function layoutMetrics(width)
    local cellWidth = math.max(1, (width - 112) / #metricNames)
    for i = 1, #metricNames do
      local x = (i - 1) * cellWidth
      metricLabels[i]:ClearAllPoints()
      metricLabels[i]:SetPoint("TOPLEFT", panel, "TOPLEFT", x, -3)
      metricLabels[i]:SetWidth(cellWidth - 8)
      metricValues[i]:ClearAllPoints()
      metricValues[i]:SetPoint("TOPLEFT", panel, "TOPLEFT", x, -17)
      metricValues[i]:SetWidth(cellWidth - 8)
    end
  end
  layoutMetrics(panel:GetWidth())
  panel:HookScript("OnSizeChanged", function(self) layoutMetrics(self:GetWidth()) end)
  local summaryDivider = panel:CreateTexture(nil, "BORDER")
  summaryDivider:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -60)
  summaryDivider:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, -60)
  summaryDivider:SetHeight(1)
  summaryDivider:SetColorTexture(1, 1, 1, 0.14)

  local leftPane = CreateFrame("Frame", nil, panel)
  leftPane:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -72)
  leftPane:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 0, 0)
  leftPane:SetWidth(math.floor(panel:GetWidth() * 0.66))
  local rightPane = CreateFrame("Frame", nil, panel)
  rightPane:SetPoint("TOPLEFT", leftPane, "TOPRIGHT", 14, 0)
  rightPane:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0)
  panel:HookScript("OnSizeChanged", function(self)
    leftPane:SetWidth(math.floor(self:GetWidth() * 0.66))
  end)
  local divider = rightPane:CreateTexture(nil, "BORDER")
  divider:SetPoint("TOPLEFT", rightPane, "TOPLEFT", -8, 0)
  divider:SetPoint("BOTTOMLEFT", rightPane, "BOTTOMLEFT", -8, 0)
  divider:SetWidth(1)
  divider:SetColorTexture(1, 1, 1, 0.12)

  local header = CreateFrame("Frame", nil, leftPane)
  header:SetHeight(18)
  header:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -30)
  header:SetWidth(math.max(1, leftPane:GetWidth() - 14))
  leftPane:HookScript("OnSizeChanged", function(self)
    header:SetWidth(math.max(1, self:GetWidth() - 14))
  end)
  local bagPanel = ui.Surface(leftPane, "bg1", "border")
  bagPanel:SetPoint("BOTTOMLEFT", leftPane, "BOTTOMLEFT", 4, 0)
  bagPanel:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", 0, 0)
  bagPanel:SetHeight(164)
  local function makeBagGrid(label, emptyText, offset, height)
    local title = ui.Text(bagPanel, "small", "text", "semi")
    title:SetPoint("TOPLEFT", 7, -offset)
    title:SetText(label)
    local viewport = CreateFrame("Frame", nil, bagPanel)
    viewport:SetPoint("TOPLEFT", 6, -offset - 16)
    viewport:SetPoint("TOPRIGHT", -4, -offset - 16)
    viewport:SetHeight(height)
    local _, gridContent = ui.Scrollbar(viewport)
    local empty = ui.Text(viewport, "small", "muted")
    empty:SetPoint("CENTER")
    empty:SetText(emptyText)
    return { viewport = viewport, content = gridContent, empty = empty, buttons = {} }
  end
  local favoritesGrid = makeBagGrid("Favorites", "Right-click a bag item to favorite it", 5, 38)
  local bagGrid = makeBagGrid("Bags", "No other unbound items in your bags", 65, 76)
  local bagDivider = bagPanel:CreateTexture(nil, "BORDER")
  bagDivider:SetPoint("TOPLEFT", 6, -61)
  bagDivider:SetPoint("TOPRIGHT", -6, -61)
  bagDivider:SetHeight(1)
  bagDivider:SetColorTexture(1, 1, 1, 0.14)

  local scroll, content = ui.Scrollbar(leftPane)
  scroll:ClearAllPoints()
  scroll:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -3)
  scroll:SetPoint("BOTTOMRIGHT", bagPanel, "TOPRIGHT", 0, 6)
  local sortColumn, sortDescending = "item", false
  local sortHeaders = {}
  local function makeSortHeader(key, title, offset, width, descendingFirst, left)
    local button = CreateFrame("Button", nil, header)
    button:SetSize(width, 18)
    local anchor = left and "TOPLEFT" or "TOPRIGHT"
    button:SetPoint(anchor, header, anchor, offset, 0)
    local label = ui.Text(button, "tiny", "muted", "semi")
    label:SetPoint(left and "LEFT" or "RIGHT", 0, 2)
    sortHeaders[key] = { button = button, label = label, title = title, offset = offset }
    label:SetText(title .. (key == sortColumn and " ▲" or ""))
    button:SetScript("OnClick", function()
      if sortColumn == key then
        sortDescending = not sortDescending
      else
        sortColumn, sortDescending = key, descendingFirst == true
      end
      for column, entry in pairs(sortHeaders) do
        local arrow = column == sortColumn and (sortDescending and " ▼" or " ▲") or ""
        entry.label:SetText(entry.title .. arrow)
      end
      scroll:SetVerticalScroll(0)
      refresh()
    end)
    return button
  end
  makeSortHeader("quantity", "Qty", 16, 44, true, true)
  makeSortHeader("item", "Item", 74, 48, false, true)
  local characterHeader = makeSortHeader("character", "Character", -430 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 66)
  makeSortHeader("bags", "Bags", -390 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 38, true)
  makeSortHeader("bank", "Bank", -350 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 38, true)
  makeSortHeader("ownPrice", "Unit price", -270 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 76, true)
  makeSortHeader("active", "Active", -270 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, ACTIVE_COLUMN_WIDTH - 2, true)
  makeSortHeader("sale", "On Sale", -192 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 76, true)
  makeSortHeader("incoming", "Sold", -114 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 76, true)
  makeSortHeader("difference", "Undercut", -44 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 66, true)
  makeSortHeader("ahead", "Ahead", -TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 42, true)
  makeSortHeader("expiresAt", "Time left", -CANCEL_COLUMN_WIDTH, TIME_COLUMN_WIDTH - 4)

  local bookHost = CreateFrame("Frame", nil, rightPane)
  bookHost:SetAllPoints(rightPane)
  local bookMessage = ui.Text(bookHost, "small", "muted")
  bookMessage:SetPoint("CENTER", bookHost, "CENTER", 0, 0)
  bookMessage:SetJustifyH("CENTER")
  bookMessage:SetText("Select an item to view its offer book.")
  local bookTitle = ui.Text(bookHost, 24, "text", "semi")
  bookTitle:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 44, -7)
  bookTitle:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -4)
  bookTitle:SetJustifyH("LEFT")
  bookTitle:Hide()
  local activeGroup
  local bookIconFrame = CreateFrame("Frame", nil, bookHost)
  bookIconFrame:SetSize(36, 36)
  bookIconFrame:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 2, -3)
  bookIconFrame:EnableMouse(true)
  bookIconFrame:SetScript("OnEnter", function(self)
    if activeGroup and (activeGroup.link or activeGroup.itemID) then
      ui.ShowItemTip(self, activeGroup.link or activeGroup.itemID)
    end
  end)
  bookIconFrame:SetScript("OnLeave", function() ui.HideTip() end)
  local bookIcon = bookIconFrame:CreateTexture(nil, "ARTWORK")
  bookIcon:SetAllPoints()
  bookIconFrame:Hide()

  local itemLinks, updateItemLinks = makeItemLinks(bookHost, ui)
  itemLinks:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 4, -43)
  itemLinks:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -43)

  local palette = ui.Colors()
  local priceSummary = CreateFrame("Frame", nil, bookHost)
  priceSummary:SetPoint("TOPLEFT", itemLinks, "BOTTOMLEFT", 0, -6)
  priceSummary:SetPoint("TOPRIGHT", itemLinks, "BOTTOMRIGHT", 0, -6)
  priceSummary:SetHeight(34)
  local function pricePair(y)
    local left = ui.Text(priceSummary, 12, "sub")
    left:SetPoint("TOPLEFT", 0, y)
    left:SetPoint("TOPRIGHT", priceSummary, "TOP", -4, y)
    left:SetJustifyH("LEFT")
    left:SetWordWrap(false)
    local right = ui.Text(priceSummary, 12, "sub")
    right:SetPoint("TOPLEFT", priceSummary, "TOP", 4, y)
    right:SetPoint("TOPRIGHT", 0, y)
    right:SetJustifyH("RIGHT")
    right:SetWordWrap(false)
    return left, right
  end
  local currentPrice, fairPrice = pricePair(0)
  local currentCraft, fairCraft = pricePair(-17)
  local chartSection = CreateFrame("Frame", nil, bookHost)
  chartSection:SetPoint("TOPLEFT", priceSummary, "BOTTOMLEFT", -4, -3)
  chartSection:SetPoint("TOPRIGHT", priceSummary, "BOTTOMRIGHT", 4, -3)
  local chartCollapsed = MidasAuctionsDB and MidasAuctionsDB.priceChartCollapsed == true
  local chartToggle = ui.Button(chartSection, "Hide chart", 86, 18)
  chartToggle:SetPoint("TOPRIGHT", chartSection, "TOPRIGHT", 0, 0)
  local priceChart, updatePriceChart = makePriceChart(chartSection, ui, palette)
  priceChart:SetPoint("TOPLEFT", chartSection, "TOPLEFT", 0, -21)
  priceChart:SetPoint("TOPRIGHT", chartSection, "TOPRIGHT", 0, -21)
  chartToggle:SetScript("OnClick", function()
    chartCollapsed = not chartCollapsed
    if not MidasAuctionsDB then MidasAuctionsDB = {} end
    MidasAuctionsDB.priceChartCollapsed = chartCollapsed
    refresh()
  end)
  local stockInfo = ui.Text(bookHost, "small", "muted")
  stockInfo:SetJustifyH("LEFT")

  local function refreshScanPrices(group)
    local item = group and (group.link or group.itemID)
    updateItemLinks(item)
    priceSummary:SetShown(item ~= nil)
    chartSection:SetShown(item ~= nil)
    if not item then return end
    chartToggle.text:SetText(chartCollapsed and "Show chart" or "Hide chart")
    chartSection:SetHeight(chartCollapsed and 18 or (21 + priceChart:GetHeight()))
    priceChart:SetShown(not chartCollapsed)
    local market = MidasAPI.Has("prices") and MidasAPI.GetMarketInfo(item) or {}
    local craft = MidasAPI.Has("craftcost") and MidasAPI.GetCraftCost(item)
    local function priceText(price)
      return price and formatCopper(price) or "—"
    end
    local lastScanDay = MidasAPI.Has("prices") and MidasAPI.GetLastScanDay()
    local live = MidasAPI.Has("live") and MidasAPI.GetLivePrice(item)
    local seenDay = live and live.day or market.lastDay
    local stale = seenDay and lastScanDay and seenDay < lastScanDay
    local delta = not stale and market.delta
    -- Match the 15% price signal in the Midas item tooltip.
    local signal = palette.sub
    if delta and delta <= -0.15 then signal = palette.green end
    if delta and delta >= 0.15 then signal = palette.red end
    local change = delta and string.format(" (%+.0f%%)", delta * 100) or ""
    currentPrice:SetText(colorText(signal, (stale and "Last " or "Current ")
      .. priceText(market.current) .. change))
    local odds = market.oddsAtFair and string.format(" (~%.0f%%)", market.oddsAtFair * 100) or ""
    fairPrice:SetText("Fair " .. colorText(palette.teal, priceText(market.fair)) .. odds)
    local function craftText(cost, sale, color)
      local amount = colorText(color, priceText(cost))
      if not cost or cost <= 0 or not sale then return amount end
      local margin = netProceeds(sale) / cost - 1
      return amount .. " " .. colorText(margin >= 0 and palette.green or palette.red,
        string.format("%+.0f%%", margin * 100))
    end
    currentCraft:SetText("Craft " .. craftText(craft and craft.now, market.current, palette.teal))
    fairCraft:SetText("Craft fair " .. craftText(craft and craft.fair, market.fair, palette.purple))
    if not chartCollapsed then updatePriceChart(item, market.fair) end
  end
  local function groupPriceKey(group)
    return tostring(group and (group.marketKey or group.itemID or group.name) or "")
  end
  local salesForm = ui.Surface(bookHost, "bg1", "border")
  salesForm:SetPoint("BOTTOMLEFT", bookHost, "BOTTOMLEFT", 0, 0)
  salesForm:SetPoint("BOTTOMRIGHT", bookHost, "BOTTOMRIGHT", 0, 0)
  salesForm:SetHeight(145)
  stockInfo:SetPoint("BOTTOMLEFT", salesForm, "TOPLEFT", 4, 9)
  stockInfo:SetPoint("BOTTOMRIGHT", salesForm, "TOPRIGHT", -4, 9)
  local function makeEntry(parent, width, iconInset)
    local field = ui.Surface(parent, "bg1", "border")
    field:SetSize(width, 24)
    local edit = CreateFrame("EditBox", nil, field)
    edit:SetAllPoints(field)
    edit:SetAutoFocus(false)
    edit:SetTextInsets(5, iconInset or 5, 0, 0)
    edit:SetFontObject("GameFontHighlightSmall")
    edit:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return edit, field
  end
  local function coinIcon(texture, field)
    local icon = field:CreateTexture(nil, "OVERLAY", nil, 7)
    icon:SetSize(14, 14)
    icon:SetPoint("RIGHT", field, "RIGHT", -5, 0)
    icon:SetTexture(texture)
    return icon
  end
  local quantityBox = CreateFrame("Frame", nil, salesForm)
  quantityBox:SetPoint("TOPLEFT", salesForm, "TOPLEFT", 4, -2)
  quantityBox:SetSize(222, 108)
  local goldInput, goldField = makeEntry(quantityBox, 64, 22)
  local silverInput, silverField = makeEntry(quantityBox, 42, 22)
  local copperInput, copperField = makeEntry(quantityBox, 42, 22)
  goldField:SetPoint("TOPLEFT", quantityBox, "TOPLEFT", 0, -15)
  silverField:SetPoint("LEFT", goldField, "RIGHT", 4, 0)
  copperField:SetPoint("LEFT", silverField, "RIGHT", 4, 0)
  local unitPriceLabel = ui.Text(quantityBox, "tiny", "muted", "semi")
  unitPriceLabel:SetText("Unit price")
  unitPriceLabel:SetPoint("TOPLEFT", goldField, "TOPLEFT", 0, 12)
  local quantityInput, quantityField = makeEntry(quantityBox, 52)
  quantityField:SetPoint("TOPLEFT", quantityBox, "TOPLEFT", 0, -53)
  local quantityLabel = ui.Text(quantityBox, "tiny", "muted", "semi")
  quantityLabel:SetText("Batch size")
  quantityLabel:SetPoint("TOPLEFT", quantityField, "TOPLEFT", 0, 12)
  coinIcon(COIN_ICONS.gold, goldField)
  coinIcon(COIN_ICONS.silver, silverField)
  coinIcon(COIN_ICONS.copper, copperField)
  goldInput:SetNumeric(true)
  goldInput:SetJustifyH("RIGHT")
  silverInput:SetNumeric(true)
  silverInput:SetJustifyH("RIGHT")
  copperInput:SetNumeric(true)
  copperInput:SetJustifyH("RIGHT")
  goldInput:SetMaxLetters(7)
  silverInput:SetMaxLetters(2)
  copperInput:SetMaxLetters(2)
  quantityInput:SetNumeric(true)
  local duration = 2
  local updateSaleEstimates
  local depthRows = {}
  local awaitingInitialPrice = false
  local function readPriceCopper()
    local gold = tonumber(goldInput:GetText()) or 0
    local silver = tonumber(silverInput:GetText()) or 0
    local copper = tonumber(copperInput:GetText()) or 0
    if gold < 0 or gold ~= math.floor(gold) or gold > 9999999
      or silver < 0 or silver ~= math.floor(silver) or silver > 99
      or copper < 0 or copper ~= math.floor(copper) or copper > 99 then
      return nil
    end
    return gold * 10000 + silver * 100 + copper
  end
  local function highlightPriceRow()
    local price = readPriceCopper()
    local matched = false
    for _, row in ipairs(depthRows) do
      local selected = not matched and row:IsShown() and row.unitPrice == price
      row.selection:SetShown(selected)
      if selected then matched = true end
    end
  end
  local function postingUnitPrice(copper)
    if not modernAH or auctionSupportsCopper then return copper end
    return math.floor((copper + 50) / 100) * 100
  end
  local function setPriceCopper(value)
    if value == nil then
      goldInput:SetText("")
      silverInput:SetText("")
      copperInput:SetText("")
      highlightPriceRow()
      return
    end
    value = math.max(0, math.floor(tonumber(value) or 0))
    goldInput:SetText(tostring(math.floor(value / 10000)))
    silverInput:SetText(tostring(math.floor(value / 100) % 100))
    copperInput:SetText(tostring(value % 100))
    highlightPriceRow()
  end
  local function onPriceChanged(_, userInput)
    if userInput then
      awaitingInitialPrice = false
      highlightPriceRow()
    end
    if updateSaleEstimates then updateSaleEstimates() end
  end
  goldInput:SetScript("OnTextChanged", onPriceChanged)
  silverInput:SetScript("OnTextChanged", onPriceChanged)
  copperInput:SetScript("OnTextChanged", onPriceChanged)
  local durationSelect = ui.Segment(salesForm, {
    { key = 1, label = "2h" }, { key = 2, label = "8h" }, { key = 3, label = "24h" },
  }, function(value)
    duration = value
    if updateSaleEstimates then updateSaleEstimates() end
  end)
  durationSelect.frame:SetPoint("TOPRIGHT", salesForm, "TOPRIGHT", -4, -17)
  local durationLabel = ui.Text(salesForm, "tiny", "muted", "semi")
  durationLabel:SetText("Duration")
  durationLabel:SetPoint("TOPRIGHT", durationSelect.frame, "TOPRIGHT", 0, 12)
  durationSelect:Select(duration)
  local postButton = ui.Button(salesForm, "Sell", 90, 24)
  postButton:SetPoint("TOPRIGHT", salesForm, "TOPRIGHT", -4, -84)
  local function updateSellButton()
    local quantity = postButton.quantity
    local noStock = quantity == 0 and not postButton.postBusy
    local enabled = auctionHouseOpen and not postButton.postBusy and (quantity or 0) > 0
    if enabled then postButton:Enable() else postButton:Disable() end
    postButton:SetAlpha(enabled and 1 or noStock and 0.4 or 0.6)
    if not postButton.postBusy then
      postButton.text:SetText(quantity == nil and "Sell" or noStock and colorText(palette.muted, "No stock")
        or ("Sell × " .. quantity))
    end
  end
  local postingQuantityInfo = ui.Text(salesForm, "small", "accent", "semi")
  postingQuantityInfo:SetPoint("LEFT", copperField, "RIGHT", 6, 0)
  postingQuantityInfo:SetJustifyH("LEFT")
  local postingBagInfo = ui.Text(salesForm, "tiny", "muted")
  postingBagInfo:SetPoint("LEFT", quantityField, "RIGHT", 6, 0)
  postingBagInfo:SetJustifyH("LEFT")
  local function addButtonBorder(button, red, green, blue)
    local function edge(point, relativePoint, otherPoint, otherRelativePoint, size, vertical)
      local texture = button:CreateTexture(nil, "OVERLAY", nil, 7)
      texture:SetColorTexture(red, green, blue, 1)
      texture:SetPoint(point, button, relativePoint, 0, 0)
      texture:SetPoint(otherPoint, button, otherRelativePoint, 0, 0)
      if vertical then texture:SetWidth(size) else texture:SetHeight(size) end
    end
    edge("TOPLEFT", "TOPLEFT", "TOPRIGHT", "TOPRIGHT", 2, false)
    edge("BOTTOMLEFT", "BOTTOMLEFT", "BOTTOMRIGHT", "BOTTOMRIGHT", 2, false)
    edge("TOPLEFT", "TOPLEFT", "BOTTOMLEFT", "BOTTOMLEFT", 2, true)
    edge("TOPRIGHT", "TOPRIGHT", "BOTTOMRIGHT", "BOTTOMRIGHT", 2, true)
  end
  addButtonBorder(postButton, 1, 0.78, 0.16)
  local depositInfo = ui.Text(salesForm, "body", "muted")
  depositInfo:SetPoint("TOPRIGHT", salesForm, "TOPRIGHT", -4, -55)
  depositInfo:SetJustifyH("RIGHT")
  local saleValueInfo = ui.Text(salesForm, "small", "text")
  saleValueInfo:SetTextColor(1, 1, 1)
  saleValueInfo:SetPoint("LEFT", salesForm, "TOPLEFT", 4, -96)
  saleValueInfo:SetJustifyH("LEFT")
  saleValueInfo:SetWordWrap(false)
  local postNotice = ui.Surface(salesForm, "bg1", "border")
  postNotice:SetPoint("TOPLEFT", salesForm, "TOPLEFT", 4, -112)
  postNotice:SetPoint("BOTTOMRIGHT", salesForm, "BOTTOMRIGHT", -4, 3)
  postNotice:Hide()
  local postTint = postNotice:CreateTexture(nil, "BACKGROUND", nil, 1)
  postTint:SetAllPoints()
  local postStatus = ui.Text(postNotice, "small", "text")
  postStatus:SetPoint("LEFT", postNotice, "LEFT", 6, 0)
  postStatus:SetPoint("RIGHT", postNotice, "RIGHT", -6, 0)
  postStatus:SetJustifyH("LEFT")
  showPostFeedback = function(state, message)
    local busy = state == "posting" or state == "confirm"
    postButton.postBusy = busy
    local color = state == "success" and palette.green or state == "error" and palette.red or palette.accent
    if busy then postButton.text:SetText(state == "confirm" and "Confirm…" or "Posting…") end
    updateSellButton()
    postTint:SetColorTexture(color[1], color[2], color[3], 0.17)
    postStatus:SetTextColor(color[1], color[2], color[3], 1)
    postStatus:SetText(message or "")
    postNotice:SetShown(message ~= nil)
  end
  local salesLock = CreateFrame("Frame", nil, salesForm)
  salesLock:SetAllPoints(salesForm)
  salesLock:SetFrameLevel(salesForm:GetFrameLevel() + 10)
  salesLock:EnableMouse(true)
  salesLock:SetScript("OnMouseDown", function() end)
  salesLock:SetScript("OnMouseUp", function() end)
  salesLock.shade = salesLock:CreateTexture(nil, "BACKGROUND")
  salesLock.shade:SetAllPoints()
  salesLock.shade:SetColorTexture(0, 0, 0, 0.62)
  salesLock.label = ui.Text(salesLock, "small", "muted", "semi")
  salesLock.label:SetPoint("CENTER", salesLock, "CENTER", 0, 0)
  salesLock.label:SetText("Open the Auction House to sell")
  salesLock:Hide()
  local function bagContainerInfo(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
      return C_Container.GetContainerItemInfo(bag, slot)
    end
    if GetContainerItemInfo then
      local _, count, _, _, _, _, _, _, _, _, isBound = GetContainerItemInfo(bag, slot)
      return count and { stackCount = count, isBound = isBound } or nil
    end
  end
  local function bagSlots(bag)
    return C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerNumSlots(bag)
      or (GetContainerNumSlots and GetContainerNumSlots(bag)) or 0
  end
  local function bagItemID(bag, slot)
    return C_Container and C_Container.GetContainerItemID and C_Container.GetContainerItemID(bag, slot)
      or (GetContainerItemID and GetContainerItemID(bag, slot))
  end
  local function bagItemLink(bag, slot)
    return C_Container and C_Container.GetContainerItemLink and C_Container.GetContainerItemLink(bag, slot)
      or (GetContainerItemLink and GetContainerItemLink(bag, slot))
  end
  local carriedBags = {}
  local lastBag = tonumber(NUM_BAG_SLOTS) or 4
  for bag = 0, lastBag do carriedBags[#carriedBags + 1] = bag end
  local bagIndex = Enum and Enum.BagIndex
  local reagentBag = bagIndex and bagIndex.ReagentBag
  -- The reagent slot on Forever is the first bank bag index on legacy clients.
  if reagentBag and reagentBag > lastBag and bagIndex.CharacterBankTab_1
    and reagentBag < bagIndex.CharacterBankTab_1 then
    carriedBags[#carriedBags + 1] = reagentBag
  end
  local function findBagStock(group)
    if not (group and group.itemID and ItemLocation and ItemLocation.CreateFromBagAndSlot) then return nil end
    local targetPayload = itemLinkPayload(group.link)
    local fallback, fallbackMatches, totalCount = nil, 0, 0
    local exactLocation, exactCount
    for _, bag in ipairs(carriedBags) do
      for slot = 1, bagSlots(bag) do
        local itemID = bagItemID(bag, slot)
        if tonumber(itemID) == tonumber(group.itemID) then
          local info = bagContainerInfo(bag, slot)
          if info and not (group.qty and info.isBound) then
            local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
            local link = bagItemLink(bag, slot)
            local quantity = tonumber(info.stackCount) or 1
            fallback, fallbackMatches = fallback or location, fallbackMatches + 1
            if targetPayload and itemLinkPayload(link) == targetPayload then
              exactLocation, exactCount = exactLocation or location, (exactCount or 0) + quantity
            elseif not targetPayload then
              totalCount = totalCount + quantity
            end
          end
        end
      end
    end
    if targetPayload and exactLocation then return exactLocation, exactCount end
    if not targetPayload then return fallback, totalCount end
    if fallbackMatches == 1 and not group.qty then
      local info = bagContainerInfo(fallback:GetBagAndSlot())
      return fallback, info and tonumber(info.stackCount) or 1
    end
  end
  local bagItems, bagItemsByKey, displayedBagRevision = {}, {}
  local bagAuctionKeys = {}
  local function refreshBagItems()
    if displayedBagRevision == bagRevision then return end
    displayedBagRevision = bagRevision
    bagItems, bagItemsByKey = {}, {}
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    for _, bag in ipairs(carriedBags) do
      for slot = 1, bagSlots(bag) do
        local itemID = bagItemID(bag, slot)
        local info = itemID and bagContainerInfo(bag, slot)
        if info and not info.isBound then
          local link = bagItemLink(bag, slot)
          local key = "bag:" .. tostring(itemLinkPayload(link) or itemID)
          local item = bagItemsByKey[key]
          if not item then
            local name = (link and link:match("|h%[(.-)%]|h")) or (getItemInfo and getItemInfo(itemID))
            item = { key = key, itemID = itemID, link = link, marketKey = link or itemID,
              name = name or ("Item " .. itemID), qty = 0, auctions = {} }
            if modernAH then
              if auctionHouseOpen and C_AuctionHouse.GetItemKeyFromItem
                and ItemLocation and ItemLocation.CreateFromBagAndSlot then
                local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
                local ok, auctionKey = pcall(C_AuctionHouse.GetItemKeyFromItem, location)
                if ok and auctionKey and auctionKey.itemID == itemID then item.auctionItemKey = auctionKey end
              end
              item.auctionItemKey = knownAuctionItemKey(item, bagAuctionKeys)
              if link then bagAuctionKeys[link] = item.auctionItemKey end
            end
            bagItems[#bagItems + 1] = item
            bagItemsByKey[key] = item
          end
          item.qty = item.qty + (tonumber(info.stackCount) or 1)
        end
      end
    end
  end
  local function quantityKey(group)
    if modernAH and group.auctionItemKey then
      return "auction:" .. marketKey(group.auctionItemKey)
    elseif not modernAH and group.itemID then
      return "legacy:" .. group.itemID .. ":" .. itemSuffix(group.link)
    end
    return "item:" .. (itemLinkPayload(group.link) or groupPriceKey(group))
  end
  local function savedQuantity(quantities, key)
    local quantity = tonumber(quantities[key])
    if quantity and quantity >= 1 and quantity < math.huge and quantity == math.floor(quantity) then
      return quantity
    end
  end
  local function migrateQuantity(group)
    local quantities = MidasAuctionsDB and MidasAuctionsDB.itemQuantities
    if not group or type(quantities) ~= "table" then return end
    local key = quantityKey(group)
    if savedQuantity(quantities, key) then return end
    local quantity = savedQuantity(quantities, groupPriceKey(group))
    local function matchingQuantity(items)
      for _, item in ipairs(items or {}) do
        local value = savedQuantity(quantities, groupPriceKey(item))
        if value and quantityKey(item) == key then return value end
      end
    end
    quantities[key] = quantity or matchingQuantity(bagItems) or matchingQuantity(auctionGroups)
  end
  local function manualQuantity(group)
    local quantities = MidasAuctionsDB and MidasAuctionsDB.itemQuantities
    return group and type(quantities) == "table" and savedQuantity(quantities, quantityKey(group)) or 1
  end
  local sellAll
  local availableQuantity = 0
  local function postingQuantity(stock)
    if sellAll.checked then return stock end
    return math.min(stock, manualQuantity(activeGroup))
  end
  local function updateQuantity(stock)
    availableQuantity = stock or 0
    if not quantityInput:HasFocus() then
      local text = tostring(manualQuantity(activeGroup))
      if quantityInput:GetText() ~= text then quantityInput:SetText(text) end
    end
    if updateSaleEstimates then updateSaleEstimates() end
  end
  sellAll = ui.Checkbox(salesForm, "Sell all", function()
    local _, stock = findBagStock(activeGroup)
    updateQuantity(stock)
  end)
  sellAll:SetPoint("RIGHT", postButton, "LEFT", -8, 0)
  saleValueInfo:SetPoint("RIGHT", sellAll, "LEFT", -8, 0)
  quantityInput:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
  quantityInput:SetScript("OnEditFocusLost", function() updateQuantity(availableQuantity) end)
  quantityInput:SetScript("OnTextChanged", function(self, userInput)
    if not userInput or not activeGroup then return end
    local quantity = tonumber(self:GetText())
    if quantity and quantity >= 1 and quantity < math.huge and quantity == math.floor(quantity) then
      if not MidasAuctionsDB then MidasAuctionsDB = {} end
      if type(MidasAuctionsDB.itemQuantities) ~= "table" then MidasAuctionsDB.itemQuantities = {} end
      MidasAuctionsDB.itemQuantities[quantityKey(activeGroup)] = quantity
    end
    updateQuantity(availableQuantity)
  end)

  updateSaleEstimates = function()
    local group = activeGroup
    local quantity = postingQuantity(availableQuantity)
    postButton.quantity = group and quantity
    updateSellButton()
    postingQuantityInfo:SetText(group and ("× " .. quantity) or "")
    postingBagInfo:SetText(group and ("|cffffffff" .. availableQuantity .. "|r in bags") or "")
    local copper = readPriceCopper()
    local net = group and quantity > 0 and copper and copper > 0
      and netProceeds(postingUnitPrice(copper) * quantity)
    saleValueInfo:SetText("Total: " .. (net and moneyWithCoins(net) or "—"))
    -- Preview the entered quantity even when the items are still on auction.
    -- The stock-capped quantity above is the amount the Post button can list.
    local depositQuantity = sellAll.checked and availableQuantity or tonumber(quantityInput:GetText())
    if not group or not depositQuantity or depositQuantity < 1
      or depositQuantity >= math.huge or depositQuantity ~= math.floor(depositQuantity) then
      depositInfo:SetText("Deposit: —")
      return
    end
    local auctionHouse = C_AuctionHouse
    local deposit
    if modernAH and auctionHouseOpen then
      local itemInfo = group.auctionItemKey and auctionHouse.GetItemKeyInfo
        and auctionHouse.GetItemKeyInfo(group.auctionItemKey)
      if itemInfo and itemInfo.isCommodity and auctionHouse.CalculateCommodityDeposit then
        local ok, value = pcall(auctionHouse.CalculateCommodityDeposit, group.itemID, duration, depositQuantity)
        if ok then deposit = tonumber(value) end
      elseif auctionHouse.CalculateItemDeposit then
        local location = findBagStock(group)
        if location then
          local ok, value = pcall(auctionHouse.CalculateItemDeposit, location, duration, depositQuantity)
          if ok then deposit = tonumber(value) end
        end
      end
    end
    local estimated
    if deposit == nil and foreverClient then
      local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
      local item = group.link or group.itemID
      local vendorPrice = getItemInfo and item and select(11, getItemInfo(item))
      if type(vendorPrice) == "number" then
        local rate = foreverDepositRates[duration] * (auctionCut == 0.15 and 5 or 1)
        deposit = math.max(1, math.floor(vendorPrice * depositQuantity * rate / 100))
        estimated = true
      end
    end
    depositInfo:SetText("Deposit: " .. (deposit and ((estimated and "~" or "") .. moneyWithCoins(deposit)) or "—"))
  end
  local function updateSalesLock()
    salesLock:SetShown(not auctionHouseOpen)
    if not auctionHouseOpen then
      goldInput:ClearFocus()
      silverInput:ClearFocus()
      copperInput:ClearFocus()
      quantityInput:ClearFocus()
    end
  end
  local function postSelected()
    if postingGroup then return end
    local group = activeGroup
    if not group then showPostFeedback("error", "Select an item first."); return end
    if not auctionHouseOpen then return end
    local copper = readPriceCopper()
    if not copper or copper <= 0 then
      showPostFeedback("error", "Choose or enter a unit price above zero.")
      return
    end
    local location, stock = findBagStock(group)
    quantityInput:ClearFocus()
    updateQuantity(stock)
    if not location then
      showPostFeedback("error", "Matching item not found in your bags.")
      return
    end
    local quantity = postingQuantity(stock or 0)
    if quantity < 1 then
      showPostFeedback("error", "No matching items in your bags.")
      return
    end
    local ah = C_AuctionHouse
    if not (ah and ah.IsSellItemValid and ah.GetItemCommodityStatus) then
      showPostFeedback("error", "Posting is unavailable on this client.")
      return
    end
    copper = postingUnitPrice(copper)
    local validOk, valid = pcall(ah.IsSellItemValid, location, true)
    if not validOk then showPostFeedback("error", "Could not check this item."); return end
    if not valid then showPostFeedback("error", "This item cannot be posted."); return end
    local statusOk, itemStatus = pcall(ah.GetItemCommodityStatus, location)
    if not statusOk then showPostFeedback("error", "Could not identify this item."); return end
    local isCommodity = itemStatus == 2
    local post = isCommodity and ah.PostCommodity or ah.PostItem
    if type(post) ~= "function" then
      showPostFeedback("error", "Posting is unavailable on this client.")
      return
    end
    if ah.IsThrottledMessageSystemReady and not ah.IsThrottledMessageSystemReady() then
      showPostFeedback("error", "The Auction House is busy. Try posting again in a moment.")
      return
    end
    local link = bagItemLink(location:GetBagAndSlot()) or group.link
    local item = link or group.itemID
    local hours = foreverClient and ({ 2, 8, 24 })[duration] or ({ 12, 24, 48 })[duration]
    local posted = {
      group = group, searchKey = groupMarketKey(group),
      auction = {
        key = item or group.name, itemID = group.itemID, link = link, marketKey = item,
        auctionItemKey = group.auctionItemKey, name = group.name, quality = group.quality,
        count = quantity, price = copper * quantity, unitPrice = copper,
        sold = false, timeLeftSeconds = hours * 3600,
      },
    }
    submitAuction(posted, post, location, duration, isCommodity)
  end
  postButton:SetScript("OnClick", postSelected)
  local bookSummary = ui.Text(bookHost, "tiny", "muted")
  bookSummary:SetPoint("TOPLEFT", chartSection, "BOTTOMLEFT", 4, -12)
  bookSummary:SetPoint("TOPRIGHT", chartSection, "BOTTOMRIGHT", -4, -12)
  bookSummary:SetJustifyH("LEFT")
  bookSummary:Hide()
  local bookHeader = CreateFrame("Frame", nil, bookHost)
  bookHeader:SetPoint("TOPLEFT", chartSection, "BOTTOMLEFT", 2, -30)
  bookHeader:SetPoint("TOPRIGHT", chartSection, "BOTTOMRIGHT", -16, -30)
  bookHeader:SetHeight(18)
  local priceRightInset = 4
  local function headerText(text, description)
    local column = CreateFrame("Frame", nil, bookHeader)
    local label = ui.Text(column, "tiny", "muted", "semi")
    label:SetText(text)
    column:SetSize(label:GetStringWidth(), 18)
    label:SetAllPoints()
    column:EnableMouse(true)
    ui.HelpTip(column, text, { description })
    return column
  end
  local supplyHeader = headerText("SUPPLY",
    "Total items in this row and all rows above it, including earlier rows at the same price and your own listings.")
  supplyHeader:SetPoint("LEFT", bookHeader, "LEFT", 4, 0)
  local unitsHeader = headerText("UNITS", "Number of individual items offered in this row.")
  local priceHeader = ui.Text(bookHeader, "tiny", "muted", "semi")
  priceHeader:SetText("UNIT PRICE")
  local bookDivider = bookHost:CreateTexture(nil, "BORDER")
  bookDivider:SetPoint("TOPLEFT", bookHeader, "BOTTOMLEFT", 0, -1)
  bookDivider:SetPoint("TOPRIGHT", bookHeader, "BOTTOMRIGHT", 0, -1)
  bookDivider:SetHeight(1)
  bookDivider:SetColorTexture(1, 1, 1, 0.14)
  local depthPane = CreateFrame("Frame", nil, bookHost)
  depthPane:SetPoint("TOPLEFT", bookDivider, "BOTTOMLEFT", 0, -1)
  depthPane:SetPoint("BOTTOMRIGHT", stockInfo, "TOPRIGHT", 2, 8)
  local depthScroll, depthContent = ui.Scrollbar(depthPane)
  local function makeDepthRow(index)
    local row = CreateFrame("Button", nil, depthContent)
    row:SetHeight(24)
    row:RegisterForClicks("LeftButtonUp")
    row:SetScript("OnClick", function(self)
      awaitingInitialPrice = false
      setPriceCopper(self.unitPrice)
    end)
    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.08)
    row.selection = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.selection:SetAllPoints()
    row.selection:SetColorTexture(1, 0.78, 0.16, 0.10)
    row.selection:Hide()
    row.stripe = row:CreateTexture(nil, "BACKGROUND", nil, -1)
    row.stripe:SetAllPoints()
    row.stripe:SetColorTexture(1, 1, 1, 0.025)
    row.previousBar = row:CreateTexture(nil, "BACKGROUND")
    row.previousBar:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -2)
    row.previousBar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 2)
    row.previousBar:SetColorTexture(0.55, 0.58, 0.63, 0.28)
    row.otherBar = row:CreateTexture(nil, "BACKGROUND")
    row.otherBar:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -2)
    row.otherBar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 2)
    row.otherBar:SetColorTexture(1, 0.78, 0.16, 0.42)
    row.ownBar = row:CreateTexture(nil, "BACKGROUND")
    row.ownBar:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -2)
    row.ownBar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 2)
    row.ownBar:SetColorTexture(0.2, 0.82, 0.38, 0.72)
    row.rule = row:CreateTexture(nil, "BORDER")
    row.rule:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
    row.rule:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
    row.rule:SetHeight(1)
    row.rule:SetColorTexture(1, 1, 1, 0.045)
    row.price = ui.Text(row, "small", "teal")
    row.price:SetPoint("RIGHT", row, "RIGHT", -priceRightInset, 0)
    row.price:SetJustifyH("LEFT")
    row.price:SetWordWrap(false)
    row.status = ui.Text(row, "tiny", "text")
    row.status:SetJustifyH("LEFT")
    row.status:SetWordWrap(false)
    row.units = ui.Text(row, "small", "sub")
    row.units:SetJustifyH("LEFT")
    row.status:SetPoint("LEFT", row.units, "RIGHT", 6, 0)
    row.cumulative = ui.Text(row, "small", "text")
    row.cumulative:SetJustifyH("RIGHT")
    depthRows[index] = row
    return row
  end

  local rows, colors = {}, ui.Colors()
  local selectedMarketGroup
  local function selectItem(group)
    local changed = not selectedMarketGroup or selectedMarketGroup.key ~= group.key
    selectedMarketGroup = group
    refresh()
    if changed and selectedMarketGroup then
      local searchKey = groupMarketKey(selectedMarketGroup)
      if searchKey then lastMarketQuery[searchKey] = nil end
      if updateMarket then updateMarket() end
    end
  end
  local bagMenu = ui.Surface(panel, "bg1", "border")
  bagMenu:SetSize(158, 32)
  bagMenu:SetFrameStrata("DIALOG")
  bagMenu:SetClampedToScreen(true)
  bagMenu:Hide()
  local favoriteButton = ui.Button(bagMenu, "Add to favorites", 150, 24)
  favoriteButton:SetPoint("CENTER")
  local menuItemKey
  local function bagFavorites()
    local favorites = MidasAuctionsDB and MidasAuctionsDB.bagFavorites
    return type(favorites) == "table" and favorites or nil
  end
  local function openBagMenu(button)
    ui.HideTip()
    menuItemKey = button.item.key
    local favorites = bagFavorites()
    favoriteButton.text:SetText(favorites and favorites[menuItemKey] and "Remove from favorites" or "Add to favorites")
    bagMenu:ClearAllPoints()
    bagMenu:SetPoint("BOTTOMLEFT", button, "TOPLEFT", 0, 3)
    bagMenu:Show()
  end
  pcall(bagMenu.RegisterEvent, bagMenu, "GLOBAL_MOUSE_DOWN")
  bagMenu:SetScript("OnEvent", function(self)
    if self:IsShown() and not self:IsMouseOver() then self:Hide() end
  end)
  panel:HookScript("OnHide", function() bagMenu:Hide() end)

  local gridRevision, gridColumns, gridSelection
  local function drawBagGrid(grid, items, columns)
    local size, step = 32, 38
    for i, item in ipairs(items) do
      local button = grid.buttons[i]
      if not button then
        button = CreateFrame("Button", nil, grid.content)
        button:SetSize(size, size)
        button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        button.selection = button:CreateTexture(nil, "BACKGROUND")
        button.selection:SetAllPoints()
        button.selection:SetColorTexture(palette.accent[1], palette.accent[2], palette.accent[3], 1)
        button.icon = button:CreateTexture(nil, "ARTWORK")
        button.icon:SetPoint("TOPLEFT", 2, -2)
        button.icon:SetPoint("BOTTOMRIGHT", -2, 2)
        button.count = ui.Text(button, 12, "text", "semi")
        button.count:SetPoint("BOTTOMRIGHT", -4, 3)
        button.countBacking = button:CreateTexture(nil, "ARTWORK", nil, 1)
        button.countBacking:SetPoint("TOPLEFT", button.count, "TOPLEFT", -2, 1)
        button.countBacking:SetPoint("BOTTOMRIGHT", button.count, "BOTTOMRIGHT", 2, -1)
        button.countBacking:SetColorTexture(0, 0, 0, 0.9)
        button:SetScript("OnEnter", function(self)
          ui.ShowItemTip(self, self.item.link or self.item.itemID)
        end)
        button:SetScript("OnLeave", function() ui.HideTip() end)
        button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        button:SetScript("OnClick", function(self, mouseButton)
          if mouseButton == "RightButton" then
            openBagMenu(self)
          else
            selectItem(self.item)
          end
        end)
        grid.buttons[i] = button
      end
      button.item = item
      local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(item.itemID))
        or (GetItemIcon and GetItemIcon(item.itemID)) or "Interface\\Icons\\INV_Misc_QuestionMark"
      button.icon:SetTexture(icon)
      button.selection:SetShown(matchesSelection(item, selectedMarketGroup))
      button.count:SetText(item.qty > 1 and tostring(item.qty) or "")
      button.countBacking:SetShown(item.qty > 1)
      button:ClearAllPoints()
      local index = i - 1
      button:SetPoint("TOPLEFT", grid.content, "TOPLEFT", (index % columns) * step,
        -math.floor(index / columns) * step)
      button:Show()
    end
    for i = #items + 1, #grid.buttons do grid.buttons[i]:Hide() end
    grid.empty:SetShown(#items == 0)
    grid.content:SetHeight(math.max(1, math.ceil(#items / columns) * step))
  end
  local function layoutBagGrid()
    local columns = math.max(1, math.floor((bagGrid.viewport:GetWidth() - 8) / 38))
    if gridRevision == displayedBagRevision and gridColumns == columns and gridSelection == selectedMarketGroup then return end
    bagMenu:Hide()
    gridRevision, gridColumns, gridSelection = displayedBagRevision, columns, selectedMarketGroup
    local favorites = bagFavorites()
    local starred, remaining = {}, {}
    for _, item in ipairs(bagItems) do
      local items = favorites and favorites[item.key] and starred or remaining
      items[#items + 1] = item
    end
    drawBagGrid(favoritesGrid, starred, columns)
    drawBagGrid(bagGrid, remaining, columns)
  end
  favoriteButton:SetScript("OnClick", function()
    if not menuItemKey or not bagItemsByKey[menuItemKey] then bagMenu:Hide(); return end
    if not MidasAuctionsDB then MidasAuctionsDB = {} end
    local favorites = bagFavorites() or {}
    MidasAuctionsDB.bagFavorites = favorites
    if favorites[menuItemKey] then
      favorites[menuItemKey] = nil
    else
      favorites[menuItemKey] = true
    end
    gridRevision = nil
    layoutBagGrid()
  end)
  bagGrid.viewport:HookScript("OnSizeChanged", layoutBagGrid)
  local nextStatusRefresh = 0
  local selectedCharacters
  local filterButton = ui.Button(leftPane, "Characters: All", 140, 24)
  filterButton:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -1)
  local scanUndercuts = ui.Button(leftPane, "Scan undercuts", 128, 24)
  scanUndercuts:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -14, -1)
  local autoUndercuts = MidasAuctionsDB and MidasAuctionsDB.autoUndercuts == true or false
  local nextAutoUndercut = 0
  local autoUndercutToggle = ui.Checkbox(leftPane, "Auto-refresh", function(checked)
    if not MidasAuctionsDB then MidasAuctionsDB = {} end
    MidasAuctionsDB.autoUndercuts = checked
    autoUndercuts = checked
    if checked then
      nextAutoUndercut = GetTime()
    elseif undercutScan and undercutScan.automatic then
      undercutScan = nil
      refreshTab()
    end
  end)
  autoUndercutToggle:SetPoint("RIGHT", scanUndercuts, "LEFT", -10, 0)
  autoUndercutToggle:SetChecked(autoUndercuts)
  local groupAuctions = not MidasAuctionsDB or MidasAuctionsDB.groupAuctions ~= false
  local groupToggle = ui.Checkbox(leftPane, "Group auctions", function(checked)
    if not MidasAuctionsDB then MidasAuctionsDB = {} end
    MidasAuctionsDB.groupAuctions = checked
    groupAuctions = checked
    if refresh then
      scroll:SetVerticalScroll(0)
      refresh()
    end
  end)
  groupToggle:SetPoint("LEFT", filterButton, "RIGHT", 10, 0)
  groupToggle:SetChecked(groupAuctions)
  local filterMenu = CreateFrame("Frame", nil, panel, "BackdropTemplate")
  filterMenu:SetFrameStrata("DIALOG")
  filterMenu:SetWidth(190)
  filterMenu:SetClampedToScreen(true)
  if filterMenu.SetBackdrop then
    filterMenu:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    filterMenu:SetBackdropColor(0.06, 0.06, 0.08, 0.98)
  end
  filterMenu:Hide()
  local filterRows = {}
  local function rebuildFilter()
    local chars = MidasAuctionsDB and MidasAuctionsDB.characters or {}
    local faction = playerFaction()
    local names = {}
    for key, entry in pairs(chars) do
      if faction and entry.faction == faction then
        names[#names + 1] = { key = key, label = (entry.name or key) .. (entry.realm and (" - " .. entry.realm) or "") }
      end
    end
    table.sort(names, function(a, b) return a.label:lower() < b.label:lower() end)
    for i = 1, #filterRows do filterRows[i]:Hide() end
    local function addFilterRow(label, key, index, isAll)
      local button = filterRows[index]
      if not button then
        button = CreateFrame("Button", nil, filterMenu)
        button:SetHeight(22)
        button.text = ui.Text(button, "small", "text")
        button.text:SetPoint("LEFT", button, "LEFT", 8, 0)
        button.text:SetPoint("RIGHT", button, "RIGHT", -4, 0)
        button.text:SetJustifyH("LEFT")
        filterRows[index] = button
      end
      button:ClearAllPoints()
      button:SetPoint("TOPLEFT", filterMenu, "TOPLEFT", 4, -4 - ((index - 1) * 22))
      button:SetPoint("TOPRIGHT", filterMenu, "TOPRIGHT", -4, -4 - ((index - 1) * 22))
      local checked = isAll and not selectedCharacters or (not isAll and selectedCharacters and selectedCharacters[key])
      button.text:SetText((checked and "[x] " or "[ ] ") .. label)
      button:SetScript("OnClick", function()
        if isAll then
          selectedCharacters = nil
        else
          if not selectedCharacters then
            selectedCharacters = { [key] = true }
          else
            selectedCharacters[key] = not selectedCharacters[key] or nil
            if not next(selectedCharacters) then selectedCharacters = nil end
          end
        end
        auctionGroups = nil
        filterMenu:Hide()
        refresh()
      end)
      button:Show()
    end
    addFilterRow("All characters", nil, 1, true)
    for i, character in ipairs(names) do addFilterRow(character.label, character.key, i + 1, false) end
    filterMenu:SetHeight(8 + math.max(1, #names + 1) * 22)
    local count, onlyKey = 0, nil
    for key, entry in pairs(chars) do
      if faction and entry.faction == faction and (not selectedCharacters or selectedCharacters[key]) then
        count, onlyKey = count + 1, key
      end
    end
    filterButton.text:SetText(selectedCharacters and (count == 1 and ("Character: " .. ((chars[onlyKey] and chars[onlyKey].name) or onlyKey)) or ("Characters: " .. count)) or "Characters: All")
    characterHeader:SetShown(not (selectedCharacters and count == 1))
    return selectedCharacters and count == 1 and onlyKey or nil
  end
  filterButton:SetScript("OnClick", function()
    rebuildFilter()
    if filterMenu:IsShown() then filterMenu:Hide() else filterMenu:ClearAllPoints(); filterMenu:SetPoint("TOPRIGHT", filterButton, "BOTTOMRIGHT", 0, -2); filterMenu:Show() end
  end)
  local function setColor(fontString, key)
    local c = colors[key] or colors.text
    fontString:SetTextColor(c[1], c[2], c[3], c[4] or 1)
  end
  local function setItemQualityColor(fontString, quality)
    local getColor = (C_Item and C_Item.GetItemQualityColor) or _G.GetItemQualityColor
    if quality ~= nil and getColor then
      local ok, r, g, b = pcall(getColor, quality)
      if ok and r and g and b then
        fontString:SetTextColor(r, g, b, 1)
        return
      end
    end
    setColor(fontString, "accent")
  end

  local function refreshOfferbook(group)
    local oldKey = groupPriceKey(activeGroup)
    local nextKey = groupPriceKey(group)
    local differentItem = nextKey ~= oldKey and not (group and matchesSelection(group, activeGroup))
    if nextKey ~= oldKey then
      quantityInput:ClearFocus()
      depthScroll:SetVerticalScroll(0)
    end
    activeGroup = group
    migrateQuantity(group)
    if differentItem then
      awaitingInitialPrice = group ~= nil
      setPriceCopper(nil)
    end
    refreshScanPrices(group)
    updateSalesLock()
    for i = 1, #depthRows do depthRows[i]:Hide() end
    if not group or not group.marketKey then
      depthPane:Hide()
      updateQuantity(0)
      stockInfo:SetText("In your bags: 0 · Listed: 0")
      depositInfo:SetText("Deposit: —")
      bookIconFrame:Hide()
      bookSummary:Hide()
      bookHeader:Hide()
      bookDivider:Hide()
      bookTitle:Hide()
      bookMessage:SetText("Select an item to view its offer book.")
      bookMessage:Show()
      return
    end
    local key = groupMarketKey(group)
    local quote = marketQuotes[key]
    local status = quoteStatus(quote)
    if awaitingInitialPrice and quote and quote.low then
      awaitingInitialPrice = false
      setPriceCopper(quote.low)
    end
    local bagStock = group.qty
    if not bagStock then
      local _, stock = findBagStock(group)
      bagStock = stock
    end
    local listedStock = 0
    for _, auction in ipairs(group.auctions) do
      if not auction.sold then listedStock = listedStock + (tonumber(auction.count) or 0) end
    end
    stockInfo:SetText("In your bags: " .. tostring(bagStock or 0) .. " · Listed: " .. tostring(listedStock))
    updateQuantity(bagStock)
    bookTitle:SetText(group.name .. (listedStock > 0 and (" × " .. listedStock) or ""))
    local displayRows = quote and quote.rows or {}
    local icon = group.itemID and ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(group.itemID))
      or (GetItemIcon and GetItemIcon(group.itemID)))
    if icon then bookIcon:SetTexture(icon) end
    bookIconFrame:SetShown(icon ~= nil)
    if #displayRows == 0 then
      depthPane:Hide()
      bookTitle:Show()
      local emptyStatus = status
      if auctionHouseOpen then
        if not key then
          emptyStatus = "Auction House item key unavailable"
        elseif searchConflictsWithMidasScan() then
          emptyStatus = "Waiting for Midas scan"
        elseif modernAH and not C_AuctionHouse.SendSearchQuery then
          emptyStatus = "Item searches unavailable on this client"
        elseif marketErrors[key] then
          emptyStatus = marketErrors[key]
        elseif marketRequest and marketRequest.key == key then
          emptyStatus = "Waiting for Auction House response"
        elseif modernAH and C_AuctionHouse.IsThrottledMessageSystemReady
          and not C_AuctionHouse.IsThrottledMessageSystemReady() then
          emptyStatus = "Waiting for Auction House readiness"
        end
      end
      bookSummary:SetText(quote and ("No buyouts found · " .. status) or emptyStatus)
      bookSummary:Show()
      bookHeader:Hide()
      bookDivider:Hide()
      bookMessage:Hide()
      return
    end
    bookTitle:Show()
    bookSummary:Show()
    bookHeader:Show()
    bookDivider:Show()
    bookMessage:Hide()
    depthContent:SetHeight(#displayRows * 24)
    depthPane:Show()
    bookSummary:SetText(tostring(quote.priceCount) .. " price levels · " .. tostring(quote.units)
      .. " units · " .. status .. " · " .. math.floor(GetTime() - quote.checked) .. "s ago")

    local priceWidth, supplyWidth = 0, 0
    for i, entry in ipairs(displayRows) do
      local row = depthRows[i] or makeDepthRow(i)
      row.price:SetText(moneyWithCoins(entry.price, true))
      row.cumulative:SetText(tostring(entry.cum))
      priceWidth = math.max(priceWidth, math.ceil(row.price:GetStringWidth()))
      supplyWidth = math.max(supplyWidth, math.ceil(row.cumulative:GetStringWidth()))
    end
    local priceLeftInset = priceRightInset + priceWidth
    local barStart = 4 + supplyWidth + 8
    priceHeader:SetPoint("LEFT", bookHeader, "RIGHT", -priceLeftInset, 0)
    unitsHeader:SetPoint("LEFT", bookHeader, "LEFT", math.max(barStart + 4, 12 + supplyHeader:GetWidth()), 0)
    local scale = math.max(0, depthContent:GetWidth() - barStart - priceLeftInset - 8) / quote.units
    for i, entry in ipairs(displayRows) do
      local row = depthRows[i]
      row.unitPrice = entry.price
      row.stripe:SetShown(entry.priceIndex % 2 == 0)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", depthContent, "TOPLEFT", 0, -((i - 1) * 24))
      row:SetPoint("RIGHT", depthContent, "RIGHT", 0, 0)
      local previousWidth = entry.previous * scale
      local quantityWidth = entry.qty * scale
      local function placeBar(bar, x, barWidth)
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", row, "TOPLEFT", x, -2)
        bar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", x, 2)
        bar:SetWidth(math.max(0.01, barWidth))
        bar:SetShown(barWidth > 0)
      end
      placeBar(row.previousBar, barStart, previousWidth)
      placeBar(row.otherBar, barStart + previousWidth, entry.own and 0 or quantityWidth)
      placeBar(row.ownBar, barStart + previousWidth, entry.own and quantityWidth or 0)
      row.status:SetText(entry.ageUnknown and "Age unknown" or "")
      row.price:SetWidth(priceWidth)
      row.status:SetPoint("RIGHT", row, "RIGHT", -priceLeftInset - 8, 0)
      row.cumulative:SetPoint("RIGHT", row, "LEFT", barStart - 8, 0)
      row.units:SetPoint("LEFT", row, "LEFT", barStart + 4, 0)
      row.units:SetText(tostring(entry.qty))
      if entry.own then
        setColor(row.units, "green")
      else
        setColor(row.units, "sub")
      end
      row:Show()
    end
    highlightPriceRow()
  end

  local expandedAuctions = {}
  local function makeMoneyColumn(row, offset)
    local text = ui.Text(row, "small", "text")
    text:SetPoint("RIGHT", row, "RIGHT", offset, 0)
    text:SetWidth(76)
    text:SetJustifyH("RIGHT")
    text:SetWordWrap(false)
    return text
  end
  local function coloredMoney(copper)
    if copper < 100 then
      return string.format("|cffcd7f50%dc|r", copper)
    elseif copper < 10000 then
      return string.format("|cffc0c0c0%ds|r |cffcd7f50%02dc|r", math.floor(copper / 100), copper % 100)
    else
      local gold = math.floor(copper / 10000)
      local silver = math.floor(copper / 100) % 100
      return string.format("|cffffd100%dg|r |cffc0c0c0%02ds|r |cffcd7f50%02dc|r", gold, silver, copper % 100)
    end
  end

  local function setMoneyColumn(column, copper)
    copper = math.floor(tonumber(copper) or 0)
    column:SetText(copper > 0 and coloredMoney(copper) or "")
  end

  local function makePressureBackground(row, text)
    local background = row:CreateTexture(nil, "BACKGROUND", nil, 2)
    background:SetPoint("TOPLEFT", text, "LEFT", 0, ROW_HEIGHT / 2)
    background:SetPoint("BOTTOMRIGHT", text, "RIGHT", 2, -ROW_HEIGHT / 2)
    background:Hide()
    return background
  end

  local function makeRow(index)
    local row = CreateFrame("Button", nil, content)
    row:SetHeight(ROW_HEIGHT)
    row.stripe = row:CreateTexture(nil, "BACKGROUND")
    row.stripe:SetAllPoints()
    row.stripe:SetColorTexture(1, 1, 1, 0.025)
    row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
    row.highlight:SetAllPoints()
    row.highlight:SetColorTexture(1, 1, 1, 0.05)
    row.selection = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.selection:SetAllPoints()
    row.selection:SetColorTexture(1, 0.78, 0.16, 0.11)
    row.selection:Hide()
    row.quantity = ui.Text(row, "small", "sub")
    row.quantity:SetPoint("LEFT", row, "LEFT", 16, 0)
    row.quantity:SetWidth(38)
    row.quantity:SetJustifyH("RIGHT")
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("LEFT", row, "LEFT", 59, 0)
    row.listing = ui.Text(row, "small", "text", "medium")
    row.listing:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
    row.listing:SetPoint("RIGHT", row, "RIGHT", -500 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
    row.listing:SetJustifyH("LEFT")
    row.listing:SetWordWrap(false)
    row.character = ui.Text(row, "tiny", "sub")
    row.character:SetPoint("RIGHT", row, "RIGHT", -430 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
    row.character:SetWidth(66)
    row.character:SetJustifyH("RIGHT")

    row.price = makeMoneyColumn(row, -270 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH)
    row.active = ui.Text(row, "small", "text")
    row.active:SetPoint("RIGHT", row, "RIGHT", -270 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
    row.active:SetWidth(ACTIVE_COLUMN_WIDTH - 2)
    row.active:SetJustifyH("RIGHT")
    row.current = ui.Text(row, "small", "text")
    row.current:SetPoint("RIGHT", row, "RIGHT", -45 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
    row.current:SetWidth(66)
    row.current:SetJustifyH("RIGHT")
    row.current:SetWordWrap(false)
    row.currentBackground = makePressureBackground(row, row.current)
    row.ahead = ui.Text(row, "small", "text")
    row.ahead:SetPoint("RIGHT", row, "RIGHT", -TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH - 1, 0)
    row.ahead:SetWidth(42)
    row.ahead:SetJustifyH("RIGHT")
    row.ahead:SetWordWrap(false)
    row.aheadBackground = makePressureBackground(row, row.ahead)
    row.stock = ui.Text(row, "tiny", "sub")
    row.stock:SetPoint("RIGHT", row, "RIGHT", -390 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
    row.stock:SetWidth(38)
    row.stock:SetJustifyH("RIGHT")
    row.stock:SetWordWrap(false)
    row.bank = ui.Text(row, "tiny", "sub")
    row.bank:SetPoint("RIGHT", row, "RIGHT", -350 - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
    row.bank:SetWidth(38)
    row.bank:SetJustifyH("RIGHT")
    row.bank:SetWordWrap(false)
    row.sale = makeMoneyColumn(row, -192 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH)
    row.incoming = makeMoneyColumn(row, -114 - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH)
    row.remaining = ui.Text(row, "small", "sub")
    row.remaining:SetPoint("RIGHT", -CANCEL_COLUMN_WIDTH, 0)
    row.remaining:SetWidth(TIME_COLUMN_WIDTH - 4)
    row.remaining:SetJustifyH("RIGHT")
    local expand = ui.Button(row, "", 14, 16)
    expand:SetPoint("LEFT", row, "LEFT", 0, 0)
    expand:SetScript("OnClick", function()
      expandedAuctions[row.groupKey] = not expandedAuctions[row.groupKey] or nil
      refresh()
    end)
    row.expand = expand
    row.cancel = ui.Button(row, "×", 14, 16)
    setColor(row.cancel.text, "red")
    row.cancel:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    ui.HelpTip(row.cancel, "Cancel auction", { "Opens a confirmation for this listing." })
    row.cancel:SetScript("OnClick", function()
      if row.cancelAuction then confirmCancelAuction(row.cancelAuction) end
    end)
    row:SetScript("OnEnter", function(self)
      if self.link or self.itemID then ui.ShowItemTip(self, self.link or self.itemID) end
    end)
    row:SetScript("OnLeave", function() ui.HideTip() end)
    row:SetScript("OnClick", function(self, button)
      if self.group then selectItem(self.group) end
      if button == "RightButton" and (self.itemID or self.link) then
        ui.ItemMenu(self.itemID or self.link)
      end
    end)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    rows[index] = row
    return row
  end

  local function setRowCancel(row, auction, ownCharacter)
    row.cancelAuction = nil
    if auctionHouseOpen and ownCharacter and auction and not auction.sold and not auction.awaitOwnedUntil
      and StaticPopup_Show and StaticPopupDialogs and StaticPopupDialogs[cancelDialog] then
      if modernAH then
        if auction.auctionID and auction.auctionID > 0 and C_AuctionHouse.CancelAuction
          and C_AuctionHouse.CanCancelAuction then
          row.cancelAuction = auction
        end
      elseif legacyAuctionIndices[auction] and CancelAuction and CanCancelAuction then
        row.cancelAuction = auction
      end
    end
    row.cancel:SetShown(row.cancelAuction ~= nil)
  end

  local function setRowExpiry(row, auction, group, now)
    row.expiresAt, row.estimatedExpiry = auctionExpiry(auction, group)
    row.sold = auction and auction.sold
    row.delivered = auction and auction.mailInvoice ~= nil
    row.remaining:SetText(remainingText(row.expiresAt, row.estimatedExpiry, now, row.sold, row.delivered))
  end
  local pressureYellow = { 1, 0.82, 0.2 }
  local pressureAlpha = 0.10
  local function setPressureColor(background, value, yellowAt, redAt)
    if value == nil then
      background:Hide()
      return
    end
    if value <= 0 then
      local green = colors.green
      background:SetColorTexture(green[1], green[2], green[3], pressureAlpha)
    else
      local from, to, blend
      if value <= yellowAt then
        from, to, blend = colors.green, pressureYellow, value / yellowAt
      else
        from, to = pressureYellow, colors.red
        blend = math.min(1, (value - yellowAt) / (redAt - yellowAt))
      end
      background:SetColorTexture(
        from[1] + (to[1] - from[1]) * blend,
        from[2] + (to[2] - from[2]) * blend,
        from[3] + (to[3] - from[3]) * blend, pressureAlpha)
    end
    background:Show()
  end

  local function setCompetition(row, difference, ownPrice, ahead, quote, uncertainAhead)
    local marker = ""
    if quote then
      if quote.partial then marker = "*" end
      local status = quoteStatus(quote)
      if status == "Stale" or status == "Cached" then marker = marker .. "~" end
    end
    local deltaText = ""
    if difference then
      local sign = difference > 0 and "+" or difference < 0 and "-" or ""
      deltaText = sign .. coloredMoney(math.abs(difference)) .. marker
    end
    row.current:SetText(deltaText)
    local aheadMarker = uncertainAhead and not quote.partial and ("*" .. marker) or marker
    row.ahead:SetText(ahead and (tostring(ahead) .. aheadMarker) or "")
    setPressureColor(row.currentBackground, difference and (-difference / ownPrice), 0.02, 0.10)
    setPressureColor(row.aheadBackground, ahead, 5, 25)
  end
  local lastCountdown
  leftPane:SetScript("OnUpdate", function(self, elapsed)
    self.countdownElapsed = (self.countdownElapsed or 0) + elapsed
    if self.countdownElapsed < 0.25 then return end
    self.countdownElapsed = 0
    local now = auctionClock()
    if now == lastCountdown then return end
    lastCountdown = now
    if mailboxMetric.nextEstimateAt and now >= mailboxMetric.nextEstimateAt then
      mailboxMetric.nextEstimateAt = nil
      refreshTab()
    end
    for _, row in ipairs(rows) do
      if row:IsShown() and row.expiresAt and not row.delivered then
        local text = remainingText(row.expiresAt, row.estimatedExpiry, now, row.sold)
        if row.remaining:GetText() ~= text then row.remaining:SetText(text) end
      end
    end
  end)

  local refreshPending
  refresh = function()
    refreshPending = false
    nextStatusRefresh = GetTime() + 5
    refreshBagItems()
    local onlyCharacter = rebuildFilter()
    local groups = auctionGroups
    if not groups then
      local groupsByKey
      groups, groupsByKey = {}, {}
      local characters = MidasAuctionsDB and MidasAuctionsDB.characters or {}
      local faction = playerFaction()
      local knownKeys = {}
      if modernAH then
        for _, snapshot in pairs(characters) do
          for _, auction in ipairs(snapshot.auctions or {}) do
            if auction.marketKey and auction.auctionItemKey then
              knownKeys[auction.marketKey] = auction.auctionItemKey
            end
          end
        end
      end
      for characterKey, snapshot in pairs(characters) do
        if faction and snapshot.faction == faction and (not selectedCharacters or selectedCharacters[characterKey]) then
          local modernSnapshot = snapshot.modern
          if modernSnapshot == nil then modernSnapshot = modernAH end
          for _, auction in ipairs(snapshot.auctions or {}) do
            local itemKey = auction.key or auction.itemID or auction.link or auction.name
            local key = tostring(itemKey) .. "::" .. characterKey
            local group = groupsByKey[key]
            if not group then
              group = { key = key, itemID = auction.itemID, link = auction.link, marketKey = auction.marketKey,
                auctionItemKey = modernAH and knownAuctionItemKey(auction, knownKeys) or nil,
                name = auction.name, quality = auction.quality, characterKey = characterKey,
                characterName = snapshot.name or characterKey, auctions = {},
                capturedAt = tonumber(snapshot.updated), modernSnapshot = modernSnapshot }
              groupsByKey[key] = group
              groups[#groups + 1] = group
            end
            if group.quality == nil then group.quality = auction.quality end
            group.auctions[#group.auctions + 1] = auction
          end
        end
      end
      for _, group in ipairs(groups) do
        table.sort(group.auctions, function(a, b)
          local aSold, bSold = a.sold == true, b.sold == true
          if aSold ~= bSold then return aSold end
          local aExpiry = auctionExpiry(a, group) or math.huge
          local bExpiry = auctionExpiry(b, group) or math.huge
          if aExpiry ~= bExpiry then return aExpiry < bExpiry end
          return (a.timeLeft or 99) < (b.timeLeft or 99)
        end)
      end
      table.sort(groups, function(a, b)
        if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
        if a.characterName:lower() ~= b.characterName:lower() then
          return a.characterName:lower() < b.characterName:lower()
        end
        return a.key < b.key
      end)
      auctionGroups = groups
    end
    local characterKey = currentCharacter()
    local selectedKey = selectedMarketGroup and selectedMarketGroup.key
    local selectedGroup = bagItemsByKey[selectedKey]
    if not selectedGroup then
      for _, group in ipairs(groups) do
        if group.key == selectedKey then selectedGroup = group; break end
      end
    end
    local missingSelection = not selectedGroup and selectedMarketGroup ~= nil
    if not selectedGroup then
      selectedGroup = selectedMarketGroup or groups[1] or bagItems[1]
    end
    if selectedGroup and selectedGroup.qty then
      local snapshot = MidasAuctionsDB and MidasAuctionsDB.characters and MidasAuctionsDB.characters[characterKey]
      selectedGroup.qty = bagItemsByKey[selectedGroup.key] and selectedGroup.qty or 0
      selectedGroup.auctions = {}
      for _, auction in ipairs(snapshot and snapshot.auctions or {}) do
        if matchesSelection(auction, selectedGroup) then
          selectedGroup.auctions[#selectedGroup.auctions + 1] = auction
        end
      end
    elseif missingSelection then
      local snapshot = MidasAuctionsDB and MidasAuctionsDB.characters
        and MidasAuctionsDB.characters[selectedGroup.characterKey]
      local auctions = {}
      for _, auction in ipairs(snapshot and snapshot.auctions or {}) do
        if matchesSelection(auction, selectedGroup) then auctions[#auctions + 1] = auction end
      end
      selectedGroup.auctions = auctions
    end
    selectedMarketGroup = selectedGroup
    layoutBagGrid()
    local getItemCount = (C_Item and C_Item.GetItemCount) or _G.GetItemCount
    local now = auctionClock()
    local onSale, incoming, auctionsCount, soldAuctions = 0, 0, 0, 0
    local mailboxGold, mailboxCached, mailboxPartial, oldestMailboxCheck = nil, false, false, nil
    local estimatedGold = 0
    mailboxMetric.nextEstimateAt = nil
    local characters = ownedSnapshots()
    local faction = playerFaction()
    for key, snapshot in pairs(characters) do
      if faction and snapshot.faction == faction and (not selectedCharacters or selectedCharacters[key]) then
        local mailbox = snapshot.mailbox
        if mailbox then
          mailboxGold = (mailboxGold or 0) + mailbox.gold
          mailboxCached = mailboxCached or not previousInbox or key ~= characterKey
          oldestMailboxCheck = math.min(oldestMailboxCheck or mailbox.checked, mailbox.checked)
        end
        mailboxPartial = mailboxPartial or not mailbox or not mailbox.complete
      end
    end
    local entries = {}
    local canScanUndercuts = false
    for _, group in ipairs(groups) do
      local groupActive, groupSale, groupIncoming, groupQuantity, groupOwnLow = 0, 0, 0, 0, nil
      local unknownSoldQuantity, soldQuantity = false, 0
      local oldestActive, lowestAuctionID, nextPayout, nextPayoutAt, deliveredSale
      local item = group.link or group.itemID
      local bags, bank
      local details = groupAuctions and #group.auctions > 1 and expandedAuctions[group.key] and {} or nil
      if group.characterKey == characterKey and item and getItemCount then
        bags = getItemCount(item)
        local total = getItemCount(item, true)
        if bags and total then
          bank = math.max(0, total - bags)
        end
        bags = bags and bags > 0 and bags or nil
        bank = bank and bank > 0 and bank or nil
      end
      local key = groupMarketKey(group)
      local quote = undercutQuotes[key]
      local summary = {
        group = group, item = group.name:lower(), character = group.characterName:lower(),
        bags = bags, bank = bank, quote = quote,
        icon = group.itemID and ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(group.itemID))
          or (GetItemIcon and GetItemIcon(group.itemID))),
        selected = matchesSelection(group, selectedGroup),
      }
      for _, auction in ipairs(group.auctions) do
        local gross = auction.price or 0
        local proceeds = auction.sold and (auction.mailMoney or auction.payoutEstimate or netProceeds(gross)) or 0
        local ownPrice = not auction.sold and tonumber(auction.unitPrice) or nil
        if ownPrice and ownPrice <= 0 then ownPrice = nil end
        local quantity = auction.count or 0
        if auction.sold then
          if auction.mailInvoice then
            deliveredSale = auction
          else
            local payoutAt = auctionExpiry(auction, group)
            if proceeds > 0 and payoutAt then
              if payoutAt <= now then
                estimatedGold = estimatedGold + proceeds
              else
                mailboxMetric.nextEstimateAt = math.min(mailboxMetric.nextEstimateAt or payoutAt, payoutAt)
                incoming = incoming + proceeds
              end
            else
              incoming = incoming + proceeds
            end
            if not nextPayout or (payoutAt and (not nextPayoutAt or payoutAt < nextPayoutAt)) then
              nextPayout, nextPayoutAt = auction, payoutAt
            end
          end
          if quantity > 0 then
            soldQuantity = soldQuantity + quantity
          else
            unknownSoldQuantity = true
          end
          groupIncoming = groupIncoming + proceeds
          soldAuctions = soldAuctions + 1
        else
          -- Within the active listings, auctions are already ordered by expiry.
          oldestActive = oldestActive or auction
          groupActive = groupActive + 1
          onSale = onSale + gross
          groupSale = groupSale + gross
          auctionsCount = auctionsCount + 1
          groupQuantity = groupQuantity + quantity
          local auctionID = auction.auctionID
          if ownPrice and (not groupOwnLow or ownPrice < groupOwnLow
            or (ownPrice == groupOwnLow and (auctionID or 0) > (lowestAuctionID or 0))) then
            groupOwnLow, lowestAuctionID = ownPrice, auctionID
          end
        end
        if not groupAuctions or details then
          local auctionEntries = details or entries
          local difference, ahead, uncertainAhead = competingPosition(quote, ownPrice, auction.auctionID)
          auctionEntries[#auctionEntries + 1] = {
            summary = not details and summary or nil, auction = auction, sold = auction.sold == true,
            active = not auction.sold and 1 or nil,
            order = #auctionEntries + 1, quantity = quantity,
            difference = difference, ahead = ahead, uncertainAhead = uncertainAhead,
            ownPrice = ownPrice, expiresAt = auctionExpiry(auction, group),
            sale = not auction.sold and gross > 0 and gross or nil,
            incoming = auction.sold and proceeds > 0 and proceeds or nil,
          }
        end
      end
      if key and groupOwnLow then canScanUndercuts = true end
      if groupAuctions then
        local timedAuction = oldestActive or nextPayout or deliveredSale
        local difference, ahead, uncertainAhead = competingPosition(quote, groupOwnLow, lowestAuctionID)
        local soldLabel = soldQuantity .. " sold"
        if unknownSoldQuantity then
          soldLabel = soldQuantity > 0 and (soldQuantity .. "+ sold") or "sold"
        end
        entries[#entries + 1] = {
          summary = summary, order = #entries + 1, details = details,
          quantity = groupQuantity > 0 and groupQuantity or nil,
          ownPrice = groupOwnLow, active = groupActive > 0 and groupActive or nil,
          difference = difference, ahead = ahead, uncertainAhead = uncertainAhead,
          sale = groupSale > 0 and groupSale or nil, incoming = groupIncoming > 0 and groupIncoming or nil,
          expiresAt = auctionExpiry(timedAuction, group), timedAuction = timedAuction,
          label = group.name .. " |cff999999" .. soldLabel .. "|r",
        }
      end
    end
    if not undercutScan then scanUndercuts.text:SetText("Scan undercuts") end
    if auctionHouseOpen and not undercutScan and canScanUndercuts
      and (modernAH and C_AuctionHouse.SendSearchQuery or not modernAH and QueryAuctionItems) then
      scanUndercuts:Enable()
    else
      scanUndercuts:Disable()
    end

    local function compareEntries(a, b)
      if a.sold ~= b.sold then
        return a.sold
      end
      local aValue = a[sortColumn] or (a.summary and a.summary[sortColumn])
      local bValue = b[sortColumn] or (b.summary and b.summary[sortColumn])
      if aValue == bValue then return a.order < b.order end
      if aValue == nil then return false end
      if bValue == nil then return true end
      if sortDescending then return aValue > bValue end
      return aValue < bValue
    end
    table.sort(entries, compareEntries)

    local rowIndex, y = 0, 0
    local function nextRow(height)
      rowIndex = rowIndex + 1
      local row = rows[rowIndex] or makeRow(rowIndex)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -y)
      row:SetPoint("RIGHT", content, "RIGHT", -8, 0)
      row.stripe:SetShown((rowIndex % 2) == 0)
      row:SetHeight(height)
      y = y + height
      row:Show()
      return row
    end
    for _, entry in ipairs(entries) do
      local summary, auction = entry.summary, entry.auction
      local group = summary.group
      local details = entry.details
      local label = entry.label
      if auction then
        label = group.name .. (auction.sold and " |cff999999(Sold)|r" or "")
      end
      local quantity, ownPrice = entry.quantity, entry.ownPrice
      local row = nextRow(auction and ROW_HEIGHT or GROUP_HEIGHT)
      row.itemID, row.link = group.itemID, (auction and auction.link) or group.link
      row.groupKey, row.group = group.key, group
      row.selection:SetShown(summary.selected)
      row.character:SetText(onlyCharacter and "" or group.characterName)
      row.character:SetShown(not onlyCharacter)
      row.listing:ClearAllPoints()
      row.listing:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
      row.listing:SetPoint("RIGHT", row, "RIGHT", (onlyCharacter and -430 or -500) - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
      row.listing:SetText(label)
      row.quantity:SetText(quantity and (tostring(quantity) .. " x") or "")
      row.stock:SetText(summary.bags or "")
      row.bank:SetText(summary.bank or "")
      row.icon:SetTexture(summary.icon)
      row.icon:SetShown(summary.icon ~= nil)
      setMoneyColumn(row.price, ownPrice)
      row.active:SetText(entry.active or "")
      setCompetition(row, entry.difference, ownPrice, entry.ahead, summary.quote, entry.uncertainAhead)
      setMoneyColumn(row.sale, entry.sale)
      setMoneyColumn(row.incoming, entry.incoming)
      setItemQualityColor(row.listing, (auction and auction.quality) or group.quality)
      setRowExpiry(row, auction or entry.timedAuction, group, now)
      row.expand:SetShown(not auction and #group.auctions > 1)
      row.expand.text:SetText(details and "−" or "+")
      setRowCancel(row, auction or (#group.auctions == 1 and group.auctions[1]), group.characterKey == characterKey)

      if details then
        table.sort(details, compareEntries)
        for i, detail in ipairs(details) do
          local auction = detail.auction
          local row = nextRow(ROW_HEIGHT)
          row.itemID, row.link, row.groupKey = group.itemID, auction.link or group.link, group.key
          row.group = group
          row.selection:Hide()
          row.expand:Hide()
          setRowCancel(row, auction, group.characterKey == characterKey)
          row.icon:Hide()
          row.character:Hide()
          row.quantity:SetText(tostring(detail.quantity) .. " x")
          row.listing:ClearAllPoints()
          row.listing:SetPoint("LEFT", row.icon, "RIGHT", 12, 0)
          row.listing:SetPoint("RIGHT", row, "RIGHT", (onlyCharacter and -430 or -500) - ACTIVE_COLUMN_WIDTH - TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH, 0)
          row.listing:SetText(auction.sold and "Sold" or ("Auction " .. i))
          setColor(row.listing, "sub")
          setMoneyColumn(row.price, detail.ownPrice)
          row.active:SetText(detail.active or "")
          setCompetition(row, detail.difference, detail.ownPrice, detail.ahead, summary.quote, detail.uncertainAhead)
          row.stock:SetText("")
          row.bank:SetText("")
          setMoneyColumn(row.sale, detail.sale)
          setMoneyColumn(row.incoming, detail.incoming)
          setRowExpiry(row, auction, group, now)
        end
      end

    end

    for i = rowIndex + 1, #rows do rows[i]:Hide() end
    local undercutHeader, aheadHeader = sortHeaders.difference, sortHeaders.ahead
    local undercutWidth = math.ceil(undercutHeader.label:GetStringWidth()) + 4
    local aheadWidth = math.ceil(aheadHeader.label:GetStringWidth()) + 4
    for i = 1, rowIndex do
      local row = rows[i]
      undercutWidth = math.max(undercutWidth, math.ceil(row.current:GetStringWidth()) + 4)
      aheadWidth = math.max(aheadWidth, math.ceil(row.ahead:GetStringWidth()) + 4)
    end
    local undercutOffset = -TIME_COLUMN_WIDTH - CANCEL_COLUMN_WIDTH - aheadWidth - 2
    -- Reclaim unused space from the original 66 px and 42 px columns.
    local shift = 108 - undercutWidth - aheadWidth
    undercutHeader.button:SetPoint("TOPRIGHT", header, "TOPRIGHT", undercutOffset, 0)
    undercutHeader.button:SetWidth(undercutWidth)
    aheadHeader.button:SetWidth(aheadWidth)
    for _, key in ipairs({ "incoming", "sale", "active", "ownPrice", "bank", "bags", "character" }) do
      local column = sortHeaders[key]
      column.button:SetPoint("TOPRIGHT", header, "TOPRIGHT", column.offset + shift, 0)
    end
    for i = 1, rowIndex do
      local row = rows[i]
      row.current:SetPoint("RIGHT", row, "RIGHT", undercutOffset - 1, 0)
      row.current:SetWidth(undercutWidth)
      row.ahead:SetWidth(aheadWidth)
      local timeAndCancel = TIME_COLUMN_WIDTH + CANCEL_COLUMN_WIDTH
      row.incoming:SetPoint("RIGHT", row, "RIGHT", -114 - timeAndCancel + shift, 0)
      row.sale:SetPoint("RIGHT", row, "RIGHT", -192 - timeAndCancel + shift, 0)
      row.active:SetPoint("RIGHT", row, "RIGHT", -270 - timeAndCancel + shift, 0)
      row.price:SetPoint("RIGHT", row, "RIGHT", -270 - ACTIVE_COLUMN_WIDTH - timeAndCancel + shift, 0)
      row.bank:SetPoint("RIGHT", row, "RIGHT", -350 - ACTIVE_COLUMN_WIDTH - timeAndCancel + shift, 0)
      row.stock:SetPoint("RIGHT", row, "RIGHT", -390 - ACTIVE_COLUMN_WIDTH - timeAndCancel + shift, 0)
      row.character:SetPoint("RIGHT", row, "RIGHT", -430 - ACTIVE_COLUMN_WIDTH - timeAndCancel + shift, 0)
      row.listing:SetPoint("RIGHT", row, "RIGHT", (onlyCharacter and -430 or -500)
        - ACTIVE_COLUMN_WIDTH - timeAndCancel + shift, 0)
    end
    metricValues[1]:SetText(moneyWithCoins(onSale))
    metricValues[2]:SetText(moneyWithCoins(incoming))
    local mailboxMarker = (mailboxPartial and "+" or "") .. (mailboxCached and "~" or "")
    mailboxMetric.lastChecked = oldestMailboxCheck
    mailboxMetric.estimatedGold = estimatedGold
    if estimatedGold > 0 then
      metricValues[3]:SetText("≈ " .. moneyWithCoins((mailboxGold or 0) + estimatedGold) .. mailboxMarker)
    else
      metricValues[3]:SetText(mailboxGold and (moneyWithCoins(mailboxGold) .. mailboxMarker) or "—")
    end
    metricValues[4]:SetText(tostring(auctionsCount))
    metricValues[5]:SetText(tostring(soldAuctions))
    for i = 1, #metricValues do setColor(metricValues[i], "text") end
    content:SetHeight(math.max(1, y))
    refreshOfferbook(selectedGroup)
  end

  local function queueUndercutScan(automatic)
    local groups, seen = {}, {}
    for _, group in ipairs(auctionGroups or {}) do
      local key = groupMarketKey(group)
      if key and not seen[key] then
        for _, auction in ipairs(group.auctions) do
          if not auction.sold and (tonumber(auction.unitPrice) or 0) > 0 then
            groups[#groups + 1] = group
            seen[key] = true
            break
          end
        end
      end
    end
    if #groups == 0 then return end
    undercutScan = { groups = groups, next = 1, automatic = automatic }
    scanUndercuts:Disable()
    scanUndercuts.text:SetText("Queued")
    return true
  end

  updateMarket = function()
    if not panel:IsVisible() then return end
    local now = GetTime()
    local scanFinished = undercutScan and not marketRequest and undercutScan.next > #undercutScan.groups
    if scanFinished then
      undercutScan = nil
      nextAutoUndercut = now + AUTO_UNDERCUT_INTERVAL
    end
    if scanFinished or now >= nextStatusRefresh then
      refreshTab()
    end
    if not auctionHouseOpen then return end
    if ownedReloadAt then return end
    local selected = selectedMarketGroup
    local selectedKey = selected and groupMarketKey(selected)
    local postGroup = selectedKey and postedRefreshes[selectedKey]
    local postKey = postGroup and selectedKey
    local waitingForPostRefresh = postKey ~= nil
    if not waitingForPostRefresh then requestAuctions() end
    if marketRequest or now < nextMarketQuery or searchConflictsWithMidasScan() then
      return waitingForPostRefresh
    end
    if modernAH then
      if not C_AuctionHouse.SendSearchQuery then return end
      if C_AuctionHouse.IsThrottledMessageSystemReady
        and not C_AuctionHouse.IsThrottledMessageSystemReady() then return waitingForPostRefresh end
    elseif not (QueryAuctionItems and CanSendAuctionQuery and CanSendAuctionQuery()) then
      return
    end

    if autoUndercuts and not undercutScan and now >= nextAutoUndercut then
      nextAutoUndercut = now + AUTO_UNDERCUT_INTERVAL
      queueUndercutScan(true)
    end

    local group, key
    if postKey then
      group, key = postGroup, postKey
      postedRefreshes[postKey] = nil
    elseif selectedKey and (not lastMarketQuery[selectedKey]
      or (not undercutScan and now - lastMarketQuery[selectedKey] >= SELECTED_REFRESH_INTERVAL)) then
      group, key = selected, selectedKey
    elseif undercutScan then
      local index = undercutScan.next
      group = undercutScan.groups[index]
      key = groupMarketKey(group)
      undercutScan.next = index + 1
      scanUndercuts.text:SetText(string.format("Scanning %d / %d", index, #undercutScan.groups))
    end
    if not group then return end

    local fullBook = key == selectedKey
    if fullBook then lastMarketQuery[key] = now end
    nextMarketQuery = now + 1.5
    marketRequest = { key = key, itemID = group.itemID, itemKey = group.auctionItemKey,
      name = group.name, deadline = now + 6, fullBook = fullBook }
    local ok, err
    if modernAH then
      local sortOrder = Enum and Enum.AuctionHouseSortOrder
      ok, err = pcall(C_AuctionHouse.SendSearchQuery, group.auctionItemKey,
        { { sortOrder = sortOrder and sortOrder.Price or 0, reverseSort = false } }, true)
    else
      marketRequest.suffix = itemSuffix(group.link)
      sendingLegacySearch = true
      ok, err = pcall(QueryAuctionItems, group.name, nil, nil, 0, false, nil, false, true)
      sendingLegacySearch = false
    end
    if not ok then
      marketErrors[key] = "Auction House search failed: " .. tostring(err)
      marketRequest = nil
      refresh()
    end
  end

  scanUndercuts:SetScript("OnClick", function()
    if not auctionHouseOpen or undercutScan then return end
    if queueUndercutScan(false) then updateMarket() end
  end)

  refreshButton:SetScript("OnClick", function()
    if auctionHouseOpen then
      ownedQueryPending = true
      lastMarketQuery = {}
      if modernAH and C_AuctionHouse.HasFullOwnedAuctionResults
        and C_AuctionHouse.HasFullOwnedAuctionResults() then
        captureAuctions()
      end
    end
    refresh()
    updateMarket()
  end)
  refreshTab = function() refreshPending = true end
  flushTabRefresh = function()
    if refreshPending and panel:IsVisible() then refresh() end
  end
  panel:HookScript("OnShow", refreshTab)
  return function()
    refresh()
  end
end

local function register()
  local api = _G.MidasAPI
  if not (api and type(api.RegisterModule) == "function") then return end

  local ok, err, field = api.RegisterModule({
    id = MODULE_ID,
    name = MODULE_NAME,
      version = "0.8.3",
    author = "MidasExtensions",
    api = 4,
    tab = {
      label = MODULE_NAME,
      Build = function(panel, ui)
        buildTab(panel, ui)()
      end,
      Refresh = function()
        if refreshTab then refreshTab() end
      end,
      Hint = "Click an item to refresh its Auction House offer book; right-click it for item actions.",
    },
    events = {
      AH_SHOW = function()
        if api.UI and api.UI.RequestRefresh then api.UI.RequestRefresh() end
      end,
      SCAN_COMPLETE = function()
        scanRevision = scanRevision + 1
        if refreshTab then refreshTab() end
      end,
      ANALYSIS_COMPLETE = function()
        if refreshTab then refreshTab() end
      end,
    },
  })

  if not ok then
    DEFAULT_CHAT_FRAME:AddMessage("Midas Auctions: could not register tab (" .. tostring(err) .. ", " .. tostring(field) .. ").")
  end
end

register()
