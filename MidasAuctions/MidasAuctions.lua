local MODULE_ID = "midas_auctions"
local MODULE_NAME = "Auctions"
local ROW_HEIGHT = 24
local GROUP_HEIGHT = 24
local refreshTab
local auctionGroups
local modernAH = C_AuctionHouse ~= nil and C_AuctionHouse.ReplicateItems ~= nil
  and _G.QueryAuctionItems == nil
  and not (IsUsingLegacyAuctionClient and IsUsingLegacyAuctionClient())
local auctionHouseOpen = false
local auctionCut = 0.05
local captureAuctions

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

local function liveAuctionPrice(item)
  local api = _G.MidasAPI
  if not (item and api and type(api.GetLivePrice) == "function") then return nil end
  local ok, live = pcall(api.GetLivePrice, item)
  if not (ok and type(live) == "table") then return nil end
  local current = tonumber(live.current) or tonumber(live.low)
  return current and current > 0 and current or nil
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

local function modernPriceTotal(item, amount, quantity)
  amount, quantity = tonumber(amount) or 0, tonumber(quantity) or 1
  if amount <= 0 or quantity <= 1 then return amount end

  local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
  if item and getItemInfo then
    local ok, itemName, itemLink, quality, itemLevel, requiredLevel, itemClass, itemSubclass, maxStack =
      pcall(getItemInfo, item)
    maxStack = ok and tonumber(maxStack)
    if maxStack and maxStack > 0 and quantity > maxStack then
      return amount * quantity
    end
  end

  local api = _G.MidasAPI
  local fair
  if item and api and type(api.GetFairPrice) == "function" then
    local ok, result = pcall(api.GetFairPrice, item)
    if ok then fair = tonumber(result) end
  end
  if fair and fair > 0 then
    -- Older modern clients expose no unambiguous unit/lot flag. Keep the
    -- existing Fair-price comparison as the compatibility fallback.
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
safeRegister("GET_ITEM_INFO_RECEIVED")
auctionEvents:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then
    auctionHouseOpen = true
    auctionGroups = nil
    updateAuctionCut()
    if refreshTab then refreshTab() end
    if C_Timer and C_Timer.After then
      C_Timer.After(modernAH and 1 or 0.1, requestAuctions)
    else
      requestAuctions()
    end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    auctionHouseOpen = false
    if refreshTab then refreshTab() end
  elseif refreshTab then
    if event == (modernAH and "OWNED_AUCTIONS_UPDATED" or "AUCTION_OWNED_LIST_UPDATE") and captureAuctions then
      captureAuctions()
    end
    auctionGroups = nil
    refreshTab()
  elseif event == (modernAH and "OWNED_AUCTIONS_UPDATED" or "AUCTION_OWNED_LIST_UPDATE") and captureAuctions then
    captureAuctions()
  end
end)

local function money(ui, copper)
  copper = tonumber(copper) or 0
  if copper <= 0 then return "" end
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

local function readAuction(index, ui)
  if modernAH then
    local info = C_AuctionHouse.GetOwnedAuctionInfo and C_AuctionHouse.GetOwnedAuctionInfo(index)
    if not info then return nil end
    local itemID = info.itemKey and info.itemKey.itemID
    local item = info.itemLink or itemID
    local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    local name, _, quality
    if item and getItemInfo then name, _, quality = getItemInfo(item) end
    if not name and item and ui and type(ui.ItemName) == "function" then
      local ok, resolved = pcall(ui.ItemName, item)
      if ok then name = resolved end
    end
    if not name and info.itemKey and C_AuctionHouse.GetItemKeyInfo then
      local ok, keyInfo = pcall(C_AuctionHouse.GetItemKeyInfo, info.itemKey)
      if ok and type(keyInfo) == "table" then name = keyInfo.itemName end
    end
    if not name and itemID and C_Item and C_Item.RequestLoadItemDataByID then
      pcall(C_Item.RequestLoadItemDataByID, itemID)
    end
    if quality == nil and itemID and C_Item and C_Item.GetItemQualityByID then
      quality = C_Item.GetItemQualityByID(itemID)
    end
    local sold = tonumber(info.status) == 1
    local bid, buyout = tonumber(info.bidAmount) or 0, tonumber(info.buyoutAmount) or 0
    local amount = sold and (bid > 0 and bid or buyout) or (buyout > 0 and buyout or bid)
    local quantity = tonumber(info.quantity) or 1
    -- Sold bidAmount is the winning total for the whole lot. Active rows can
    -- be merged unit-price listings, so normalize those using their quantity.
    local price = sold and amount or modernPriceTotal(info.itemLink or itemID, amount, quantity)
    return {
      name = name or (itemID and ("Item " .. itemID)) or "Unknown item",
      quality = tonumber(quality),
      key = info.itemLink or itemID or name,
      itemID = itemID,
      link = info.itemLink,
      marketKey = info.itemLink or itemID,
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
    timeLeft = type(GetAuctionItemTimeLeft) == "function" and GetAuctionItemTimeLeft("owner", index) or nil,
  }
end

local function currentCharacter()
  local name = UnitName and UnitName("player") or "Unknown"
  local realm = GetRealmName and GetRealmName() or "Unknown realm"
  return tostring(name) .. " - " .. tostring(realm), tostring(name), tostring(realm)
end

local function playerFaction()
  return UnitFactionGroup and UnitFactionGroup("player") or nil
end

local function itemLinkPayload(link)
  return type(link) == "string" and link:match("|H(item:[^|]+)|h") or nil
end

captureAuctions = function()
  if not MidasAuctionsDB then MidasAuctionsDB = {} end
  if type(MidasAuctionsDB.characters) ~= "table" then MidasAuctionsDB.characters = {} end
  local key, name, realm = currentCharacter()
  local snapshot = { name = name, realm = realm, faction = playerFaction(), auctions = {} }
  local total = auctionCount()
  for i = 1, total do
    local auction = readAuction(i)
    if auction then
      auction.characterKey, auction.characterName = key, name
      snapshot.auctions[#snapshot.auctions + 1] = auction
    end
  end
  snapshot.updated = time and time() or 0
  MidasAuctionsDB.characters[key] = snapshot
  auctionGroups = nil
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
  header:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -30)
  header:SetWidth(math.max(1, leftPane:GetWidth() - 14))
  leftPane:HookScript("OnSizeChanged", function(self)
    header:SetWidth(math.max(1, self:GetWidth() - 14))
  end)
  local headers = {
    { "Your low", -370, "RIGHT" },
    { "Current / undercut", -236, "RIGHT" },
    { "On Sale", -78, "RIGHT" },
    { "Incoming", 0, "RIGHT" },
  }
  local itemHeader = ui.Text(header, "tiny", "muted", "semi")
  itemHeader:SetText("Qty / Item")
  itemHeader:SetPoint("TOPLEFT", header, "TOPLEFT", 4, -2)
  itemHeader:SetPoint("TOPRIGHT", header, "TOPRIGHT", -530, -2)
  itemHeader:SetJustifyH("LEFT")
  local characterHeader = ui.Text(header, "tiny", "muted", "semi")
  characterHeader:SetText("CHARACTER")
  characterHeader:SetPoint("RIGHT", header, "RIGHT", -450, -2)
  characterHeader:SetWidth(74)
  characterHeader:SetJustifyH("RIGHT")
  for _, h in ipairs(headers) do
    local label = ui.Text(header, "tiny", "muted", "semi")
    label:SetText(h[1])
    label:SetWidth(label:GetStringWidth())
    label:SetJustifyH(h[3])
    if h[3] == "LEFT" then label:SetPoint("TOPLEFT", header, "TOPLEFT", h[2], -2)
    else label:SetPoint("TOPRIGHT", header, "TOPRIGHT", h[2], -2) end
  end

  local scroll, content = ui.Scrollbar(leftPane)
  scroll:ClearAllPoints()
  scroll:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -3)
  scroll:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", 0, 0)
  local footer = CreateFrame("Frame", nil, content)
  footer:SetHeight(26)
  footer.rule = footer:CreateTexture(nil, "BORDER")
  footer.rule:SetPoint("TOPLEFT", footer, "TOPLEFT", 0, -1)
  footer.rule:SetPoint("TOPRIGHT", footer, "TOPRIGHT", 0, -1)
  footer.rule:SetHeight(1)
  footer.rule:SetColorTexture(1, 1, 1, 0.14)
  footer.label = ui.Text(footer, "small", "muted", "semi")
  footer.label:SetPoint("LEFT", footer, "LEFT", 0, -1)
  footer.label:SetText("Total")
  footer.net = ui.Text(footer, "small", "text", "semi")
  footer.net:SetPoint("RIGHT", footer, "RIGHT", -78, -1)
  footer.net:SetWidth(76)
  footer.net:SetJustifyH("RIGHT")
  footer.incoming = ui.Text(footer, "small", "text", "semi")
  footer.incoming:SetPoint("RIGHT", footer, "RIGHT", 0, -1)
  footer.incoming:SetWidth(76)
  footer.incoming:SetJustifyH("RIGHT")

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
  local bookIcon = bookHost:CreateTexture(nil, "ARTWORK")
  bookIcon:SetSize(36, 36)
  bookIcon:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 2, -3)
  bookIcon:Hide()
  local activeGroup
  local function groupPriceKey(group)
    return tostring(group and (group.marketKey or group.itemID or group.name) or "")
  end
  local function makeEntry(width, x, iconInset)
    local field = ui.Surface(bookHost, "bg1", "border")
    field:SetSize(width, 24)
    if x then field:SetPoint("TOPLEFT", bookHost, "TOPLEFT", x, -54) end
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
  local goldInput, goldField = makeEntry(70, 4, 22)
  local silverInput, silverField = makeEntry(44, 80, 22)
  local copperInput, copperField = makeEntry(44, 130, 22)
  local quantityInput, quantityField = makeEntry(52)
  quantityField:ClearAllPoints()
  quantityField:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -54)
  local quantityLabel = ui.Text(bookHost, "tiny", "muted", "semi")
  quantityLabel:SetText("Quantity")
  quantityLabel:SetPoint("TOPRIGHT", quantityField, "TOPRIGHT", 0, 12)
  coinIcon("Interface\\MoneyFrame\\UI-GoldIcon", goldField)
  coinIcon("Interface\\MoneyFrame\\UI-SilverIcon", silverField)
  coinIcon("Interface\\MoneyFrame\\UI-CopperIcon", copperField)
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
  local recalculateDeposit
  local suppressPriceEdit, priceManuallyEdited = false, false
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
  local function priceHasFocus()
    return goldInput:HasFocus() or silverInput:HasFocus() or copperInput:HasFocus()
  end
  local function setPriceCopper(value)
    suppressPriceEdit = true
    if value == nil then
      goldInput:SetText("")
      silverInput:SetText("")
      copperInput:SetText("")
      suppressPriceEdit = false
      return
    end
    value = math.max(0, math.floor(tonumber(value) or 0))
    goldInput:SetText(tostring(math.floor(value / 10000)))
    silverInput:SetText(tostring(math.floor(value / 100) % 100))
    copperInput:SetText(tostring(value % 100))
    suppressPriceEdit = false
  end
  local function onPriceChanged(_, userInput)
    if userInput and not suppressPriceEdit then priceManuallyEdited = true end
    if recalculateDeposit then recalculateDeposit() end
  end
  goldInput:SetScript("OnTextChanged", onPriceChanged)
  silverInput:SetScript("OnTextChanged", onPriceChanged)
  copperInput:SetScript("OnTextChanged", onPriceChanged)
  quantityInput:SetScript("OnTextChanged", function(self, userInput)
    if userInput and activeGroup then
      if not MidasAuctionsDB then MidasAuctionsDB = {} end
      if type(MidasAuctionsDB.itemQuantities) ~= "table" then MidasAuctionsDB.itemQuantities = {} end
      MidasAuctionsDB.itemQuantities[groupPriceKey(activeGroup)] = tonumber(self:GetText()) or ""
    end
    if recalculateDeposit then recalculateDeposit() end
  end)
  local durationSelect = ui.Segment(bookHost, {
    { key = 1, label = "2h" }, { key = 2, label = "8h" }, { key = 3, label = "24h" },
  }, function(value)
    duration = value
    if recalculateDeposit then recalculateDeposit() end
  end)
  durationSelect.frame:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 4, -84)
  durationSelect:Select(duration)
  local postButton = ui.Button(bookHost, "Post", 54, 24)
  postButton:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -78, -82)
  local sellAllButton = ui.Button(bookHost, "Sell all", 68, 24)
  sellAllButton:SetPoint("LEFT", postButton, "RIGHT", 4, 0)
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
  addButtonBorder(sellAllButton, 1, 0.42, 0.12)
  local stockInfo = ui.Text(bookHost, "tiny", "muted")
  stockInfo:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 4, -108)
  stockInfo:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -108)
  stockInfo:SetJustifyH("LEFT")
  local depositInfo = ui.Text(bookHost, "tiny", "muted")
  depositInfo:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 4, -122)
  depositInfo:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -122)
  depositInfo:SetJustifyH("LEFT")
  local postStatus = ui.Text(bookHost, "tiny", "muted")
  postStatus:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 4, -136)
  postStatus:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -136)
  postStatus:SetJustifyH("LEFT")
  local salesTopRule = bookHost:CreateTexture(nil, "BORDER")
  salesTopRule:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 0, -37)
  salesTopRule:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", 0, -37)
  salesTopRule:SetHeight(1)
  salesTopRule:SetColorTexture(1, 1, 1, 0.14)
  local salesBottomRule = bookHost:CreateTexture(nil, "BORDER")
  salesBottomRule:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 0, -152)
  salesBottomRule:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", 0, -152)
  salesBottomRule:SetHeight(1)
  salesBottomRule:SetColorTexture(1, 1, 1, 0.14)
  local salesLock = CreateFrame("Frame", nil, bookHost)
  salesLock:SetPoint("TOPLEFT", salesTopRule, "BOTTOMLEFT", 0, 0)
  salesLock:SetPoint("BOTTOMRIGHT", salesBottomRule, "TOPRIGHT", 0, 0)
  salesLock:SetFrameLevel(bookHost:GetFrameLevel() + 10)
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
      local texture, count = GetContainerItemInfo(bag, slot)
      return count and { stackCount = count } or nil
    end
  end
  local function findBagStock(group)
    if not (group and group.itemID and ItemLocation and ItemLocation.CreateFromBagAndSlot) then return nil end
    local targetPayload = itemLinkPayload(group.link)
    local fallback, fallbackMatches, totalCount = nil, 0, 0
    local exactLocation, exactCount
    local bagCount = tonumber(NUM_BAG_SLOTS) or 4
    for bag = 0, bagCount do
      local slots = C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerNumSlots(bag)
        or (GetContainerNumSlots and GetContainerNumSlots(bag)) or 0
      for slot = 1, slots do
        local itemID = C_Container and C_Container.GetContainerItemID and C_Container.GetContainerItemID(bag, slot)
          or (GetContainerItemID and GetContainerItemID(bag, slot))
        if tonumber(itemID) == tonumber(group.itemID) then
          local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
          local link = C_Container and C_Container.GetContainerItemLink and C_Container.GetContainerItemLink(bag, slot)
            or (GetContainerItemLink and GetContainerItemLink(bag, slot))
          local info = bagContainerInfo(bag, slot)
          local quantity = info and tonumber(info.stackCount) or 1
          fallback, fallbackMatches = fallback or location, fallbackMatches + 1
          if targetPayload and itemLinkPayload(link) == targetPayload then
            exactLocation, exactCount = exactLocation or location, (exactCount or 0) + quantity
          elseif not targetPayload then
            totalCount = totalCount + quantity
          end
        end
      end
    end
    if targetPayload and exactLocation then return exactLocation, exactCount end
    if not targetPayload then return fallback, totalCount end
    if fallbackMatches == 1 then
      local info = bagContainerInfo(fallback:GetBagAndSlot())
      return fallback, info and tonumber(info.stackCount) or 1
    end
  end
  recalculateDeposit = function()
    local group = activeGroup
    local quantity = tonumber(quantityInput:GetText())
    if not group or not quantity or quantity < 1 then
      depositInfo:SetText("Deposit: —")
      return
    end
    local location = findBagStock(group)
    if not location then
      depositInfo:SetText("Deposit: unavailable")
      return
    end
    local auctionHouse = C_AuctionHouse
    local isCommodity = false
    if auctionHouse and auctionHouse.GetItemCommodityStatus then
      local ok, status = pcall(auctionHouse.GetItemCommodityStatus, location)
      isCommodity = ok and status == 2
    end
    local deposit
    if isCommodity and auctionHouse and auctionHouse.CalculateCommodityDeposit then
      local ok, value = pcall(auctionHouse.CalculateCommodityDeposit, group.itemID, duration, quantity)
      if ok then deposit = tonumber(value) end
    elseif auctionHouse and auctionHouse.CalculateItemDeposit then
      local ok, value = pcall(auctionHouse.CalculateItemDeposit, location, duration, quantity)
      if ok then deposit = tonumber(value) end
    end
    if not deposit and GetAuctionDeposit then
      local copper = readPriceCopper() or 0
      local ok, value = pcall(GetAuctionDeposit, duration, copper, copper, quantity, 1)
      if ok then deposit = tonumber(value) end
    end
    depositInfo:SetText(deposit and ("Deposit: " .. money(ui, deposit)) or "Deposit: unavailable")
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
  local function postSelected(quantityOverride)
    local group = activeGroup
    if not group then postStatus:SetText("Select an item first."); return end
    if not auctionHouseOpen then postStatus:SetText("Open the Auction House to post."); return end
    local copper = readPriceCopper()
    if not copper or copper <= 0 then postStatus:SetText("Enter a valid price above zero."); return end
    if copper <= 0 then postStatus:SetText("Enter a unit price above zero."); return end
    local location, stock = findBagStock(group)
    if not location then
      postStatus:SetText("Matching item not found in your bags.")
      return
    end
    local quantity = quantityOverride or tonumber(quantityInput:GetText())
    if not quantity or quantity < 1 or quantity ~= math.floor(quantity) then
      postStatus:SetText("Enter a whole number quantity.")
      return
    end
    if quantity > stock then
      postStatus:SetText("Only " .. tostring(stock) .. " matching items are in your bags.")
      return
    end
    local ah = C_AuctionHouse
    if not (ah and ah.IsSellItemValid and ah.GetItemCommodityStatus) then
      postStatus:SetText("Posting is unavailable on this client.")
      return
    end
    local supportsCopper = false
    if ah.SupportsCopperValues then
      local supportsOk, supported = pcall(ah.SupportsCopperValues)
      supportsCopper = supportsOk and supported or false
    end
    if not supportsCopper then
      copper = math.floor((copper + 50) / 100) * 100
    end
    local validOk, valid = pcall(ah.IsSellItemValid, location, true)
    if not validOk then postStatus:SetText("Could not check this item."); return end
    if not valid then postStatus:SetText("This item cannot be posted."); return end
    local statusOk, itemStatus = pcall(ah.GetItemCommodityStatus, location)
    if not statusOk then postStatus:SetText("Could not identify this item."); return end
    local isCommodity = itemStatus == 2
    local post = isCommodity and ah.PostCommodity or ah.PostItem
    if type(post) ~= "function" then postStatus:SetText("Posting is unavailable on this client."); return end
    local ok, needsConfirmation
    if isCommodity then
      ok, needsConfirmation = pcall(post, location, duration, quantity, copper)
    else
      ok, needsConfirmation = pcall(post, location, duration, quantity, nil, copper)
    end
    if not ok then
      postStatus:SetText("Could not post: " .. tostring(needsConfirmation))
    elseif needsConfirmation then
      postStatus:SetText("Confirm the posting in the Auction House.")
    else
      postStatus:SetText("Posting submitted.")
    end
  end
  postButton:SetScript("OnClick", function() postSelected(nil) end)
  sellAllButton:SetScript("OnClick", function()
    local _, stock = findBagStock(activeGroup)
    if not stock or stock < 1 then postStatus:SetText("No matching items in your bags."); return end
    postSelected(stock)
  end)
  local bookSummary = ui.Text(bookHost, "tiny", "muted")
  bookSummary:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 4, -164)
  bookSummary:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -4, -164)
  bookSummary:SetJustifyH("LEFT")
  bookSummary:Hide()
  local bookHeader = CreateFrame("Frame", nil, bookHost)
  bookHeader:SetPoint("TOPLEFT", bookHost, "TOPLEFT", 2, -182)
  bookHeader:SetPoint("TOPRIGHT", bookHost, "TOPRIGHT", -2, -182)
  bookHeader:SetHeight(18)
  local function headerText(text, width, point, relativePoint, x)
    local label = ui.Text(bookHeader, "tiny", "muted", "semi")
    label:SetText(text)
    label:SetWidth(width)
    label:SetJustifyH("RIGHT")
    label:SetPoint(point, bookHeader, relativePoint, x, 0)
    return label
  end
  local bookPriceHeader = ui.Text(bookHeader, "tiny", "muted", "semi")
  bookPriceHeader:SetText("PRICE")
  bookPriceHeader:SetPoint("LEFT", bookHeader, "LEFT", 4, 0)
  headerText("AUCTIONS", 40, "RIGHT", "RIGHT", -157)
  headerText("UNITS", 42, "RIGHT", "RIGHT", -108)
  headerText("SUPPLY", 58, "RIGHT", "RIGHT", -4)
  local bookDivider = bookHost:CreateTexture(nil, "BORDER")
  bookDivider:SetPoint("TOPLEFT", bookHeader, "BOTTOMLEFT", 0, -1)
  bookDivider:SetPoint("TOPRIGHT", bookHeader, "BOTTOMRIGHT", 0, -1)
  bookDivider:SetHeight(1)
  bookDivider:SetColorTexture(1, 1, 1, 0.14)
  local depthRows = {}
  local function makeDepthRow(index)
    local row = CreateFrame("Frame", nil, bookHost)
    row:SetHeight(24)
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
    row.price:SetPoint("LEFT", row, "LEFT", 5, 0)
    row.auctions = ui.Text(row, "tiny", "sub")
    row.auctions:SetPoint("RIGHT", row, "RIGHT", -157, 0)
    row.auctions:SetWidth(40)
    row.auctions:SetJustifyH("RIGHT")
    row.units = ui.Text(row, "small", "sub")
    row.units:SetPoint("RIGHT", row, "RIGHT", -108, 0)
    row.units:SetWidth(42)
    row.units:SetJustifyH("RIGHT")
    row.cumulative = ui.Text(row, "small", "text")
    row.cumulative:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.cumulative:SetWidth(58)
    row.cumulative:SetJustifyH("RIGHT")
    depthRows[index] = row
    return row
  end

  local rows, colors = {}, ui.Colors()
  local selectedKey
  local refresh
  local selectedCharacters
  local filterButton = ui.Button(leftPane, "Characters: All", 140, 24)
  filterButton:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -14, -1)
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
    itemHeader:ClearAllPoints()
    itemHeader:SetPoint("TOPLEFT", header, "TOPLEFT", 4, -2)
    itemHeader:SetPoint("TOPRIGHT", header, "TOPRIGHT", selectedCharacters and count == 1 and -450 or -530, -2)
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
    if nextKey ~= oldKey then
      activeGroup = group
      priceManuallyEdited = false
      setPriceCopper(nil)
      local savedQuantity
      if group and MidasAuctionsDB and type(MidasAuctionsDB.itemQuantities) == "table" then
        savedQuantity = MidasAuctionsDB.itemQuantities[nextKey]
      end
      quantityInput:SetText(tostring(savedQuantity or 1))
    else
      activeGroup = group
    end
    postStatus:SetText("")
    updateSalesLock()
    for i = 1, #depthRows do depthRows[i]:Hide() end
    if not group or not group.marketKey then
      stockInfo:SetText("In your bags: 0 · Listed: 0")
      depositInfo:SetText("Deposit: —")
      bookIcon:Hide()
      bookSummary:Hide()
      bookHeader:Hide()
      bookDivider:Hide()
      bookTitle:Hide()
      bookMessage:SetText("Select an item to view its offer book.")
      bookMessage:Show()
      return
    end
    local api = _G.MidasAPI
    local depth = api and api.GetDepth and api.GetDepth(group.marketKey)
    local lowestPrice = liveAuctionPrice(group.marketKey)
    if not lowestPrice and depth and depth.levels and depth.levels[1] then
      lowestPrice = tonumber(depth.levels[1].price)
    end
    if lowestPrice and not priceManuallyEdited and not priceHasFocus() then
      setPriceCopper(lowestPrice)
    elseif not lowestPrice and nextKey ~= oldKey then
      postStatus:SetText("No live Auction House price; enter one manually.")
    end
    local _, bagStock = findBagStock(group)
    local listedStock = 0
    for _, auction in ipairs(group.auctions) do
      if not auction.sold then listedStock = listedStock + (tonumber(auction.count) or 0) end
    end
    stockInfo:SetText("In your bags: " .. tostring(bagStock or 0) .. " · Listed: " .. tostring(listedStock))
    recalculateDeposit()
    local levels = depth and depth.levels or {}
    local ownAtPrice = {}
    for _, auction in ipairs(group.auctions) do
      if not auction.sold then
        local price = math.floor((tonumber(auction.unitPrice) or 0) + 0.5)
        if price > 0 then
          local own = ownAtPrice[price] or { units = 0, auctions = 0 }
          own.units = own.units + (tonumber(auction.count) or 0)
          own.auctions = own.auctions + 1
          ownAtPrice[price] = own
        end
      end
    end
    local icon = group.itemID and ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(group.itemID))
      or (GetItemIcon and GetItemIcon(group.itemID)))
    if icon then bookIcon:SetTexture(icon); bookIcon:Show() else bookIcon:Hide() end
    if #levels == 0 and not next(ownAtPrice) then
      bookTitle:SetText(group.name)
      bookTitle:Show()
      bookSummary:SetText("No offer book in Midas' latest scan.")
      bookSummary:Show()
      bookHeader:Hide()
      bookDivider:Hide()
      bookMessage:Hide()
      return
    end
    bookTitle:SetText(group.name)
    bookTitle:Show()
    bookSummary:SetText(#levels > 0 and (tostring(#levels) .. " price levels · latest scan")
      or "Your active asks · no scan depth")
    bookSummary:Show()
    bookHeader:Show()
    bookDivider:Show()
    bookMessage:Hide()
    local displayLevels = {}
    for _, level in ipairs(levels) do
      local price = tonumber(level.price)
      if price then
        local own = ownAtPrice[price] or { units = 0, auctions = 0 }
        local item = {
          price = price,
          qty = math.max(tonumber(level.qty) or 0, own.units),
          auctions = math.max(tonumber(level.auctions) or 0, own.auctions),
          ownQty = own.units,
        }
        displayLevels[#displayLevels + 1] = item
        ownAtPrice[price] = nil
      end
    end
    for price, own in pairs(ownAtPrice) do
      displayLevels[#displayLevels + 1] = {
        price = price, qty = own.units, auctions = own.auctions,
        ownQty = own.units,
      }
    end
    table.sort(displayLevels, function(a, b) return a.price < b.price end)

    local cumulative, totalAuctions, shownLevels = 0, 0, math.min(#displayLevels, 20)
    for i = 1, shownLevels do
      local level = displayLevels[i]
      level.previous = cumulative
      cumulative = cumulative + (tonumber(level.qty) or 0)
      level.cum = cumulative
      totalAuctions = totalAuctions + (tonumber(level.auctions) or 0)
    end
    bookSummary:SetText(tostring(shownLevels) .. " price levels · " .. tostring(totalAuctions)
      .. " auctions · " .. tostring(cumulative) .. " units · "
      .. (#levels > 0 and "latest scan" or "active asks"))

    local maxCumulative = cumulative
    for i = 1, shownLevels do
      local level = displayLevels[i]
      local row = depthRows[i] or makeDepthRow(i)
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", bookDivider, "BOTTOMLEFT", 0, -((i - 1) * 24) - 1)
      row:SetPoint("RIGHT", bookHost, "RIGHT", -2, 0)
      local cumulative = tonumber(level.cum) or 0
      local width = bookHost:GetWidth() - 8
      local scale = maxCumulative > 0 and width / maxCumulative or 0
      local previousWidth = (tonumber(level.previous) or 0) * scale
      local ownWidth = (tonumber(level.ownQty) or 0) * scale
      local otherWidth = math.max(0, ((tonumber(level.qty) or 0) - (tonumber(level.ownQty) or 0)) * scale)
      local function placeBar(bar, x, barWidth)
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", row, "TOPLEFT", x, -2)
        bar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", x, 2)
        bar:SetWidth(math.max(0.01, barWidth))
        bar:SetShown(barWidth > 0)
      end
      placeBar(row.previousBar, 0, previousWidth)
      placeBar(row.otherBar, previousWidth, otherWidth)
      placeBar(row.ownBar, previousWidth + otherWidth, ownWidth)
      row.price:SetText(money(ui, level.price))
      row.auctions:SetText(tostring(level.auctions or 0))
      row.units:SetText(tostring(level.qty or 0))
      row.cumulative:SetText(tostring(cumulative))
      if (level.ownQty or 0) > 0 then
        setColor(row.units, "green")
      else
        setColor(row.units, "sub")
      end
      row:Show()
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
    row.quantity = ui.Text(row, "small", "sub")
    row.quantity:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.quantity:SetWidth(38)
    row.quantity:SetJustifyH("RIGHT")
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(16, 16)
    row.icon:SetPoint("LEFT", row, "LEFT", 43, 0)
    row.listing = ui.Text(row, "small", "text", "medium")
    row.listing:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
    row.listing:SetPoint("RIGHT", row, "RIGHT", -530, 0)
    row.listing:SetJustifyH("LEFT")
    row.listing:SetWordWrap(false)
    row.character = ui.Text(row, "tiny", "sub")
    row.character:SetPoint("RIGHT", row, "RIGHT", -450, 0)
    row.character:SetWidth(74)
    row.character:SetJustifyH("RIGHT")

    row.price = ui.Text(row, "small", "teal")
    row.price:SetPoint("RIGHT", row, "RIGHT", -370, 0)
    row.price:SetWidth(76)
    row.price:SetJustifyH("RIGHT")
    row.current = ui.Text(row, "small", "text")
    row.current:SetPoint("RIGHT", row, "RIGHT", -236, 0)
    row.current:SetWidth(130)
    row.current:SetJustifyH("RIGHT")
    row.net = ui.Text(row, "small", "green")
    row.net:SetPoint("RIGHT", row, "RIGHT", -78, 0)
    row.net:SetWidth(76)
    row.net:SetJustifyH("RIGHT")
    row.incoming = ui.Text(row, "small", "green")
    row.incoming:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.incoming:SetWidth(76)
    row.incoming:SetJustifyH("RIGHT")
    row:SetScript("OnEnter", function(self)
      if self.link or self.itemID then ui.ShowItemTip(self, self.link or self.itemID) end
    end)
    row:SetScript("OnLeave", function() ui.HideTip() end)
    row:SetScript("OnClick", function(self, button)
      if self.groupKey then
        selectedKey = self.groupKey
        refresh()
      end
      if button == "RightButton" and (self.itemID or self.link) then
        ui.ItemMenu(self.itemID or self.link)
      end
    end)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    rows[index] = row
    return row
  end

  refresh = function()
    local onlyCharacter = rebuildFilter()
    local groups = auctionGroups
    if not groups then
      local groupsByKey
      groups, groupsByKey = {}, {}
      local characters = MidasAuctionsDB and MidasAuctionsDB.characters or {}
      local faction = playerFaction()
      for characterKey, snapshot in pairs(characters) do
        if faction and snapshot.faction == faction and (not selectedCharacters or selectedCharacters[characterKey]) then
          for _, auction in ipairs(snapshot.auctions or {}) do
            local itemKey = auction.key or auction.itemID or auction.link or auction.name
            local key = tostring(itemKey) .. "::" .. characterKey
            local group = groupsByKey[key]
            if not group then
              group = { key = key, itemID = auction.itemID, link = auction.link, marketKey = auction.marketKey,
                name = auction.name, quality = auction.quality, characterKey = characterKey,
                characterName = snapshot.name or characterKey, auctions = {} }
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
          if a.sold ~= b.sold then return not a.sold end
          return (a.timeLeft or 99) < (b.timeLeft or 99)
        end)
      end
      table.sort(groups, function(a, b)
        if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
        return (a.characterName or ""):lower() < (b.characterName or ""):lower()
      end)
      auctionGroups = groups
    end
    local selectedGroup
    for _, group in ipairs(groups) do
      if group.key == selectedKey then selectedGroup = group; break end
    end
    if not selectedGroup then
      selectedGroup = groups[1]
      selectedKey = selectedGroup and selectedGroup.key or nil
    end
    local onSale, incoming, totalNet, auctionsCount, soldAuctions = 0, 0, 0, 0, 0
    local rowIndex, y = 0, 0
    for _, group in ipairs(groups) do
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
      totalNet = totalNet + groupNet

      local function nextRow()
        rowIndex = rowIndex + 1
        local row = rows[rowIndex] or makeRow(rowIndex)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -y)
        row:SetPoint("RIGHT", content, "RIGHT", -8, 0)
        row.stripe:SetShown((rowIndex % 2) == 0)
        row:Show()
        return row
      end

      local itemRow = nextRow()
      itemRow.itemID, itemRow.link = group.itemID, group.link
      itemRow.groupKey = group.key
      itemRow.selection:SetShown(group.key == selectedKey)
      itemRow:SetHeight(GROUP_HEIGHT)
      itemRow.character:SetText(onlyCharacter and "" or group.characterName)
      itemRow.character:SetShown(not onlyCharacter)
      itemRow.listing:ClearAllPoints()
      itemRow.listing:SetPoint("LEFT", itemRow.icon, "RIGHT", 5, 0)
      itemRow.listing:SetPoint("RIGHT", itemRow, "RIGHT", onlyCharacter and -450 or -530, 0)
      itemRow.listing:SetText(group.name .. " |cff999999" .. groupActive .. " active, " .. groupSold .. " sold|r")
      itemRow.quantity:SetText(groupQuantity > 0 and (tostring(groupQuantity) .. " x") or "")
      local icon = group.itemID and ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(group.itemID))
        or (GetItemIcon and GetItemIcon(group.itemID)))
      if icon then itemRow.icon:SetTexture(icon); itemRow.icon:Show() else itemRow.icon:SetTexture(nil); itemRow.icon:Hide() end
      itemRow.price:SetText(groupOwnLow and money(ui, groupOwnLow) or "")
      local marketPrice = groupActive > 0 and liveAuctionPrice(group.marketKey) or nil
      if marketPrice and groupOwnLow then marketPrice = math.max(marketPrice, groupOwnLow) end
      local difference = marketPrice and groupOwnLow and (marketPrice - groupOwnLow) or nil
      local currentText = ""
      if marketPrice then
        currentText = formatCopper(marketPrice)
        if difference then
          local sign = difference > 0 and "+" or difference < 0 and "-" or ""
          currentText = currentText .. " (" .. sign .. formatCopper(math.abs(difference)) .. ")"
        end
      end
      itemRow.current:SetText(currentText)
      itemRow.net:SetText(groupNet > 0 and money(ui, groupNet) or "")
      itemRow.incoming:SetText(groupIncoming > 0 and money(ui, groupIncoming) or "")
      setItemQualityColor(itemRow.listing, group.quality)
      setColor(itemRow.quantity, "sub")
      setColor(itemRow.price, "teal")
      setColor(itemRow.current, difference and (difference < 0 and "red" or difference > 0 and "green" or "muted") or "muted")
      setColor(itemRow.net, "text")
      setColor(itemRow.incoming, "text")
      y = y + GROUP_HEIGHT

    end

    for i = rowIndex + 1, #rows do rows[i]:Hide() end
    footer:ClearAllPoints()
    footer:SetPoint("TOPLEFT", content, "TOPLEFT", 4, -y)
    footer:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    footer.net:SetText(totalNet > 0 and money(ui, totalNet) or "")
    footer.incoming:SetText(incoming > 0 and money(ui, incoming) or "")
    setColor(footer.net, "text")
    setColor(footer.incoming, "text")
    metricValues[1]:SetText(ui.Money(onSale, true))
    metricValues[2]:SetText(tostring(auctionsCount))
    metricValues[3]:SetText(ui.Money(incoming, true))
    metricValues[4]:SetText(tostring(soldAuctions))
    for i = 1, #metricValues do setColor(metricValues[i], "text") end
    content:SetHeight(math.max(1, y + footer:GetHeight()))
    refreshOfferbook(selectedGroup)
  end

  refreshButton:SetScript("OnClick", function()
    auctionGroups = nil
    requestAuctions()
    refresh()
  end)
  refreshTab = refresh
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
    version = "0.8.2",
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
      Hint = "Click an item to show Midas' offer book on the right; right-click it for item actions.",
    },
    events = {
      AH_SHOW = function()
        if api.UI and api.UI.RequestRefresh then api.UI.RequestRefresh() end
      end,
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
