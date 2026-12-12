local MODULE_ID = "midas_auctions"
local MODULE_NAME = "Auctions"
local ROW_HEIGHT = 24
local GROUP_HEIGHT = 24
local refreshTab
local restoreOfferbook
local LEGACY_TIME_LEFT = { [1] = "Short", [2] = "Medium", [3] = "Long", [4] = "Very long" }
local MODERN_TIME_LEFT = { [0] = "Short", [1] = "Medium", [2] = "Long", [3] = "Very long" }
local modernAH = C_AuctionHouse ~= nil and C_AuctionHouse.ReplicateItems ~= nil
  and _G.QueryAuctionItems == nil
  and not (IsUsingLegacyAuctionClient and IsUsingLegacyAuctionClient())
local auctionHouseOpen = false
local auctionCut = 0.05
local midasCore
do
  local api = _G.MidasAPI
  local version = api and api.GetVersion and select(1, api.GetVersion())
  if version and _G.Midas_Link then
    local ok, core = pcall(_G.Midas_Link, "Midas_UI", version)
    if ok then midasCore = core end
  end
end
local NEUTRAL_MAPS = {
  [1434] = true, [1446] = true, [1452] = true,
  [224] = true, [210] = true, [71] = true, [83] = true,
}

local function isNeutralAuctionHouse()
  if UnitExists and UnitFactionGroup and UnitExists("npc") then
    local faction = UnitFactionGroup("npc")
    if faction and faction ~= "Horde" and faction ~= "Alliance" then return true end
  end
  if not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetMapInfo) then return false end
  local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
  local hops = 0
  while ok and type(mapID) == "number" and hops < 6 do
    if NEUTRAL_MAPS[mapID] then return true end
    local infoOK, info = pcall(C_Map.GetMapInfo, mapID)
    mapID = infoOK and info and info.parentMapID
    hops = hops + 1
  end
  return false
end

local function updateAuctionCut()
  auctionCut = isNeutralAuctionHouse() and 0.15 or 0.05
end

local function netProceeds(gross)
  gross = tonumber(gross) or 0
  if gross <= 0 then return 0 end
  return gross - math.floor(gross * auctionCut)
end

local function lowestKnownAuctionPrice(itemID)
  local api = _G.MidasAPI
  if not (itemID and api and type(api.GetLivePrice) == "function") then return nil end
  local ok, live = pcall(api.GetLivePrice, itemID)
  local low = ok and type(live) == "table" and tonumber(live.low)
  return low and low > 0 and low or nil
end

local function modernPriceTotal(itemID, amount, quantity)
  amount, quantity = tonumber(amount) or 0, tonumber(quantity) or 1
  if amount <= 0 or quantity <= 1 then return amount end

  local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
  if itemID and getItemInfo then
    local ok, itemName, itemLink, quality, itemLevel, requiredLevel, itemClass, itemSubclass, maxStack =
      pcall(getItemInfo, itemID)
    maxStack = ok and tonumber(maxStack)
    if maxStack and maxStack > 0 and quantity > maxStack then
      return amount * quantity
    end
  end

  local api = _G.MidasAPI
  local fair
  if itemID and api and type(api.GetFairPrice) == "function" then
    local ok, result = pcall(api.GetFairPrice, itemID)
    if ok then fair = tonumber(result) end
  end
  if fair and fair > 0 then
    -- Normal rows report a lot total; merged commodity rows report a unit price.
    -- Choose the interpretation whose unit value is closer to Midas' Fair price.
    local totalUnitDistance = math.abs(math.log((amount / quantity) / fair))
    local unitPriceDistance = math.abs(math.log(amount / fair))
    if unitPriceDistance < totalUnitDistance then return amount * quantity end
  end
  return amount
end

local function requestAuctions()
  if not auctionHouseOpen then return end
  if modernAH then
    if C_AuctionHouse.QueryOwnedAuctions then
      pcall(C_AuctionHouse.QueryOwnedAuctions, {})
    end
  elseif type(GetOwnerAuctionItems) == "function" then
    GetOwnerAuctionItems()
  end
end

local auctionEvents = CreateFrame("Frame")
local function safeRegister(event)
  pcall(auctionEvents.RegisterEvent, auctionEvents, event)
end
safeRegister("AUCTION_HOUSE_SHOW")
safeRegister("AUCTION_HOUSE_CLOSED")
safeRegister(modernAH and "OWNED_AUCTIONS_UPDATED" or "AUCTION_OWNED_LIST_UPDATE")
auctionEvents:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then
    auctionHouseOpen = true
    updateAuctionCut()
    if C_Timer and C_Timer.After then
      C_Timer.After(modernAH and 1 or 0.1, requestAuctions)
    else
      requestAuctions()
    end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    auctionHouseOpen = false
  elseif refreshTab then
    refreshTab()
  end
end)

local function money(ui, copper)
  copper = tonumber(copper) or 0
  if copper <= 0 then return "—" end
  return ui.Money(copper)
end

local function auctionCount()
  if modernAH then
    local count = C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions()
    return tonumber(count) or 0
  end
  if type(GetNumAuctionItems) ~= "function" then return 0 end
  local batch, total = GetNumAuctionItems("owner")
  return math.max(tonumber(batch) or 0, tonumber(total) or 0)
end

local function readAuction(index)
  if modernAH then
    local info = C_AuctionHouse.GetOwnedAuctionInfo and C_AuctionHouse.GetOwnedAuctionInfo(index)
    if not info then return nil end
    local itemID = info.itemKey and info.itemKey.itemID
    local item = info.itemLink or itemID
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    local name, _, quality
    if item and getItemInfo then name, _, quality = getItemInfo(item) end
    if quality == nil and itemID and C_Item and C_Item.GetItemQualityByID then
      quality = C_Item.GetItemQualityByID(itemID)
    end
    local sold = tonumber(info.status) == 1
    local bid, buyout = tonumber(info.bidAmount) or 0, tonumber(info.buyoutAmount) or 0
    local amount = sold and (bid > 0 and bid or buyout) or (buyout > 0 and buyout or bid)
    local quantity = tonumber(info.quantity) or 1
    -- Sold bidAmount is the winning total for the whole lot. Active rows can
    -- be merged unit-price listings, so normalize those using their quantity.
    local price = sold and amount or modernPriceTotal(itemID, amount, quantity)
    return {
      name = name or (itemID and ("Item " .. itemID)) or "Unknown item",
      quality = tonumber(quality),
      key = itemID or info.itemLink or name,
      itemID = itemID,
      link = info.itemLink,
      count = quantity,
      price = price or 0,
      unitPrice = quantity > 0 and math.floor((price or 0) / quantity) or (price or 0),
      sold = sold,
      timeLeft = info.timeLeft,
    }
  end

  if type(GetAuctionItemInfo) ~= "function" then return nil end

  local name, _, count, quality, _, _, _, minBid, _, buyoutPrice, bidAmount,
    _, _, _, _, saleStatus, itemID =
    GetAuctionItemInfo("owner", index)

  local sold = tonumber(saleStatus) == 1 or tonumber(count) == 0
  local bid, buyout, startingBid = tonumber(bidAmount) or 0, tonumber(buyoutPrice) or 0, tonumber(minBid) or 0
  local price
  if sold then
    price = bid > 0 and bid or buyout
  else
    price = buyout > 0 and buyout or (bid > 0 and bid or startingBid)
  end

  local link = type(GetAuctionItemLink) == "function" and GetAuctionItemLink("owner", index) or nil
  itemID = tonumber(itemID) or (link and tonumber(link:match("|Hitem:(%d+)")))
  return {
    name = name or "Unknown item",
    quality = tonumber(quality),
    key = itemID or link or name,
    itemID = itemID,
    link = link,
      count = tonumber(count) or 1,
    price = tonumber(price) or 0,
      unitPrice = (tonumber(count) or 0) > 0 and math.floor((tonumber(price) or 0) / tonumber(count))
        or (tonumber(price) or 0),
    sold = sold,
    timeLeft = type(GetAuctionItemTimeLeft) == "function" and GetAuctionItemTimeLeft("owner", index) or nil,
  }
end

local function buildTab(panel, ui)
  local refreshButton = ui.Button(panel, "Refresh", 88, 24)
  refreshButton:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, -1)

  local metricLabels, metricValues = {}, {}
  local metricNames = { "On Sale", "Auctions", "Incoming", "Sold" }
  for i, name in ipairs(metricNames) do
    metricLabels[i] = ui.Text(panel, "tiny", "muted", "semi")
    metricLabels[i]:SetText(name)
    metricLabels[i]:SetJustifyH("CENTER")
    metricValues[i] = ui.Text(panel, "h2", "text", "semi")
    metricValues[i]:SetJustifyH("CENTER")
  end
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
  header:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -2)
  header:SetWidth(math.max(1, leftPane:GetWidth() - 14))
  leftPane:HookScript("OnSizeChanged", function(self)
    header:SetWidth(math.max(1, self:GetWidth() - 14))
  end)
  local headers = {
    { "Item", 16, "LEFT", 0 },
    { "Lots / qty", -419, "RIGHT", 58 },
    { "Price", -335, "RIGHT", 78 },
    { "Net if sold", -251, "RIGHT", 78 },
    { "Incoming", -167, "RIGHT", 78 },
    { "Duration", -101, "RIGHT", 60 },
    { "Status", 0, "RIGHT", 95 },
  }
  for _, h in ipairs(headers) do
    local label = ui.Text(header, "tiny", "muted", "semi")
    label:SetText(h[1])
    label:SetWidth(h[4] > 0 and h[4] or 1)
    label:SetJustifyH(h[3])
    if h[3] == "LEFT" then label:SetPoint("TOPLEFT", header, "TOPLEFT", h[2], -2)
    else label:SetPoint("TOPRIGHT", header, "TOPRIGHT", h[2], -2) end
  end

  local scroll, content = ui.Scrollbar(leftPane)
  scroll:ClearAllPoints()
  scroll:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -3)
  scroll:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", 0, 0)

  local bookHost = CreateFrame("Frame", nil, rightPane)
  bookHost:SetAllPoints(rightPane)
  local bookMessage = ui.Text(bookHost, "small", "muted")
  bookMessage:SetPoint("CENTER", bookHost, "CENTER", 0, 0)
  bookMessage:SetJustifyH("CENTER")
  bookMessage:SetText("Select an item to view its offer book.")

  local rows, colors, expanded = {}, ui.Colors(), {}
  local selectedKey
  local refresh
  local attachedBook, savedBookState
  local function showOfferbookLadderOnly(book)
    for _, child in ipairs({ book:GetChildren() }) do
      local label = child.text and child.text.GetText and child.text:GetText()
      if label == "< back" or label == "full view" or label == "split view" then
        child:Hide()
      end
    end
    local ladder = book.headSupply and book.headSupply:GetParent()
    if ladder then
      ladder:ClearAllPoints()
      ladder:SetPoint("TOPLEFT", book, "TOPLEFT", 0, -4)
      ladder:SetPoint("BOTTOMRIGHT", book, "BOTTOMRIGHT", 0, 0)
    end
  end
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
    if not group or not group.itemID then
      if attachedBook then attachedBook:Hide() end
      bookMessage:SetText("Select an item to view its offer book.")
      bookMessage:Show()
      return
    end

    local core = midasCore
    if not (core and core.EnsureUI and core.TabEnsureBuilt and core.TAB and core.TAB.Charts) then
      bookMessage:SetText("Midas Charts offer book is unavailable.")
      bookMessage:Show()
      return
    end
    core.EnsureUI()
    if not core.TabEnsureBuilt(core.TAB.Charts) then
      bookMessage:SetText("Midas Charts offer book is unavailable.")
      bookMessage:Show()
      return
    end
    local chartsPanel = core.panels and core.panels[core.TAB.Charts]
    local book = core.depthView
    if not (chartsPanel and book and core.ShowDepth and core.db and core.db.config) then
      bookMessage:SetText("Midas Charts offer book is unavailable.")
      bookMessage:Show()
      return
    end
    if not savedBookState then
      savedBookState = {
        parent = book:GetParent(),
        shown = book:IsShown(),
        key = book.key,
        depthSplit = core.db.config.depthSplit,
      }
    end
    core.db.config.depthSplit = true
    core.ShowDepth(tostring(group.itemID))
    book:SetParent(bookHost)
    book:ClearAllPoints()
    book:SetAllPoints(bookHost)
    book:SetFrameLevel(bookHost:GetFrameLevel() + 1)
    showOfferbookLadderOnly(book)
    book:Show()
    attachedBook = book
    bookMessage:Hide()
  end

  restoreOfferbook = function()
    local state, core = savedBookState, midasCore
    if not (state and core and core.depthView) then return end
    local book = core.depthView
    book:Hide()
    book:SetParent(state.parent or (core.panels and core.panels[core.TAB.Charts]))
    book:ClearAllPoints()
    core.db.config.depthSplit = state.depthSplit
    attachedBook, savedBookState = nil, nil
    if state.shown and state.key and core.ShowDepth then
      core.ShowDepth(state.key)
    end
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
    row.triangle = row:CreateTexture(nil, "OVERLAY")
    row.triangle:SetSize(11, 11)
    row.triangle:SetPoint("LEFT", row, "LEFT", 1, 0)

    row.listing = ui.Text(row, "small", "text", "medium")
    row.listing:SetPoint("LEFT", row, "LEFT", 16, 0)
    row.listing:SetPoint("RIGHT", row, "RIGHT", -483, 0)
    row.listing:SetJustifyH("LEFT")
    row.listing:SetWordWrap(false)

    row.quantity = ui.Text(row, "small", "sub")
    row.quantity:SetPoint("RIGHT", row, "RIGHT", -419, 0)
    row.quantity:SetWidth(58)
    row.quantity:SetJustifyH("RIGHT")
    row.price = ui.Text(row, "small", "teal")
    row.price:SetPoint("RIGHT", row, "RIGHT", -335, 0)
    row.price:SetWidth(78)
    row.price:SetJustifyH("RIGHT")
    row.net = ui.Text(row, "small", "green")
    row.net:SetPoint("RIGHT", row, "RIGHT", -251, 0)
    row.net:SetWidth(78)
    row.net:SetJustifyH("RIGHT")
    row.incoming = ui.Text(row, "small", "green")
    row.incoming:SetPoint("RIGHT", row, "RIGHT", -167, 0)
    row.incoming:SetWidth(78)
    row.incoming:SetJustifyH("RIGHT")
    row.duration = ui.Text(row, "small", "sub")
    row.duration:SetPoint("RIGHT", row, "RIGHT", -101, 0)
    row.duration:SetWidth(60)
    row.duration:SetJustifyH("RIGHT")
    row.status = ui.Text(row, "small", "sub")
    row.status:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.status:SetWidth(95)
    row.status:SetJustifyH("RIGHT")
    row:SetScript("OnEnter", function(self)
      if self.itemID or self.link then ui.ShowItemTip(self, self.itemID or self.link) end
    end)
    row:SetScript("OnLeave", function() ui.HideTip() end)
    row:SetScript("OnClick", function(self, button)
      if self.groupKey then
        selectedKey = self.groupKey
        refresh()
      end
      if button == "RightButton" and (self.itemID or self.link) then
        ui.ItemMenu(self.itemID or self.link)
      elseif button == "LeftButton" and self.kind == "item" and self.expandKey then
        expanded[self.expandKey] = not expanded[self.expandKey] or nil
        refresh()
      end
    end)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    rows[index] = row
    return row
  end

  refresh = function()
    local total = auctionCount()
    local groupsByKey, groups = {}, {}
    for i = 1, total do
      local auction = readAuction(i)
      if auction then
        local key = auction.key or auction.itemID or auction.link or auction.name
        local group = groupsByKey[key]
        if not group then
          group = { key = key, itemID = auction.itemID, link = auction.link, name = auction.name,
            quality = auction.quality, auctions = {} }
          groupsByKey[key] = group
          groups[#groups + 1] = group
        end
        if group.quality == nil then group.quality = auction.quality end
        group.auctions[#group.auctions + 1] = auction
      end
    end

    table.sort(groups, function(a, b) return a.name:lower() < b.name:lower() end)
    local selectedGroup
    for _, group in ipairs(groups) do
      if group.key == selectedKey then selectedGroup = group; break end
    end
    if not selectedGroup then
      selectedGroup = groups[1]
      selectedKey = selectedGroup and selectedGroup.key or nil
    end
    local onSale, incoming, auctionsCount, soldAuctions = 0, 0, 0, 0
    local rowIndex, y = 0, 0
    for _, group in ipairs(groups) do
      table.sort(group.auctions, function(a, b)
        if a.sold ~= b.sold then return not a.sold end
        return (a.timeLeft or 99) < (b.timeLeft or 99)
      end)

      local groupActive, groupSold, groupNet, groupIncoming, groupQuantity, groupOwnLow = 0, 0, 0, 0, 0, nil
      for _, auction in ipairs(group.auctions) do
        if auction.sold then
          groupSold = groupSold + 1
          local proceeds = netProceeds(auction.price)
          groupIncoming = groupIncoming + proceeds
          incoming = incoming + proceeds
          soldAuctions = soldAuctions + 1
        else
          groupActive = groupActive + 1
          local gross = auction.price or 0
          onSale = onSale + gross
          groupNet = groupNet + netProceeds(gross)
          auctionsCount = auctionsCount + 1
          groupQuantity = groupQuantity + (auction.count or 0)
          local ownUnitPrice = tonumber(auction.unitPrice) or 0
          if ownUnitPrice > 0 and (not groupOwnLow or ownUnitPrice < groupOwnLow) then
            groupOwnLow = ownUnitPrice
          end
        end
      end

      local function nextRow(kind)
        rowIndex = rowIndex + 1
        local row = rows[rowIndex] or makeRow(rowIndex)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -y)
        row:SetPoint("RIGHT", content, "RIGHT", -8, 0)
        row.kind = kind
        row.stripe:SetShown((rowIndex % 2) == 0)
        row:Show()
        return row
      end

      local itemRow = nextRow("item")
      itemRow.expandKey, itemRow.itemID, itemRow.link = group.key, group.itemID, group.link
      itemRow.groupKey = group.key
      itemRow.selection:SetShown(group.key == selectedKey)
      itemRow:SetHeight(GROUP_HEIGHT)
      itemRow.triangle:Show()
      itemRow.triangle:SetTexture(expanded[group.key] and "Interface\\Buttons\\UI-MinusButton-Up"
        or "Interface\\Buttons\\UI-PlusButton-Up")
      itemRow.listing:SetText(group.name .. (groupQuantity > 0 and (" x" .. groupQuantity) or ""))
      itemRow.quantity:SetText(#group.auctions .. (#group.auctions == 1 and " lot" or " lots"))
      local lowestPrice = lowestKnownAuctionPrice(group.itemID)
      itemRow.price:SetText(lowestPrice and money(ui, lowestPrice) or "—")
      itemRow.net:SetText(groupNet > 0 and money(ui, groupNet) or "—")
      itemRow.incoming:SetText(groupIncoming > 0 and money(ui, groupIncoming) or "—")
      itemRow.duration:SetText("")
      local status = {}
      if groupActive > 0 then status[#status + 1] = groupActive .. " active" end
      if groupSold > 0 then status[#status + 1] = groupSold .. " sold" end
      itemRow.status:SetText(table.concat(status, "  ·  "))
      setItemQualityColor(itemRow.listing, group.quality)
      setColor(itemRow.quantity, "sub")
      local priceColor = "muted"
      if lowestPrice and groupOwnLow then
        priceColor = lowestPrice < groupOwnLow and "red" or "green"
      end
      setColor(itemRow.price, priceColor)
      setColor(itemRow.net, "text")
      setColor(itemRow.incoming, "text")
      setColor(itemRow.duration, "muted")
      setColor(itemRow.status, groupSold == #group.auctions and "muted" or "sub")
      y = y + GROUP_HEIGHT

      if expanded[group.key] then
        for index, auction in ipairs(group.auctions) do
          local row = nextRow("auction")
          row.auction, row.expandKey = auction, nil
          row.groupKey = group.key
          row.selection:SetShown(group.key == selectedKey)
          row.itemID, row.link = group.itemID, auction.link or group.link
          row:SetHeight(ROW_HEIGHT)
          row.triangle:Hide()
          row.listing:SetText("Auction " .. index)
          row.quantity:SetText(auction.sold and "—" or ("x" .. auction.count))
          row.price:SetText(money(ui, auction.unitPrice or auction.price))
          row.net:SetText(auction.sold and "—" or money(ui, netProceeds(auction.price)))
          row.incoming:SetText(auction.sold and money(ui, netProceeds(auction.price)) or "—")
          local timeLeft = auction.timeLeft and (modernAH and MODERN_TIME_LEFT[auction.timeLeft]
            or LEGACY_TIME_LEFT[auction.timeLeft]) or "—"
          row.duration:SetText(auction.sold and "—" or timeLeft)
          row.status:SetText(auction.sold and "Sold" or "Active")
          local color = auction.sold and "muted" or nil
          setColor(row.listing, color or "text")
          setColor(row.quantity, color or "sub")
          setColor(row.price, color or "text")
          setColor(row.net, color or "text")
          setColor(row.incoming, color or "text")
          setColor(row.duration, color or "sub")
          setColor(row.status, color or "sub")
          y = y + ROW_HEIGHT
        end
      end
    end

    for i = rowIndex + 1, #rows do rows[i]:Hide() end
    metricValues[1]:SetText(ui.Money(onSale, true))
    metricValues[2]:SetText(tostring(auctionsCount))
    metricValues[3]:SetText(ui.Money(incoming, true))
    metricValues[4]:SetText(tostring(soldAuctions))
    for i = 1, #metricValues do setColor(metricValues[i], "text") end
    content:SetHeight(math.max(1, y))
    refreshOfferbook(selectedGroup)
  end

  refreshButton:SetScript("OnClick", function()
    requestAuctions()
    refresh()
  end)
  refreshTab = refresh
  return function()
    requestAuctions()
    refresh()
  end
end

local function register()
  local api = _G.MidasAPI
  if not (api and type(api.RegisterModule) == "function") then return end

  local ok, err, field = api.RegisterModule({
    id = MODULE_ID,
    name = MODULE_NAME,
    version = "0.8.2",
    author = "MidasExtensions",
    api = 4,
    tab = {
      label = MODULE_NAME,
      Build = function(panel, ui)
        buildTab(panel, ui)()
      end,
      OnShow = function()
        requestAuctions()
      end,
      OnHide = function()
        restoreOfferbook()
      end,
      Refresh = function()
        if refreshTab then refreshTab() end
      end,
      Hint = "Click an item or auction to show Midas' offer book on the right; click an item to expand its auctions.",
    },
    events = {
      AH_SHOW = function()
        auctionHouseOpen = true
        requestAuctions()
        if api.UI and api.UI.RequestRefresh then api.UI.RequestRefresh() end
      end,
      AH_CLOSED = function() auctionHouseOpen = false end,
      SCAN_COMPLETE = function()
        if refreshTab then refreshTab() end
      end,
    },
  })

  if not ok then
    DEFAULT_CHAT_FRAME:AddMessage("Midas Auctions: could not register tab (" .. tostring(err) .. ", " .. tostring(field) .. ").")
  end
end

register()
