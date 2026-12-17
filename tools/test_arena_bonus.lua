-- Run from GTClient: lua tools/test_arena_bonus.lua
local values, tooltips = {}, {}
function tr(value, ...) return select('#', ...) > 0 and string.format(value, ...) or value end
dofile('modules/game_skills/skills.lua')
function setSkillValue(id, value) values[id] = value end
function setSkillColor() end
function setSkillRowTooltip(id, value) tooltips[id] = value end
onBaseXpRateChange(nil, 200)
onStaminaMultiplierChange(nil, 15)
onFoodXpBoostChange(nil, 10)
onAlchemyXpBoostChange(nil, 20)
setArenaExperienceBonus(15)
assert(math.abs(tonumber(values.xpRate:match('[%d.]+')) - 414) < 0.001)
assert(tooltips.xpRate:find('Exchange Place Arena: +15%', 1, true))
setArenaExperienceBonus(0)
assert(tonumber(values.xpRate:match('[%d.]+')) == 360)

local received, reset
modules = {game_skills = {setArenaExperienceBonus = function(percent) received = percent end}}
local handler, callbacks
ProtocolGame = {registerExtendedJSONOpcode = function(opcode, callback)
    assert(opcode == 220) handler = callback
end}
function connect(_, events) callbacks = events end
g_game = {}
local hud = {hide = function() end, setText = function() end, setColor = function() end}
hud.campName, hud.campScore = hud, hud
hud.recursiveGetChildById = function() return hud end
g_ui = {loadUI = function() return hud end}
modules.game_interface = {getMapPanel = function() return {} end,
    StatsBar = {setArenaExperienceBonus = function(percent) reset = percent end}}
dofile('modules/game_pvparenahud/pvparenahud.lua')
init()
handler(nil, 220, {version = 1, action = 'experienceBonus', experiencePercent = 15})
assert(received == 15 and reset == 15)
for _, invalid in ipairs({-1, '15', math.huge, 0/0}) do
    handler(nil, 220, {version = 1, action = 'experienceBonus', experiencePercent = invalid})
    assert(received == 15, 'Invalid bonus must be ignored')
end
handler(nil, 220, {version = 1, action = 'experienceBonus', experiencePercent = 0})
assert(received == 0 and reset == 0)
handler(nil, 220, {version = 1, action = 'experienceBonus', experiencePercent = 15})
callbacks.onGameEnd()
assert(received == 0 and reset == 0, 'Logout must clear bonus')
callbacks.onGameStart()
assert(received == 0 and reset == 0, 'New session must start without stale bonus')

-- Verify the actual status icon helper on every bar and on the inventory panel.
Skill = {}
function tosize(value) return value end
function utf8ToCp1250(value) return value end
dofile('modules/game_interface/widgets/statsbar.lua')
local function panel()
    local content = {children = {}}
    content.getChildById = function(self, id) return self.children[id] end
    return content
end
local top, bottom, inventory = panel(), panel(), panel()
StatsBar.getAllStatsBarWithPosition = function() return {{icons = top}, {icons = bottom}} end
modules.game_inventory = {getIconsPanelOn = function() return inventory end}
local created = 0
g_ui.createWidget = function(style, content)
    assert(style == 'ConditionWidget')
    created = created + 1
    local icon = {}
    icon.setId = function(self, id) self.id = id content.children[id] = self end
    icon.setImageSource = function(self, source) self.source = source end
    icon.setTooltip = function(self, value) self.tooltip = value end
    icon.setImageSize = function() end
    icon.setMarginRight = function() end
    icon.setMarginLeft = function() end
    icon.setMarginTop = function() end
    icon.destroy = function(self) content.children[self.id] = nil end
    return icon
end
StatsBar.setArenaExperienceBonus(15)
StatsBar.setArenaExperienceBonus(15)
assert(created == 3, 'Repeated snapshots must not duplicate icons')
for _, content in ipairs({top, bottom, inventory}) do
    local icon = content:getChildById('condition_exchange_arena_exp')
    assert(icon and icon.tooltip:find('15%', 1, true) and icon.tooltip:find('Exchange Place Arena', 1, true))
    assert(icon.source == '/images/icons/icon_experience')
end
StatsBar.setArenaExperienceBonus(0)
for _, content in ipairs({top, bottom, inventory}) do
    assert(not content:getChildById('condition_exchange_arena_exp'))
end
print('Arena bonus: XP display, opcode validation and removal OK')
