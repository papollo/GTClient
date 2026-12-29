local NO_CHOICE = 0xff

local function measureRows(content, width)
    local height = 0
    for _, row in ipairs(content:getChildren()) do
        if row:getWidth() ~= width then
            row:setWidth(width)
            -- Rewrap now so the panel height is ready before the next layout pass.
            local text = row:getText()
            row:setText('', true)
            row:setText(text, true)
        end
        height = height + row:getHeight()
    end
    return height
end

local function resizePanel(panel, width, maxHeight)
    local content = panel:getChildById('content')
    local scrollbar = panel:getChildById('scrollbar')
    local paddingHeight = panel:getPaddingTop() + panel:getPaddingBottom()
    local contentWidth = width - panel:getPaddingLeft() - panel:getPaddingRight()
    local contentHeight = measureRows(content, math.max(1, contentWidth))
    local scroll = contentHeight + paddingHeight > maxHeight
    local scrollMargin = scroll and scrollbar:getWidth() + 4 or 0

    if scroll then
        contentHeight = measureRows(content, math.max(1, contentWidth - scrollMargin))
    end

    scrollbar:setVisible(scroll)
    content:setMarginRight(scrollMargin)
    panel:setSize({ width = width, height = math.max(1, math.min(maxHeight, contentHeight + paddingHeight)) })
    panel:setVisible(content:getChildCount() > 0)
end

function createNpcDialogue(id, title, message, buttons, enterButton, escapeButton, choices)
    local dialog = g_ui.loadUI('npcdialogue', modules.game_interface.getMapPanel())
    if not dialog then
        return nil
    end

    local speechPanel = dialog:getChildById('speechPanel')
    local speech = speechPanel:getChildById('content')
    local repliesPanel = dialog:getChildById('repliesPanel')
    local replies = repliesPanel:getChildById('content')

    if title ~= '' then
        g_ui.createWidget('NpcDialogueSpeaker', speech):setText(title)
    end
    if message ~= '' then
        g_ui.createWidget('NpcDialogueSpeech', speech):setText(message)
    end

    local function answer(buttonId, choiceId)
        g_game.answerModalDialog(id, buttonId, choiceId or NO_CHOICE)
        destroyDialog()
    end

    for _, choice in ipairs(choices) do
        local row = g_ui.createWidget('NpcDialogueChoice', replies)
        row.choiceId = choice[1]
        row:setText(choice[2])
        row.onClick = function()
            answer(enterButton, row.choiceId)
        end
    end

    for _, button in ipairs(buttons) do
        local buttonId = button[1]
        -- Choices already submit the server's Select action.
        if buttonId ~= enterButton or buttonId == escapeButton then
            local row = g_ui.createWidget('NpcDialogueChoice', replies)
            row:setText(button[2])
            row.onClick = function()
                answer(buttonId)
            end
        end
    end

    local function resize()
        local width = math.max(1, dialog:getWidth() - 24)
        local height = math.max(1, dialog:getHeight() - 24)
        resizePanel(speechPanel, math.max(1, math.min(620, math.floor(width * 0.9))), math.floor(height / 3))
        resizePanel(repliesPanel, math.min(780, width), math.floor(height / 2))
    end

    dialog.onGeometryChange = resize
    resize()
    local firstReply = replies:getFirstChild()
    if firstReply then
        replies:focusChild(firstReply)
    end

    dialog.onKeyPress = function(_, keyCode, modifiers, autoRepeatTicks)
        if modifiers ~= KeyboardNoModifier then
            return
        end

        if keyCode == KeyUp then
            replies:focusPreviousChild(KeyboardFocusReason)
        elseif keyCode == KeyDown then
            replies:focusNextChild(KeyboardFocusReason)
        elseif keyCode == KeyEnter and autoRepeatTicks == 0 then
            local row = replies:getFocusedChild()
            if row then
                row.onClick()
            end
        elseif keyCode == KeyEscape and autoRepeatTicks == 0 then
            local row = replies:getFocusedChild()
            answer(escapeButton, row and row.choiceId)
        end
    end
    dialog:grabKeyboard()
    return dialog
end
