local BOSS_HUD_OPCODE = 225
local PROTOCOL_VERSION = 1
local ICON_PATH = '/game_cyclopedia/images/bestiary/icons/monster-icon-%s-resist'
local COLOR_RESISTANCE = '#9fd08a'
local COLOR_VULNERABILITY = '#ff8f6b'

-- Also the tie-breaking order for equal values.
local ELEMENTS = {
    'physical', 'fire', 'ice', 'earth', 'energy', 'holy', 'death', 'drowning', 'lifedrain', 'manadrain'
}

local hudPanel = nil
local bosses = {}
local currentBoss = nil
local arenaBoss = nil
local refreshEvent = nil

local function getWidget(id)
    return hudPanel:recursiveGetChildById(id)
end

local function hideBoss()
    currentBoss = nil
    if hudPanel then
        hudPanel:hide()
    end
end

local function getBossData(creature)
    return creature:isMonster() and bosses[creature:getName():lower()] or nil
end

local function isVisibleBoss(creature)
    if not getBossData(creature) or creature:isDead() or not creature:canBeSeen() then
        return false
    end

    local creatureType = creature:getType()
    if creatureType == CreatureTypeSummonOwn or creatureType == CreatureTypeSummonOther then
        return false
    end

    local position = creature:getPosition()
    return position ~= nil and modules.game_interface.getMapPanel():isInRange(position)
end

local function describe(creature)
    return { id = creature:getId(), name = creature:getName(), percent = creature:getHealthPercent() }
end

-- The attacked boss wins, then the one already displayed, then any other visible boss.
-- With none on screen, the boss of the player's arena is shown from the server state.
local function findBoss()
    local target = g_game.getAttackingCreature()
    local found = nil
    for _, creature in ipairs(modules.game_interface.getMapPanel():getSpectators()) do
        if isVisibleBoss(creature) then
            if target and creature:getId() == target:getId() then
                return describe(creature)
            end
            if not found or currentBoss and creature:getId() == currentBoss.id then
                found = creature
            end
        end
    end
    return found and describe(found) or arenaBoss
end

local function addElement(panel, element, color)
    local widget = g_ui.createWidget('BossHudElement', panel)
    widget.icon:setImageSource(string.format(ICON_PATH, element.key))
    widget.value:setText(math.abs(element.percent) .. '%')
    widget.value:setColor(color)
    widget:addAnchor(AnchorTop, 'parent', AnchorTop)
    return widget
end

local function renderElements(elements)
    local resistances = {}
    local vulnerabilities = {}
    for order, key in ipairs(ELEMENTS) do
        local percent = elements[key]
        if type(percent) == 'number' and percent ~= 0 then
            local list = percent > 0 and resistances or vulnerabilities
            table.insert(list, { key = key, percent = percent, order = order })
        end
    end

    -- Strongest first; both sides are laid out from the outer edge inwards.
    local function strongestFirst(a, b)
        local left, right = math.abs(a.percent), math.abs(b.percent)
        if left ~= right then
            return left > right
        end
        return a.order < b.order
    end
    table.sort(resistances, strongestFirst)
    table.sort(vulnerabilities, strongestFirst)

    local resistancePanel = getWidget('resistances')
    resistancePanel:destroyChildren()
    for index, element in ipairs(resistances) do
        local widget = addElement(resistancePanel, element, COLOR_RESISTANCE)
        widget:addAnchor(AnchorLeft, 'parent', AnchorLeft)
        widget:setMarginLeft((index - 1) * widget:getWidth())
    end

    local vulnerabilityPanel = getWidget('vulnerabilities')
    vulnerabilityPanel:destroyChildren()
    for index, element in ipairs(vulnerabilities) do
        local widget = addElement(vulnerabilityPanel, element, COLOR_VULNERABILITY)
        widget:addAnchor(AnchorRight, 'parent', AnchorRight)
        widget:setMarginRight((index - 1) * widget:getWidth())
    end
end

local function refresh()
    if not hudPanel or not g_game.isOnline() then
        return
    end

    local boss = findBoss()
    if not boss then
        hideBoss()
        return
    end

    local changed = not currentBoss or currentBoss.id ~= boss.id
    currentBoss = boss
    if changed then
        getWidget('healthBar'):setText(boss.name)
        renderElements(bosses[boss.name:lower()].elements)
        hudPanel:show()
        hudPanel:raise()
    end
    getWidget('healthBar'):setPercent(boss.percent)
end

-- Creature events fire before the map settles, and often several at once.
local function queueRefresh()
    if refreshEvent or next(bosses) == nil then
        return
    end
    refreshEvent = addEvent(function()
        refreshEvent = nil
        refresh()
    end)
end

local function onCreatureChange(creature)
    -- Do not fall back to the last server state of a boss that just died on screen.
    if arenaBoss and creature:getId() == arenaBoss.id and creature:isDead() then
        arenaBoss = nil
    end
    if creature:isLocalPlayer() or getBossData(creature) then
        queueRefresh()
    end
end

local function onArenaState(data)
    if type(data.id) ~= 'number' or type(data.name) ~= 'string' or type(data.percent) ~= 'number' or
        not bosses[data.name:lower()] then
        return
    end

    arenaBoss = { id = data.id, name = data.name, percent = data.percent }
    queueRefresh()
end

local function onCatalog(data)
    if type(data.bosses) ~= 'table' then
        return
    end

    bosses = {}
    for _, boss in ipairs(data.bosses) do
        if type(boss) == 'table' and type(boss.name) == 'string' then
            bosses[boss.name:lower()] = {
                elements = type(boss.elements) == 'table' and boss.elements or {}
            }
        end
    end
    hideBoss()
    queueRefresh()
end

local function onExtendedOpcode(protocol, opcode, data)
    if type(data) ~= 'table' or data.version ~= PROTOCOL_VERSION then
        return
    end

    if data.action == 'catalog' then
        onCatalog(data)
    elseif data.action == 'arena' then
        onArenaState(data)
    elseif data.action == 'arenaEnd' then
        arenaBoss = nil
        queueRefresh()
    end
end

local function requestCatalog()
    local protocol = g_game.getProtocolGame()
    if protocol then
        protocol:sendExtendedJSONOpcode(BOSS_HUD_OPCODE, { version = PROTOCOL_VERSION, action = 'catalog' })
    end
end

local function resetSession()
    if refreshEvent then
        removeEvent(refreshEvent)
        refreshEvent = nil
    end
    bosses = {}
    arenaBoss = nil
    hideBoss()
end

local gameEvents = {
    onGameStart = requestCatalog,
    onGameEnd = resetSession,
    onAttackingCreatureChange = queueRefresh
}

local creatureEvents = {
    onAppear = onCreatureChange,
    onDisappear = onCreatureChange,
    onPositionChange = onCreatureChange,
    onHealthPercentChange = onCreatureChange
}

local playerEvents = {
    onPositionChange = onCreatureChange
}

function init()
    hudPanel = g_ui.loadUI('bosshud', modules.game_interface.getMapPanel())
    hudPanel:hide()

    ProtocolGame.registerExtendedJSONOpcode(BOSS_HUD_OPCODE, onExtendedOpcode)
    connect(g_game, gameEvents)
    connect(Creature, creatureEvents)
    connect(LocalPlayer, playerEvents)

    if g_game.isOnline() then
        requestCatalog()
    end
end

function terminate()
    disconnect(g_game, gameEvents)
    disconnect(Creature, creatureEvents)
    disconnect(LocalPlayer, playerEvents)
    pcall(ProtocolGame.unregisterExtendedJSONOpcode, BOSS_HUD_OPCODE)

    resetSession()
    if hudPanel then
        hudPanel:destroy()
        hudPanel = nil
    end
end
