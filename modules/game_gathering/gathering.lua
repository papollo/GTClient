-- Timing bar of the gathering minigame. The protocol is described in the server file
-- data/lib/gothicTales/gathering_service.lua (extended opcode 226, domain: gathering).
local GATHERING_OPCODE = 226
local PROTOCOL_VERSION = 1
local FRAME_INTERVAL = 16
local RESULT_DISPLAY_MS = 600
local RESULT_TIMEOUT_MS = 3000
local KEY_RELEASE_INTERVAL = 50
local FLASH_WIDTH = 8 -- glow shown around the frame after a hit or a miss (images/glow.png)
local FRAME_WIDTH = 3 -- margin of the track inside the frame
local TRACK_BORDER = 1
local PERFECT_COLOR = '#ffd21f'
local MISS_COLOR = '#e8291c'
local FRAME_COLOR = '#d8ad62'
local ZONE_COLOR = '#3f9d3f'

local bar = nil
local session = nil
local frameEvent = nil
local closeEvent = nil
local roundEvent = nil
local unlockEvent = nil
local chatLocked = false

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

local function lockChat()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    chatLocked = true
    setChatEditable(false)
end

-- A held F repeats, so the chat and the hotkeys get the key back only after it is released.
local function unlockChat()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    if not chatLocked then
        return
    end
    if g_keyboard.isKeyPressed('F') then
        unlockEvent = scheduleEvent(unlockChat, KEY_RELEASE_INTERVAL)
        return
    end
    chatLocked = false
    setChatEditable(true)
end

local function destroyBar()
    cancelEvent(frameEvent)
    cancelEvent(closeEvent)
    cancelEvent(roundEvent)
    frameEvent = nil
    closeEvent = nil
    roundEvent = nil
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
    unlockChat()
end

local function getElapsed()
    return math.max(0, math.min(session.durationMs, g_clock.millis() - session.startedAt))
end

-- Taken from the bar, whose size is known before the first layout.
local function getTrackWidth()
    return bar:getWidth() - 2 * (FLASH_WIDTH + FRAME_WIDTH + TRACK_BORDER)
end

local function updateMarker(elapsed)
    local track = bar:recursiveGetChildById('track')
    local marker = track:getChildById('marker')
    local progress = (elapsed / session.durationMs) ^ 2
    local range = getTrackWidth() - marker:getWidth()
    marker:setMarginLeft(TRACK_BORDER + math.floor(range * progress + 0.5))
end

local function sendHit(elapsed)
    session.sent = true
    cancelEvent(frameEvent)
    frameEvent = nil
    updateMarker(elapsed)
    closeEvent = scheduleEvent(closeBar, RESULT_TIMEOUT_MS)

    local protocol = g_game.getProtocolGame()
    if protocol then
        protocol:sendExtendedJSONOpcode(GATHERING_OPCODE, {
            version = PROTOCOL_VERSION,
            action = 'hit',
            sessionId = session.id,
            round = session.round,
            elapsedMs = math.floor(elapsed)
        })
    end
end

local function onFrame()
    frameEvent = nil
    if not session or session.sent or not bar or bar:isDestroyed() then
        return
    end

    local elapsed = getElapsed()
    if elapsed >= session.durationMs then
        sendHit(session.durationMs)
        return
    end
    updateMarker(elapsed)
    frameEvent = scheduleEvent(onFrame, FRAME_INTERVAL)
end

local function isPercent(value)
    return type(value) == 'number' and value >= 0 and value <= 100
end

local function isRoundValid(data)
    return type(data.round) == 'number' and isPercent(data.zoneStart) and isPercent(data.zoneEnd) and
        data.zoneEnd > data.zoneStart
end

local function startRound(data)
    session.round = data.round
    session.startedAt = g_clock.millis()
    session.sent = false

    local zone = bar:recursiveGetChildById('zone')
    local width = getTrackWidth()
    local zoneLeft = math.floor(width * data.zoneStart / 100 + 0.5)
    zone:setMarginLeft(TRACK_BORDER + zoneLeft)
    zone:setWidth(math.floor(width * data.zoneEnd / 100 + 0.5) - zoneLeft)
    zone:setBackgroundColor(ZONE_COLOR)
    bar:getChildById('frame'):setBorderColor(FRAME_COLOR)
    bar:getChildById('flash'):hide()

    local counter = bar:getChildById('counter')
    counter:setText(session.round .. '/' .. session.rounds)
    counter:setVisible(session.rounds > 1)
    onFrame()
end

local function showColors(perfect)
    local color = perfect and PERFECT_COLOR or MISS_COLOR
    bar:getChildById('frame'):setBorderColor(color)
    local flash = bar:getChildById('flash')
    flash:setImageColor(color)
    flash:show()
    bar:recursiveGetChildById(perfect and 'zone' or 'marker'):setBackgroundColor(color)
end

-- The last round was hit: shows it until the next one starts.
local function queueRound(data)
    if not isRoundValid(data) or type(data.delayMs) ~= 'number' or not bar or bar:isDestroyed() then
        g_logger.warning('[Gathering] Ignoring an invalid round payload.')
        return
    end

    cancelEvent(closeEvent)
    cancelEvent(roundEvent)
    closeEvent = nil
    showColors(true)
    roundEvent = scheduleEvent(function()
        roundEvent = nil
        if session and bar and not bar:isDestroyed() then
            startRound(data)
        end
    end, data.delayMs)
end

local function startSession(data)
    if type(data.durationMs) ~= 'number' or data.durationMs <= 0 or type(data.rounds) ~= 'number' or
        not isRoundValid(data) then
        g_logger.warning('[Gathering] Ignoring an invalid start payload.')
        return
    end

    local player = g_game.getLocalPlayer()
    if not player then
        return
    end

    destroyBar()
    bar = g_ui.loadUI('gathering', modules.game_interface.getMapPanel())
    if not bar then
        g_logger.error('[Gathering] The timing bar could not be created.')
        return
    end

    session = {
        id = data.sessionId,
        durationMs = data.durationMs,
        rounds = data.rounds
    }
    player:attachWidget(bar)
    lockChat()
    startRound(data)
end

local function showResult(perfect)
    cancelEvent(frameEvent)
    cancelEvent(closeEvent)
    frameEvent = nil
    session = nil
    unlockChat()

    if not bar or bar:isDestroyed() then
        bar = nil
        return
    end
    showColors(perfect)
    closeEvent = scheduleEvent(closeBar, RESULT_DISPLAY_MS)
end

local function onExtendedOpcode(_, _, data)
    if type(data) ~= 'table' or data.version ~= PROTOCOL_VERSION or type(data.sessionId) ~= 'number' then
        g_logger.warning('[Gathering] Ignoring an invalid payload.')
        return
    end

    if data.action == 'start' then
        startSession(data)
    elseif session and data.sessionId == session.id then
        if data.action == 'round' then
            queueRound(data)
        elseif data.action == 'result' then
            showResult(data.perfect == true)
        elseif data.action == 'cancel' then
            closeBar()
        end
    end
end

local function isGatheringKey(keyCode, keyboardModifiers)
    return chatLocked and keyCode == KeyF and
        (keyboardModifiers == KeyboardNoModifier or keyboardModifiers == KeyboardShiftModifier)
end

-- Both handlers run before the hotkeys and stop the key from reaching them.
local keyEvents = {
    onKeyDown = function(_, keyCode, keyboardModifiers)
        if not isGatheringKey(keyCode, keyboardModifiers) then
            return false
        end
        if session and not session.sent then
            sendHit(getElapsed())
        end
        return true
    end,
    onKeyPress = function(_, keyCode, keyboardModifiers)
        return isGatheringKey(keyCode, keyboardModifiers)
    end
}

local gameEvents = {
    onGameStart = closeBar,
    onGameEnd = closeBar
}

function init()
    ProtocolGame.registerExtendedJSONOpcode(GATHERING_OPCODE, onExtendedOpcode)
    connect(g_game, gameEvents)
    connect(modules.game_interface.getRootPanel(), keyEvents, true)
    connect(rootWidget, keyEvents, true)
end

function terminate()
    disconnect(g_game, gameEvents)
    disconnect(modules.game_interface.getRootPanel(), keyEvents)
    disconnect(rootWidget, keyEvents)
    pcall(ProtocolGame.unregisterExtendedJSONOpcode, GATHERING_OPCODE)

    destroyBar()
    cancelEvent(unlockEvent)
    unlockEvent = nil
    if chatLocked then
        chatLocked = false
        setChatEditable(true)
    end
end
