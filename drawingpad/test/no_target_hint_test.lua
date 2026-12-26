--[[--
无目标提示回归(开发树与 Kindle 真机都能跑):
撤销/重做/清空/输出 在没有可执行目标时弹 Toast(原来静默 return,像按键失灵);有目标时不提示。
输出 = 整幅画布(各可见层合成):当前层空但别的可见层有内容 → 可输出;只有隐藏层有内容 → 提示。
同一条提示还在屏上时不叠加(连点撤销到头只留一个)。
    模拟器: cd koreader-emulator-.../koreader && ./luajit plugins/drawingboard.koplugin/drawingpad/test/no_target_hint_test.lua
    真机:   cd /mnt/us/koreader && ./luajit plugins/drawingboard.koplugin/drawingpad/test/no_target_hint_test.lua
--]]

local __t_src = debug.getinfo(1, "S").source
local __t_dir = __t_src:match("^@(.*)[/\\][^/\\]*$") or "."
local __t_plugin = __t_dir:match("^(.*)[/\\]drawingpad[/\\]test$") or __t_dir
if not package.path:find(__t_plugin, 1, true) then
    package.path = __t_plugin .. "/?.lua;" .. package.path
end

require("setupkoenv")

G_defaults = require("luadefaults"):open()
local DataStorage = require("datastorage")
G_reader_settings = require("luasettings"):open(DataStorage:getDataDir() .. "/settings.reader.lua")
local Device = require("device")
local CanvasContext = require("document/canvascontext")
CanvasContext:init(Device)

local UIManager = require("ui/uimanager")
local components = require("drawingpad.components")
local DrawingCanvas = require("drawingpad.drawing_canvas")

local fails = {}
local function check(cond, msg)
    if not cond then
        fails[#fails + 1] = msg
    end
end
-- menu_lang = "zh":断言中文提示文案,与系统语言无关
local function newCanvas()
    local c = DrawingCanvas:new{ on_close = function() end, menu_lang = "zh" }
    if not c.canvas_bb then
        c:_recreateCanvas()
    end
    return c
end
-- 画一笔(带中间点,防退化成墨点)
local function stroke(c, x0, y)
    c:_setTool("brush")
    c:onPan(nil, { pos = { x = x0, y = y }, start_pos = { x = x0, y = y } })
    c:onPan(nil, { pos = { x = x0 + 60, y = y }, start_pos = { x = x0, y = y } })
    c:onPanRelease(nil, { pos = { x = x0 + 120, y = y } })
end

-- 记录 Toast 与弹出的对话框(stub:不真的弹)
local toasts, shown = {}, {}
local real_toast, real_show = components.showToast, UIManager.show
components.showToast = function(text)
    toasts[#toasts + 1] = text
end
UIManager.show = function(_, w)
    shown[#shown + 1] = w
end
local function reset()
    toasts, shown = {}, {}
end
-- 有内容时点"输出":InputDialog 在个别 headless 环境可能构造不了,包 pcall;
-- 提示与否在构造对话框之前就已决定,不受影响
local function export(c)
    return pcall(c._save, c)
end

-- 1. 空画板:四个动作都只提示,不开对话框
do
    local c = newCanvas()
    reset()
    c:_undo()
    c:_redo()
    c:_clearAll()
    export(c)
    check(#toasts == 4, "empty canvas: 4 hints, got " .. #toasts)
    check(toasts[1] == "没有可撤销的操作", "undo hint: " .. tostring(toasts[1]))
    check(toasts[2] == "没有可重做的操作", "redo hint: " .. tostring(toasts[2]))
    check(toasts[3] == "当前图层已是空的", "clear hint: " .. tostring(toasts[3]))
    check(toasts[4] == "画板是空的,没有内容可输出。", "export hint: " .. tostring(toasts[4]))
    check(#shown == 0, "empty canvas: no dialog opened, got " .. #shown)
    c:onCloseWidget()
end

-- 2. 有目标:不提示;到头后再点才提示一次
do
    local c = newCanvas()
    stroke(c, 100, 300)
    reset()
    c:_undo()
    check(#toasts == 0 and #c.elements == 0, "undo with history: no hint, element removed")
    c:_redo()
    check(#toasts == 0 and #c.elements == 1, "redo with history: no hint, element restored")
    reset()
    c:_clearAll()
    check(#toasts == 0 and #shown == 1 and type(shown[1].ok_callback) == "function",
        "clear with content: confirm box, no hint (dialogs=" .. #shown .. ")")
    reset()
    local ok = export(c)
    check(#toasts == 0, "export with content: no hint")
    if ok then
        -- shown[1] = 输入对话框,后面可能还跟着虚拟键盘(onShowKeyboard)
        check(#shown >= 1 and type(shown[1].getInputText) == "function",
            "export with content: save dialog opened, got " .. #shown)
    else
        print("WARN export with content: InputDialog not constructible here, dialog check skipped")
    end
    reset()
    c:_undo()
    c:_undo()
    check(#toasts == 1 and toasts[1] == "没有可撤销的操作", "undo past the end: one hint, got " .. #toasts)
    reset()
    c:_redo()
    c:_redo()
    check(#toasts == 1 and toasts[1] == "没有可重做的操作", "redo past the end: one hint, got " .. #toasts)
    c:onCloseWidget()
end

-- 3. 输出的目标 = 可见图层的内容(输出的是整幅画布)
do
    local c = newCanvas()
    stroke(c, 100, 300) -- 落在默认层 3
    c:_switchLayer(5) -- 当前层空
    reset()
    local ok = export(c)
    check(#toasts == 0, "export: current layer empty but another visible layer has content -> no hint")
    if ok then
        check(#shown >= 1 and type(shown[1].getInputText) == "function",
            "export: dialog opened for content on another visible layer, got " .. #shown)
    end
    c.layer_visible[3] = false -- 唯一有内容的层被隐藏:画布上没有可见内容
    reset()
    export(c)
    check(#toasts == 1 and #shown == 0 and toasts[1] == "画板是空的,没有内容可输出。",
        "export: only hidden content -> hint, got " .. #toasts)
    c:onCloseWidget()
end

-- 4. 同一条提示在屏上时不叠加(真实 showToast + 真实窗口栈)
do
    components.showToast = real_toast
    UIManager.show = real_show
    local base = #UIManager._window_stack
    local c = newCanvas()
    c:_undo()
    c:_undo()
    c:_undo()
    check(#UIManager._window_stack == base + 1,
        "3x dead undo leaves one toast, got " .. (#UIManager._window_stack - base))
    local t = components._toast
    check(t ~= nil and t.text == "没有可撤销的操作", "toast widget keeps its text")
    UIManager:close(t)
    check(not UIManager:isWidgetShown(t), "toast closes")
    c:_undo()
    check(components._toast ~= t and UIManager:isWidgetShown(components._toast),
        "toast shows again after the previous one closed")
    UIManager:close(components._toast)
    -- 常驻提示(不传 timeout)同样不叠加
    components.showToast("没有可撤销的操作")
    components.showToast("没有可撤销的操作")
    check(#UIManager._window_stack == base + 1,
        "persistent toast: same text not stacked, got " .. (#UIManager._window_stack - base))
    UIManager:close(components._toast)
    check(#UIManager._window_stack == base, "window stack restored")
    c:onCloseWidget()
end

if #fails > 0 then
    for _, f in ipairs(fails) do
        print("FAIL " .. f)
    end
    os.exit(1)
end
print("PASS: no_target_hint_test (undo/redo/clear/export hint only when no target, export = visible layers, no toast stacking)")
