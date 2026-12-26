--[[--
图层回归(开发树与 Kindle 真机都能跑):
    模拟器: cd koreader-emulator-.../koreader && ./luajit plugins/drawingboard.koplugin/drawingpad/test/layers_test.lua
    真机:   cd /mnt/us/koreader && ./luajit plugins/drawingboard.koplugin/drawingpad/test/layers_test.lua
覆盖:层数与默认层 / 切层与撤销隔离 / 面板条目顺序与文字 / 显隐掩码 / 工程往返 + 旧 3 层工程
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

local const = require("drawingpad.const")
local DrawingCanvas = require("drawingpad.drawing_canvas")

local fails = {}
local function check(cond, msg)
    if not cond then
        fails[#fails + 1] = msg
    end
end
-- menu_lang = "zh":面板/状态栏文字断言与设备语言无关
local function newCanvas()
    return DrawingCanvas:new{ on_close = function() end, menu_lang = "zh" }
end
-- 画一笔(带中间点,防退化成墨点)
local function stroke(canvas, x0, y)
    canvas:_setTool("brush")
    canvas:onPan(nil, { pos = { x = x0, y = y }, start_pos = { x = x0, y = y } })
    canvas:onPan(nil, { pos = { x = x0 + 60, y = y }, start_pos = { x = x0, y = y } })
    canvas:onPanRelease(nil, { pos = { x = x0 + 120, y = y } })
end

-- 1. 层数与默认层:5 层,默认图层3,各层数组等长,落笔进默认层
do
    local N = const.LAYER_COUNT
    local c = newCanvas()
    check(N == 5 and #c.layers == 5, "5 layers, got " .. tostring(#c.layers))
    check(#c.layers_undo == N and #c.layers_redo == N and #c.layer_visible == N and #c.layer_alpha == N,
        "per-layer arrays sized to " .. N)
    check(c.active_layer == 3 and c.elements == c.layers[3] and c.undo == c.layers_undo[3]
        and c.redo == c.layers_redo[3], "default layer 3 and references bound to it, got " .. tostring(c.active_layer))
    check(c:_statusText():find("图层3", 1, true) ~= nil, "status shows 图层3: " .. c:_statusText())
    stroke(c, 100, 300)
    check(#c.layers[3] == 1 and #c.layers[1] == 0 and #c.layers[2] == 0
        and #c.layers[4] == 0 and #c.layers[5] == 0,
        "stroke lands on default layer 3 (counts " .. #c.layers[1] .. #c.layers[2] .. #c.layers[3] .. #c.layers[4] .. #c.layers[5] .. ")")
    c:onCloseWidget()
end

-- 2. 切层:各层栈独立;越界层号回绕
do
    local c = newCanvas()
    stroke(c, 100, 300) -- 图层3
    c:_switchLayer(5)
    stroke(c, 100, 400) -- 图层5
    check(#c.layers[3] == 1 and #c.layers[5] == 1, "layer5 stroke, layer3 intact")
    c:_undo()
    check(#c.layers[5] == 0 and #c.layers[3] == 1, "undo only affects layer5")
    c:_redo()
    check(#c.layers[5] == 1, "redo on layer5")
    c:_switchLayer(6)
    check(c.active_layer == 1 and c.elements == c.layers[1], "out-of-range layer wraps, got " .. tostring(c.active_layer))
    c:onCloseWidget()
end

-- 3. 图层面板:自上而下 图层5…图层1、透明度;文字/底色/回调
do
    local c = newCanvas()
    local bt = c:_categoryBt("layer")
    c._panel_bt = bt -- _syncToolLabels 只刷当前面板(this)
    local order = {}
    for _, row in ipairs(bt.buttons) do
        for _, d in ipairs(row) do
            order[#order + 1] = d.id
        end
    end
    check(table.concat(order, ",") == "layer5_btn,layer4_btn,layer3_btn,layer2_btn,layer1_btn,layer_alpha_btn",
        "panel order: " .. table.concat(order, ","))
    check(#bt.buttons == 6, "one entry per row, 6 rows, got " .. tostring(#bt.buttons))
    check(bt.button_by_id["layer3_btn"].text == "●图层3(☐隐藏)",
        "current label: " .. tostring(bt.button_by_id["layer3_btn"].text))
    check(bt.button_by_id["layer1_btn"].text == "○图层1(☐隐藏)",
        "other label: " .. tostring(bt.button_by_id["layer1_btn"].text))
    check(bt.button_by_id["layer3_btn"][1].background ~= bt.button_by_id["layer5_btn"][1].background,
        "active entry background differs")
    bt.button_by_id["layer5_btn"].callback()
    check(c.active_layer == 5, "tap layer5 switches")
    bt.button_by_id["layer2_btn"].hold_callback()
    check(c.layer_visible[2] == false, "hold layer2 hides it")
    c:_syncToolLabels()
    check(bt.button_by_id["layer5_btn"].text == "●图层5(☐隐藏)"
        and bt.button_by_id["layer2_btn"].text == "○图层2(☑隐藏)",
        "labels sync after tap/hold: " .. tostring(bt.button_by_id["layer5_btn"].text) .. " / " .. tostring(bt.button_by_id["layer2_btn"].text))
    c:onCloseWidget()
end

-- 4. 显隐掩码(5 层全可见 = 31,隐藏图层3 = 27);隐藏层不导出
do
    local c = newCanvas()
    check(c:_visibleMask() == 31, "mask all visible = 31, got " .. tostring(c:_visibleMask()))
    stroke(c, 100, 300) -- 图层3
    c:_toggleLayerVisible()
    check(c.layer_visible[3] == false and c:_visibleMask() == 27,
        "hide layer3 -> mask 27, got " .. tostring(c:_visibleMask()))
    check(c:_contentBBox() == nil, "hidden layer content not exported")
    c:_toggleLayerVisible()
    check(c:_visibleMask() == 31 and c:_contentBBox() ~= nil, "shown again")
    c:onCloseWidget()
end

-- 5. 工程往返(隐藏=false 不能丢)+ 旧 3 层工程载入 5 层
do
    local path = "/tmp/dp_layers_test.drawing"
    os.remove(path)
    local c = newCanvas()
    stroke(c, 100, 300) -- 图层3
    c:_switchLayer(5)
    stroke(c, 100, 400) -- 图层5
    c.layer_visible[4] = false
    c.layer_alpha[2] = 0.5
    check(c:_doSaveProject(path), "save ok")
    local c2 = newCanvas()
    stroke(c2, 100, 500) -- 干扰内容,应被清掉
    c2:_loadProject(path)
    check(#c2.layers == 5 and #c2.layers[3] == 1 and #c2.layers[5] == 1 and #c2.layers[1] == 0,
        "5 layers restored")
    check(c2.active_layer == 5 and c2.elements == c2.layers[5], "active layer 5 restored")
    check(c2.layer_visible[4] == false and c2.layer_visible[1] == true and c2.layer_visible[5] == true,
        "visibility restored (false kept)")
    check(c2.layer_alpha[2] == 0.5 and c2.layer_alpha[3] == 1.0, "layer alpha restored")
    c2:onCloseWidget()
    c:onCloseWidget()
    -- 旧 3 层工程:多出的层留空,显隐/透明度缺值取默认
    local f = assert(io.open(path, "w"))
    f:write('return { version = 1, active_layer = 2, layer_visible = { true, false },\n'
        .. '  layer_alpha = { 0.5 }, layers = { {}, {}, {} } }\n')
    f:close()
    local c3 = newCanvas()
    c3:_loadProject(path)
    check(#c3.layers == 5 and c3.active_layer == 2 and c3.elements == c3.layers[2],
        "legacy 3-layer project loads into 5 layers")
    check(c3.layer_visible[2] == false and c3.layer_visible[4] == true and c3.layer_visible[5] == true,
        "legacy missing layers default to visible")
    check(c3.layer_alpha[1] == 0.5 and c3.layer_alpha[2] == 1.0 and c3.layer_alpha[5] == 1.0,
        "legacy missing alpha defaults to 1.0 (number, not true)")
    c3:onCloseWidget()
    os.remove(path)
end

if #fails > 0 then
    for _, f in ipairs(fails) do
        print("FAIL " .. f)
    end
    print("LAYERS_TEST_FAILED")
    os.exit(1)
end
print("PASS: layers_test (5 layers, default 3, names, panel order, masks, project roundtrip + legacy)")
