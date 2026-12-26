-- 画笔实时刷新模式回归:实时阶段一律 "fast" 黑快刷(不靠灰度波形,快且不参与 partial 升级计数),
-- 收笔用 "partial" 清晰匀平并按真实灰度重画整笔修正。
-- 背景:实时段用 "partial" 每次走波形且攒够次数升级 full 闪刷 = 慢;收笔修正回真实灰度。
-- 自定位插件根(模拟器 /home/m/koreader 与真机 /mnt/us/koreader 都能跑)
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
local DrawingCanvas = require("drawingpad.drawing_canvas")

local canvas = DrawingCanvas:new{ on_close = function() end }
if not canvas.canvas_bb then canvas:_recreateCanvas() end
canvas:_setTool("brush")
canvas.width = 4

local calls = {}
local real_setDirty = UIManager.setDirty
UIManager.setDirty = function(uim, w, mode, region, dither)
    if w == canvas then
        calls[#calls + 1] = { mode = mode, has_region = region ~= nil }
    end
    return real_setDirty(uim, w, mode, region, dither)
end

-- 快起笔 + 连续画 + 收笔
canvas:onPan(nil, { pos = { x = 300, y = 300 }, start_pos = { x = 300, y = 300 } })
canvas:onPan(nil, { pos = { x = 340, y = 300 }, start_pos = { x = 300, y = 300 } })
for i = 1, 20 do
    canvas:onPan(nil, { pos = { x = 340 + i * 6, y = 300 }, start_pos = { x = 300, y = 300 } })
end
canvas:onPanRelease(nil, { pos = { x = 460, y = 300 } })

-- 实时描轨迹与收笔都用 ui(GC16_FAST)局刷:保真实灰度、无 fast 的 1-bit 割裂;
-- 每次刷新都必须带区域(无区域 = 整屏刷)
local live_modes, penup_mode = {}, nil
local no_region = 0
for i, c in ipairs(calls) do
    live_modes[c.mode] = (live_modes[c.mode] or 0) + 1
    if not c.has_region then
        no_region = no_region + 1
    end
end

io.write("刷新 mode: ")
for m, n in pairs(live_modes) do io.write(m, "=", n, "  ") end
io.write("\n无区域刷新次数: ", tostring(no_region), "\n")

local fails = {}
local n_ui = live_modes["[partial]"] or 0
local n_fast = live_modes["fast"] or 0
if n_ui == 0 then
    fails[#fails+1] = "没有 [partial](REAGL) 刷新"
end
if n_fast > 0 then
    fails[#fails+1] = "仍有 " .. n_fast .. " 次 fast(应全部为 ui)"
end
if no_region > 0 then
    fails[#fails+1] = "有 " .. no_region .. " 次无区域刷新(会整屏刷)"
end
-- 笔画元素记录真实灰度(实时即按真实灰度画)
local el = canvas.layers[canvas.active_layer][#canvas.layers[canvas.active_layer]]
if not el then
    fails[#fails+1] = "笔画未提交到当前层"
elseif el.gray ~= canvas.gray then
    fails[#fails+1] = "笔画灰度 " .. tostring(el.gray) .. " 应等于设定 " .. tostring(canvas.gray)
end

if #fails > 0 then
    for _, f in ipairs(fails) do print("FAIL " .. f) end
    os.exit(1)
end
print("PASS: all [partial](REAGL), all regional")
