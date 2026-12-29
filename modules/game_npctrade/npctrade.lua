BUY = 1
SELL = 2
CURRENCY = 'gold'
CURRENCY_DECIMAL = false
WEIGHT_UNIT = 'oz'
LAST_INVENTORY = InventorySlotLast

npcWindow = nil
itemsPanel = nil
radioTabs = nil
radioItems = nil
searchText = nil
setupPanel = nil
quantityScroll = nil
nameLabel = nil
priceLabel = nil
moneyLabel = nil
weightDesc = nil
weightLabel = nil
capacityDesc = nil
capacityLabel = nil
tradeButton = nil
buyTab = nil
sellTab = nil
initialized = false

showWeight = true
buyWithBackpack = nil
ignoreCapacity = nil
ignoreEquipped = nil
showAllItems = nil
sellAllButton = nil

playerFreeCapacity = 0
playerMoney = 0
tradeItems = {}
playerItems = {}
selectedItem = nil

cancelNextRelease = nil

local NPC_TRADE_LIMIT_OPCODE = 224
local NPC_TRADE_LIMIT_DOMAIN = 'npc_trade'
local quantityValueLabel
local strictShopSession
local limitItemId
local purchaseLimit
local limitPollingEvent
local requestId = 0
local lastLimitResponse = 0

local function requestPurchaseLimit()
    if not strictShopSession or getCurrentTradeType() ~= BUY or not selectedItem then
        return
    end
    local protocol = g_game.getProtocolGame()
    if not protocol then
        return
    end
    requestId = requestId + 1
    local request = string.format('%s:limit:%d:%d:%d',
        NPC_TRADE_LIMIT_DOMAIN, strictShopSession, selectedItem.ptr:getId(), requestId)
    protocol:sendExtendedOpcode(NPC_TRADE_LIMIT_OPCODE, request)
end

local function clearPurchaseLimit()
    limitItemId = nil
    purchaseLimit = nil
    lastLimitResponse = requestId
end

local function resetShopLimits()
    if limitPollingEvent then
        removeEvent(limitPollingEvent)
        limitPollingEvent = nil
    end
    strictShopSession = nil
    clearPurchaseLimit()
end

local function onShopLimitOpcode(_, _, data)
    if type(data) ~= 'table' or data.domain ~= NPC_TRADE_LIMIT_DOMAIN then
        return
    end
    if data.action == 'open' and type(data.session) == 'number' then
        resetShopLimits()
        strictShopSession = data.session
        buyWithBackpack:setVisible(false)
        ignoreCapacity:setVisible(false)
        refreshPlayerGoods()
        -- Moving an item between closed bags can change the number of free
        -- slots without a capacity or container update reaching the client.
        limitPollingEvent = cycleEvent(requestPurchaseLimit, 500)
    elseif data.action == 'limit' and strictShopSession and data.session == strictShopSession
        and data.itemId == limitItemId and type(data.requestId) == 'number'
        and data.requestId > lastLimitResponse and type(data.maxAmount) == 'number' then
        lastLimitResponse = data.requestId
        purchaseLimit = math.max(0, math.min(100, math.floor(data.maxAmount)))
        if selectedItem and getCurrentTradeType() == BUY then
            refreshItem(selectedItem)
        end
    end
end

function init()
    npcWindow = g_ui.displayUI('npctrade')
    npcWindow:setVisible(false)

    itemsPanel = npcWindow:recursiveGetChildById('itemsPanel')
    searchText = npcWindow:recursiveGetChildById('searchText')

    setupPanel = npcWindow:recursiveGetChildById('setupPanel')
    quantityScroll = setupPanel:getChildById('quantityScroll')
    quantityValueLabel = setupPanel:getChildById('quantityValue')
    nameLabel = setupPanel:getChildById('name')
    priceLabel = setupPanel:getChildById('price')
    moneyLabel = npcWindow:recursiveGetChildById('money')
    weightDesc = setupPanel:getChildById('weightDesc')
    weightLabel = setupPanel:getChildById('weight')
    capacityDesc = npcWindow:recursiveGetChildById('capacityDesc')
    capacityLabel = npcWindow:recursiveGetChildById('capacity')
    tradeButton = npcWindow:recursiveGetChildById('tradeButton')

    buyWithBackpack = npcWindow:recursiveGetChildById('buyWithBackpack')
    ignoreCapacity = npcWindow:recursiveGetChildById('ignoreCapacity')
    ignoreEquipped = npcWindow:recursiveGetChildById('ignoreEquipped')
    showAllItems = npcWindow:recursiveGetChildById('showAllItems')
    sellAllButton = npcWindow:recursiveGetChildById('sellAllButton')

    buyTab = npcWindow:getChildById('buyTab')
    sellTab = npcWindow:getChildById('sellTab')

    radioTabs = UIRadioGroup.create()
    radioTabs:addWidget(buyTab)
    radioTabs:addWidget(sellTab)
    radioTabs:selectWidget(buyTab)
    radioTabs.onSelectionChange = onTradeTypeChange

    cancelNextRelease = false

    if g_game.isOnline() then
        playerFreeCapacity = g_game.getLocalPlayer():getFreeCapacity()
    end

    connect(g_game, {
        onGameEnd = hide,
        onOpenNpcTrade = onOpenNpcTrade,
        onCloseNpcTrade = onCloseNpcTrade,
        onPlayerGoods = onPlayerGoods
    })

    connect(LocalPlayer, {
        onFreeCapacityChange = onFreeCapacityChange,
        onInventoryChange = onInventoryChange
    })
    ProtocolGame.registerExtendedJSONOpcode(NPC_TRADE_LIMIT_OPCODE, onShopLimitOpcode)

    initialized = true
end

function terminate()
    initialized = false
    resetShopLimits()
    ProtocolGame.unregisterExtendedJSONOpcode(NPC_TRADE_LIMIT_OPCODE)
    npcWindow:destroy()

    disconnect(g_game, {
        onGameEnd = hide,
        onOpenNpcTrade = onOpenNpcTrade,
        onCloseNpcTrade = onCloseNpcTrade,
        onPlayerGoods = onPlayerGoods
    })

    disconnect(LocalPlayer, {
        onFreeCapacityChange = onFreeCapacityChange,
        onInventoryChange = onInventoryChange
    })
end

function show()
    if g_game.isOnline() then
        if #tradeItems[BUY] > 0 then
            radioTabs:selectWidget(buyTab)
        else
            radioTabs:selectWidget(sellTab)
        end

        npcWindow:show()
        npcWindow:raise()
        npcWindow:focus()
    end
end

function hide()
    resetShopLimits()
    npcWindow:hide()
end

function onItemBoxChecked(widget)
    if widget:isChecked() then
        local item = widget.item
        selectedItem = item
        refreshItem(item)

        if getCurrentTradeType() == SELL then
            quantityScroll:setValue(quantityScroll:getMaximum())
        end
    end
end

function onQuantityValueChange(quantity)
    if quantityValueLabel then
        quantityValueLabel:setText(tostring(quantity))
    end
    if selectedItem then
        weightLabel:setText(string.format('%.2f', selectedItem.weight * quantity) .. ' ' .. WEIGHT_UNIT)
        priceLabel:setText(formatCurrency(getItemPrice(selectedItem)))
    end
end

function onTradeTypeChange(radioTabs, selected, deselected)
    tradeButton:setText(selected:getText())
    selected:setOn(true)
    deselected:setOn(false)

    local currentTradeType = getCurrentTradeType()
    buyWithBackpack:setVisible(currentTradeType == BUY and not strictShopSession)
    ignoreCapacity:setVisible(currentTradeType == BUY and not strictShopSession)
    ignoreEquipped:setVisible(currentTradeType == SELL)
    showAllItems:setVisible(currentTradeType == SELL)
    sellAllButton:setVisible(currentTradeType == SELL)

    refreshTradeItems()
    refreshPlayerGoods()
end

function onTradeClick()
    if not selectedItem or quantityScroll:getValue() < 1 then
        return
    end
    if getCurrentTradeType() == BUY then
        if strictShopSession and (not purchaseLimit or quantityScroll:getValue() > purchaseLimit) then
            return
        end
        g_game.buyItem(selectedItem.ptr, quantityScroll:getValue(), not strictShopSession and ignoreCapacity:isChecked(),
                       not strictShopSession and buyWithBackpack:isChecked())
    else
        g_game.sellItem(selectedItem.ptr, quantityScroll:getValue(), ignoreEquipped:isChecked())
    end
end

function onSearchTextChange()
    refreshPlayerGoods()
end

function itemPopup(self, mousePosition, mouseButton)
    if cancelNextRelease then
        cancelNextRelease = false
        return false
    end

    if mouseButton == MouseRightButton then
        local menu = g_ui.createWidget('PopupMenu')
        menu:setGameMenu(true)
        menu:addOption(tr('Look'), function()
            return g_game.inspectNpcTrade(self:getItem())
        end)
        menu:display(mousePosition)
        return true
    elseif ((g_mouse.isPressed(MouseLeftButton) and mouseButton == MouseRightButton) or
        (g_mouse.isPressed(MouseRightButton) and mouseButton == MouseLeftButton)) then
        cancelNextRelease = true
        g_game.inspectNpcTrade(self:getItem())
        return true
    end
    return false
end

function onBuyWithBackpackChange()
    if selectedItem then
        refreshItem(selectedItem)
    end
end

function onIgnoreCapacityChange()
    refreshPlayerGoods()
end

function onIgnoreEquippedChange()
    refreshPlayerGoods()
end

function onShowAllItemsChange()
    refreshPlayerGoods()
end

function setCurrency(currency, decimal)
    CURRENCY = currency
    CURRENCY_DECIMAL = decimal
end

function setShowWeight(state)
    showWeight = state
    weightDesc:setVisible(state)
    weightLabel:setVisible(state)
end

function setShowYourCapacity(state)
    capacityDesc:setVisible(state)
    capacityLabel:setVisible(state)
    ignoreCapacity:setVisible(state and not strictShopSession)
end

function clearSelectedItem()
    clearPurchaseLimit()
    if selectedItem then
        selectedItem = nil
        radioItems:selectWidget(nil)
    end
    nameLabel:clearText()
    nameLabel:removeTooltip()
    weightLabel:clearText()
    priceLabel:clearText()
    tradeButton:disable()
    quantityScroll:setRange(0, 0)
    quantityValueLabel:setText('0')
end

function getCurrentTradeType()
    if tradeButton:getText() == tr('Buy') then
        return BUY
    else
        return SELL
    end
end

function getItemPrice(item, single)
    local amount = 1
    local single = single or false
    if not single then
        amount = quantityScroll:getValue()
    end
    if getCurrentTradeType() == BUY then
        if not strictShopSession and buyWithBackpack:isChecked() then
            if item.ptr:isStackable() then
                return item.price * amount + 20
            else
                return item.price * amount + math.ceil(amount / 20) * 20
            end
        end
    end
    return item.price * amount
end

function getSellQuantity(item)
    if not item or not playerItems[item:getId()] then
        return 0
    end
    local removeAmount = 0
    if ignoreEquipped:isChecked() then
        local localPlayer = g_game.getLocalPlayer()
        for i = InventorySlotFirst, LAST_INVENTORY do
            if i ~= InventorySlotPurse then
                local inventoryItem = localPlayer:getInventoryItem(i)
                if inventoryItem and inventoryItem:getId() == item:getId() then
                    removeAmount = removeAmount + inventoryItem:getCount()
                end
            end
        end
    end
    return playerItems[item:getId()] - removeAmount
end

function canTradeItem(item)
    if getCurrentTradeType() == BUY then
        return
            (playerFreeCapacity >= item.weight or (not strictShopSession and ignoreCapacity:isChecked())) and
                playerMoney >= getItemPrice(item, true)
    else
        return getSellQuantity(item.ptr) > 0
    end
end

function refreshItem(item)
    nameLabel:setText(item.name)
    nameLabel:setTooltip(item.name)

    if getCurrentTradeType() == BUY then
        local finalCount
        if strictShopSession then
            if limitItemId ~= item.ptr:getId() then
                clearPurchaseLimit()
                limitItemId = item.ptr:getId()
                requestPurchaseLimit()
            end
            local capacityMaxCount = item.weight > 0 and math.floor(playerFreeCapacity / item.weight) or getMaxAmount()
            local priceMaxCount = math.floor(playerMoney / item.price)
            finalCount = math.max(0, math.min(purchaseLimit or 0, capacityMaxCount, priceMaxCount))
        else
            local capacityMaxCount = getMaxAmount()
            if item.weight > 0 and not ignoreCapacity:isChecked() then
                capacityMaxCount = math.floor(playerFreeCapacity / item.weight)
            end
            local priceMaxCount = math.floor(playerMoney / getItemPrice(item, true))
            finalCount = math.max(0, math.min(getMaxAmount(), priceMaxCount, capacityMaxCount))
        end
        quantityScroll:setRange(finalCount > 0 and 1 or 0, finalCount)
    else
        local finalCount = math.max(0, math.min(getMaxAmount(), getSellQuantity(item.ptr)))
        quantityScroll:setRange(finalCount > 0 and 1 or 0, finalCount)
    end
    tradeButton:setEnabled(quantityScroll:getMaximum() > 0)

    onQuantityValueChange(quantityScroll:getValue())

    setupPanel:enable()
end

function refreshTradeItems()
    local layout = itemsPanel:getLayout()
    layout:disableUpdates()

    clearSelectedItem()

    searchText:clearText()
    setupPanel:disable()
    itemsPanel:destroyChildren()

    if radioItems then
        radioItems:destroy()
    end
    radioItems = UIRadioGroup.create()

    local currentTradeItems = tradeItems[getCurrentTradeType()]
    for key, item in pairs(currentTradeItems) do
        local itemBox = g_ui.createWidget('NPCItemBox', itemsPanel)
        itemBox.item = item

        itemBox:getChildById('offerName'):setText(item.name)
        itemBox:setTooltip(item.name)
        local offerWeight = itemBox:getChildById('offerWeight')
        offerWeight:setVisible(showWeight)
        if showWeight then
            offerWeight:setText(string.format('%.2f', item.weight) .. ' ' .. WEIGHT_UNIT)
        end
        itemBox:getChildById('offerPrice'):setText(formatCurrency(item.price))

        local itemWidget = itemBox:getChildById('item')
        itemWidget:setItem(item.ptr)
        itemWidget.onMouseRelease = itemPopup

        radioItems:addWidget(itemBox)
    end

    layout:enableUpdates()
    layout:update()
end

function refreshPlayerGoods()
    if not initialized then
        return
    end

    checkSellAllTooltip()

    moneyLabel:setText(formatCurrency(playerMoney))
    capacityLabel:setText(string.format('%.2f', playerFreeCapacity) .. ' ' .. WEIGHT_UNIT)

    local currentTradeType = getCurrentTradeType()
    local searchFilter = searchText:getText():lower()
    local foundSelectedItem = false

    local items = itemsPanel:getChildCount()
    for i = 1, items do
        local itemWidget = itemsPanel:getChildByIndex(i)
        local item = itemWidget.item

        local canTrade = canTradeItem(item)
        itemWidget:setOn(canTrade)
        itemWidget:setEnabled(canTrade)

        local searchCondition = (searchFilter == '') or
                                    (searchFilter ~= '' and string.find(item.name:lower(), searchFilter) ~= nil)
        local showAllItemsCondition = (currentTradeType == BUY) or (showAllItems:isChecked()) or
                                          (currentTradeType == SELL and not showAllItems:isChecked() and canTrade)
        itemWidget:setVisible(searchCondition and showAllItemsCondition)

        if selectedItem == item and itemWidget:isEnabled() and itemWidget:isVisible() then
            foundSelectedItem = true
        end
    end

    if not foundSelectedItem then
        clearSelectedItem()
    end

    if selectedItem then
        refreshItem(selectedItem)
    end
end

function onOpenNpcTrade(items)
    resetShopLimits()
    buyWithBackpack:setVisible(getCurrentTradeType() == BUY)
    ignoreCapacity:setVisible(getCurrentTradeType() == BUY)
    tradeItems[BUY] = {}
    tradeItems[SELL] = {}

    for key, item in pairs(items) do
        if item[4] > 0 then
            local newItem = {}
            newItem.ptr = item[1]
            newItem.name = item[2]
            newItem.weight = item[3] / 100
            newItem.price = item[4]
            table.insert(tradeItems[BUY], newItem)
        end

        if item[5] > 0 then
            local newItem = {}
            newItem.ptr = item[1]
            newItem.name = item[2]
            newItem.weight = item[3] / 100
            newItem.price = item[5]
            table.insert(tradeItems[SELL], newItem)
        end
    end

    refreshTradeItems()
    addEvent(show) -- player goods has not been parsed yet
end

function closeNpcTrade()
    g_game.closeNpcTrade()
    hide()
end

function onCloseNpcTrade()
    hide()
end

function onPlayerGoods(money, items)
    playerMoney = money

    playerItems = {}
    for key, item in pairs(items) do
        local id = item[1]:getId()
        if not playerItems[id] then
            playerItems[id] = item[2]
        else
            playerItems[id] = playerItems[id] + item[2]
        end
    end

    refreshPlayerGoods()
end

function onFreeCapacityChange(localPlayer, freeCapacity, oldFreeCapacity)
    playerFreeCapacity = freeCapacity

    if npcWindow:isVisible() then
        refreshPlayerGoods()
    end
end

function onInventoryChange(inventory, item, oldItem)
    refreshPlayerGoods()
end

function getTradeItemData(id, type)
    if table.empty(tradeItems[type]) then
        return false
    end

    if type then
        for key, item in pairs(tradeItems[type]) do
            if item.ptr and item.ptr:getId() == id then
                return item
            end
        end
    else
        for _, items in pairs(tradeItems) do
            for key, item in pairs(items) do
                if item.ptr and item.ptr:getId() == id then
                    return item
                end
            end
        end
    end
    return false
end

function checkSellAllTooltip()
    sellAllButton:setEnabled(true)
    sellAllButton:removeTooltip()

    local total = 0
    local info = ''
    local first = true

    for key, amount in pairs(playerItems) do
        local data = getTradeItemData(key, SELL)
        if data then
            amount = getSellQuantity(data.ptr)
            if amount > 0 then
                if data and amount > 0 then
                    info = info .. (not first and '\n' or '') .. amount .. ' ' .. data.name .. ' (' .. data.price *
                               amount .. ' gold)'

                    total = total + (data.price * amount)
                    if first then
                        first = false
                    end
                end
            end
        end
    end
    if info ~= '' then
        info = info .. '\nTotal: ' .. total .. ' gold'
        sellAllButton:setTooltip(info)
    else
        sellAllButton:setEnabled(false)
    end
end

function formatCurrency(amount)
    if CURRENCY_DECIMAL then
        return string.format('%.02f', amount / 100.0) .. ' ' .. CURRENCY
    else
        return amount .. ' ' .. CURRENCY
    end
end

function getMaxAmount()
    if getCurrentTradeType() == SELL and g_game.getFeature(GameDoubleShopSellAmount) then
        return 10000
    end
    return 100
end

function sellAll()
    for itemid, item in pairs(playerItems) do
        local item = Item.create(itemid)
        local amount = getSellQuantity(item)
        if amount > 0 then
            g_game.sellItem(item, amount, ignoreEquipped:isChecked())
        end
    end
end
