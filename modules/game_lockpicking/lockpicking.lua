-- Lock minigame: picking (W, S, A and D in the keyhole) and forcing (F when the shrinking ring is inside the ball on
-- the padlock). The protocol is described in the server file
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
local RING_RADIUS = 80 -- of the first, biggest ring; the zone of the ball is a percent of it
local RING_PAD = 2 -- empty margin in images/ring_<radius>.png
local RING_IMAGES = { 9, 13, 18, 25, 34, 45, 60, 80 } -- drawn by Sprites/script/make_lockpicking_ui.py
local HIT_COLOR = '#ffd21f'
local MISS_COLOR = '#e8291c'

local PICK_KEYS = {
    [KeyW] = 'W',
    [KeyS] = 'S',
    [KeyA] = 'A',
    [KeyD] = 'D'
}
local FORCE_KEYS = {
    [KeyF] = 'F'
}

local bar = nil
local session = nil
local frameEvent = nil
local closeEvent = nil
local flashEvent = nil
local unlockEvent = nil
local lockedKeys = nil -- keys taken by the minigame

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

local function lockInput(keys)
    cancelEvent(unlockEvent)
    unlockEvent = nil
    lockedKeys = keys
    setChatEditable(false)
end

-- A held key repeats, so the chat, walking and the hotkeys get the keys back only after they are released.
local function unlockInput()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    if not lockedKeys then
        return
    end
    for keyCode in pairs(lockedKeys) do
        if g_keyboard.isKeyPressed(keyCode) then
            unlockEvent = scheduleEvent(unlockInput, KEY_RELEASE_INTERVAL)
            return
        end
    end
    lockedKeys = nil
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
        local ball = bar:getChildById('ball')
        if ball then
            ball:setImageColor('#ffffff')
        else
            bar:getChildById('keyholeFlash'):hide()
        end
    end
end

local function showFlash(color)
    cancelEvent(flashEvent)
    flashEvent = nil
    -- Forcing has the ball, which is always visible, picking has the light inside the keyhole.
    for _, id in ipairs({ 'flash', 'ball', 'keyholeFlash' }) do
        local widget = bar:getChildById(id)
        if widget then
            widget:setImageColor(color)
            widget:show()
        end
    end
end

local function getElapsed()
    return math.max(0, math.floor(g_clock.millis() - session.startedAt))
end

-- Way of a key in percent, 100 is the middle of the keyhole. A ring has vanished at 100.
-- Both speed up like the marker in game_gathering.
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

local function updateRing(elapsed)
    local ring = bar:getChildById('ring')
    local radius = RING_RADIUS * (1 - getWay(session.index, elapsed) / 100)
    local visible = elapsed >= session.times[session.index] - session.travelMs and radius >= 1
    ring:setVisible(visible)
    if not visible then
        return
    end

    local imageRadius = RING_RADIUS
    for _, candidate in ipairs(RING_IMAGES) do
        if candidate >= radius then
            imageRadius = candidate
            break
        end
    end
    if session.ringImage ~= imageRadius then
        session.ringImage = imageRadius
        ring:setImageSource('/modules/game_lockpicking/images/ring_' .. imageRadius)
    end
    -- An even size keeps the ring centred on the ball.
    local size = 2 * math.floor((imageRadius + RING_PAD) * radius / imageRadius + 0.5)
    ring:setSize({ width = size, height = size })
end

local function updateCounter()
    bar:getChildById('counter'):setText(session.index .. '/' .. #session.times)
end

local function updateWidgets(elapsed)
    if session.force then
        updateRing(elapsed)
    else
        updateKeys(elapsed)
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

-- Freezes the minigame until the server answers.
local function waitForResult()
    session.finished = true
    cancelEvent(frameEvent)
    frameEvent = nil
    closeEvent = scheduleEvent(closeBar, RESULT_TIMEOUT_MS)
end

local function onMistake()
    showFlash(MISS_COLOR)
    if session.force then
        bar:getChildById('ring'):setImageColor(MISS_COLOR)
    else
        session.widgets[session.index]:setColor(MISS_COLOR)
    end
    waitForResult()
end

local function onFrame()
    frameEvent = nil
    if not session or session.finished or not bar or bar:isDestroyed() then
        return
    end

    local elapsed = getElapsed()
    updateWidgets(elapsed)
    if getWay(session.index, elapsed) > 100 + session.lateZone then
        send('miss')
        onMistake()
        return
    end
    frameEvent = scheduleEvent(onFrame, FRAME_INTERVAL)
end

local function pressKey(key)
    local elapsed = getElapsed()
    local index = session.index
    if session.force and elapsed < session.times[index] - session.travelMs then
        return -- no ring yet
    end
    updateWidgets(elapsed)
    send('press', { index = index, key = key, elapsedMs = elapsed })

    local way = getWay(index, elapsed)
    if key ~= session.keys:sub(index, index) or way < 100 - session.zone or way > 100 + session.lateZone then
        onMistake()
        return
    end

    if session.force then
        bar:getChildById('ring'):hide()
    else
        session.widgets[index]:hide()
    end
    showFlash(HIT_COLOR)
    if index == #session.times then
        waitForResult()
        return
    end
    session.index = index + 1
    if session.force then
        updateCounter()
    end
    flashEvent = scheduleEvent(hideFlash, HIT_FLASH_MS)
end

local function isStartValid(data)
    local pattern = data.mode == 'force' and '^F+$' or '^[WSAD]+$'
    if type(data.keys) ~= 'string' or not data.keys:match(pattern) or #data.keys > MAX_KEYS or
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
    local force = data.mode == 'force'
    bar = g_ui.loadUI(force and 'lockforcing' or 'lockpicking', modules.game_interface.getMapPanel())
    if not bar then
        g_logger.error('[Lockpicking] The minigame could not be created.')
        return
    end

    session = {
        id = data.sessionId,
        force = force,
        keys = data.keys,
        times = data.times,
        travelMs = data.travelMs,
        zone = data.zone,
        lateZone = force and 0 or data.zone, -- a ring cannot shrink any further
        index = 1,
        widgets = {},
        startedAt = g_clock.millis()
    }
    if force then
        local size = 2 * math.floor(RING_RADIUS * session.zone / 100 + 0.5)
        bar:getChildById('ball'):setSize({ width = size, height = size })
        updateCounter()
    else
        bar:getChildById('zone'):setWidth(math.floor(2 * TRACK_RADIUS * session.zone / 100 + 0.5))
        for index = 1, #session.keys do
            local widget = g_ui.createWidget('LockpickingKey', bar)
            widget:setText(session.keys:sub(index, index))
            session.widgets[index] = widget
        end
    end
    player:attachWidget(bar)
    lockInput(force and FORCE_KEYS or PICK_KEYS)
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
    if lockedKeys and (keyboardModifiers == KeyboardNoModifier or keyboardModifiers == KeyboardShiftModifier) then
        return lockedKeys[keyCode]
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
    if lockedKeys then
        lockedKeys = nil
        setChatEditable(true)
    end
end
