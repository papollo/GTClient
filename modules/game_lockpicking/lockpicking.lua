-- Lockpicking minigame. The protocol is described in the server file
-- data/lib/gothicTales/lockpicking_service.lua (extended opcode 227, domain: lockpicking).
local LOCKPICKING_OPCODE = 227
local PROTOCOL_VERSION = 1
local FRAME_INTERVAL = 16
local HIT_FLASH_MS = 180
local RESULT_DISPLAY_MS = 600
local RESULT_TIMEOUT_MS = 3000
local KEY_RELEASE_INTERVAL = 50
local TRACK_RADIUS = 150 -- way of a key from the edge of the track to the middle of the keyhole
local FADE_WIDTH = 30 -- keys fade in and out at the edges of the track
local MAX_KEYS = 20
local HIT_COLOR = '#ffd21f'
local MISS_COLOR = '#e8291c'

local KEYS = {
    [KeyW] = 'W',
    [KeyS] = 'S',
    [KeyA] = 'A',
    [KeyD] = 'D'
}

local bar = nil
local session = nil
local frameEvent = nil
local closeEvent = nil
local flashEvent = nil
local unlockEvent = nil
local inputLocked = false

local function cancelEvent(event)
    if event then
        removeEvent(event)
    end
end

local function setChatEditable(editable)
    local textEdit = modules.game_console and modules.game_console.consoleTextEdit
    if textEdit and not textEdit:isDestroyed() then
        textEdit:setEditable(editable)
    end
end

local function lockInput()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    inputLocked = true
    setChatEditable(false)
end

-- A held key repeats, so the chat and walking get W, S, A and D back only after they are released.
local function unlockInput()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    if not inputLocked then
        return
    end
    for keyCode in pairs(KEYS) do
        if g_keyboard.isKeyPressed(keyCode) then
            unlockEvent = scheduleEvent(unlockInput, KEY_RELEASE_INTERVAL)
            return
        end
    end
    inputLocked = false
    setChatEditable(true)
end

local function destroyBar()
    cancelEvent(frameEvent)
    cancelEvent(closeEvent)
    cancelEvent(flashEvent)
    frameEvent = nil
    closeEvent = nil
    flashEvent = nil
    session = nil
    if bar then
        if not bar:isDestroyed() then
            bar:destroy()
        end
        bar = nil
    end
end

local function closeBar()
    destroyBar()
    unlockInput()
end

local function hideFlash()
    flashEvent = nil
    if bar and not bar:isDestroyed() then
        bar:getChildById('flash'):hide()
        bar:getChildById('keyholeFlash'):hide()
    end
end

local function showFlash(color)
    cancelEvent(flashEvent)
    flashEvent = nil
    for _, id in ipairs({ 'flash', 'keyholeFlash' }) do
        local widget = bar:getChildById(id)
        widget:setImageColor(color)
        widget:show()
    end
end

local function getElapsed()
    return math.max(0, math.floor(g_clock.millis() - session.startedAt))
end

-- Way of a key in percent, 100 is the middle of the keyhole. Keys speed up like the marker in game_gathering.
local function getWay(index, elapsed)
    local onTrack = math.max(0, elapsed - session.times[index] + session.travelMs)
    return 100 * (onTrack / session.travelMs) ^ 2
end

local function updateKeys(elapsed)
    local center = bar:getWidth() / 2
    for index = session.index, #session.widgets do
        local widget = session.widgets[index]
        local offset = TRACK_RADIUS * (1 - getWay(index, elapsed) / 100)
        local visible = math.abs(offset) < TRACK_RADIUS
        widget:setVisible(visible)
        if visible then
            widget:setMarginLeft(math.floor(center + offset - widget:getWidth() / 2 + 0.5))
            widget:setOpacity(math.min(1, (TRACK_RADIUS - math.abs(offset)) / FADE_WIDTH))
        end
    end
end

local function send(action, data)
    local protocol = g_game.getProtocolGame()
    if not protocol then
        return
    end
    data = data or {}
    data.version = PROTOCOL_VERSION
    data.action = action
    data.sessionId = session.id
    protocol:sendExtendedJSONOpcode(LOCKPICKING_OPCODE, data)
end

-- Freezes the keys until the server answers.
local function waitForResult()
    session.finished = true
    cancelEvent(frameEvent)
    frameEvent = nil
    closeEvent = scheduleEvent(closeBar, RESULT_TIMEOUT_MS)
end

local function onMistake()
    showFlash(MISS_COLOR)
    local widget = session.widgets[session.index]
    widget:setColor(MISS_COLOR)
    waitForResult()
end

local function onFrame()
    frameEvent = nil
    if not session or session.finished or not bar or bar:isDestroyed() then
        return
    end

    local elapsed = getElapsed()
    updateKeys(elapsed)
    if getWay(session.index, elapsed) > 100 + session.zone then
        send('miss')
        onMistake()
        return
    end
    frameEvent = scheduleEvent(onFrame, FRAME_INTERVAL)
end

local function pressKey(key)
    local elapsed = getElapsed()
    local index = session.index
    updateKeys(elapsed)
    send('press', { index = index, key = key, elapsedMs = elapsed })

    if key ~= session.keys:sub(index, index) or math.abs(getWay(index, elapsed) - 100) > session.zone then
        onMistake()
        return
    end

    session.widgets[index]:hide()
    showFlash(HIT_COLOR)
    if index == #session.times then
        waitForResult()
        return
    end
    session.index = index + 1
    flashEvent = scheduleEvent(hideFlash, HIT_FLASH_MS)
end

local function isStartValid(data)
    if type(data.keys) ~= 'string' or not data.keys:match('^[WSAD]+$') or #data.keys > MAX_KEYS or
        type(data.times) ~= 'table' or #data.times ~= #data.keys or
        type(data.travelMs) ~= 'number' or data.travelMs <= 0 or type(data.zone) ~= 'number' or data.zone <= 0 then
        return false
    end
    for _, time in ipairs(data.times) do
        if type(time) ~= 'number' then
            return false
        end
    end
    return true
end

local function startSession(data)
    if not isStartValid(data) then
        g_logger.warning('[Lockpicking] Ignoring an invalid start payload.')
        return
    end

    local player = g_game.getLocalPlayer()
    if not player then
        return
    end

    destroyBar()
    bar = g_ui.loadUI('lockpicking', modules.game_interface.getMapPanel())
    if not bar then
        g_logger.error('[Lockpicking] The minigame could not be created.')
        return
    end

    session = {
        id = data.sessionId,
        keys = data.keys,
        times = data.times,
        travelMs = data.travelMs,
        zone = data.zone,
        index = 1,
        widgets = {},
        startedAt = g_clock.millis()
    }
    bar:getChildById('zone'):setWidth(math.floor(2 * TRACK_RADIUS * session.zone / 100 + 0.5))
    for index = 1, #session.keys do
        local widget = g_ui.createWidget('LockpickingKey', bar)
        widget:setText(session.keys:sub(index, index))
        session.widgets[index] = widget
    end
    player:attachWidget(bar)
    lockInput()
    onFrame()
end

local function showResult(success)
    cancelEvent(frameEvent)
    cancelEvent(closeEvent)
    frameEvent = nil
    session = nil
    unlockInput()

    if not bar or bar:isDestroyed() then
        bar = nil
        return
    end
    showFlash(success and HIT_COLOR or MISS_COLOR)
    closeEvent = scheduleEvent(closeBar, RESULT_DISPLAY_MS)
end

local function onExtendedOpcode(_, _, data)
    if type(data) ~= 'table' or data.version ~= PROTOCOL_VERSION or type(data.sessionId) ~= 'number' then
        g_logger.warning('[Lockpicking] Ignoring an invalid payload.')
        return
    end

    if data.action == 'start' then
        startSession(data)
    elseif session and data.sessionId == session.id then
        if data.action == 'result' then
            showResult(data.success == true)
        elseif data.action == 'cancel' then
            closeBar()
        end
    end
end

local function getLockpickingKey(keyCode, keyboardModifiers)
    if inputLocked and (keyboardModifiers == KeyboardNoModifier or keyboardModifiers == KeyboardShiftModifier) then
        return KEYS[keyCode]
    end
end

-- Both handlers run before walking and the hotkeys and stop the keys from reaching them.
local keyEvents = {
    onKeyDown = function(_, keyCode, keyboardModifiers)
        local key = getLockpickingKey(keyCode, keyboardModifiers)
        if not key then
            return false
        end
        if session and not session.finished then
            pressKey(key)
        end
        return true
    end,
    onKeyPress = function(_, keyCode, keyboardModifiers)
        return getLockpickingKey(keyCode, keyboardModifiers) ~= nil
    end
}

local gameEvents = {
    onGameStart = closeBar,
    onGameEnd = closeBar
}

function init()
    ProtocolGame.registerExtendedJSONOpcode(LOCKPICKING_OPCODE, onExtendedOpcode)
    connect(g_game, gameEvents)
    connect(modules.game_interface.getRootPanel(), keyEvents, true)
    connect(rootWidget, keyEvents, true)
end

function terminate()
    disconnect(g_game, gameEvents)
    disconnect(modules.game_interface.getRootPanel(), keyEvents)
    disconnect(rootWidget, keyEvents)
    pcall(ProtocolGame.unregisterExtendedJSONOpcode, LOCKPICKING_OPCODE)

    destroyBar()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    if inputLocked then
        inputLocked = false
        setChatEditable(true)
    end
end
