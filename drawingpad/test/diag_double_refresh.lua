-- 诊断:模拟一条笔画,记录每次 setDirty 的区域,看同一条轨迹是否被刷新两次
local __t_src = debug.getinfo(1, "S").source
local __t_dir = __t_src:match("^@(.*)[/\\][^/\\]*$") or "."
local __t_plugin = __t_dir:match("^(.*)[/\\]drawingpad[/\\]test$") or __t_dir
if not package.path:find(__t_plugin, 1, true) then package.path = __t_plugin .. "/?.lua;" .. package.path end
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
canvas.gray = 0.25
canvas.gray_random = false
canvas.width = 4

local calls = {}
local real_setDirty = UIManager.setDirty
UIManager.setDirty = function(uim, w, mode, region, dither)
    if w == canvas and region then
        calls[#calls + 1] = { mode = mode, x = region.x, y = region.y, w = region.w, h = region.h }
    end
    return real_setDirty(uim, w, mode, region, dither)
end

-- 模拟一条水平笔画:从 (300,300) 到 (500,300),每 6px 一个 pan 事件;
-- 每 5 个事件手动触发一次节流回调(模拟 60ms 定时器)
canvas:onPan(nil, { pos = { x = 300, y = 300 }, start_pos = { x = 300, y = 300 } })
for i = 1, 30 do
    canvas:onPan(nil, { pos = { x = 300 + i * 6, y = 300 }, start_pos = { x = 300, y = 300 } })
    if i % 5 == 0 then
        canvas:_flushStrokeRepaint()
    end
end
canvas:onPanRelease(nil, { pos = { x = 480, y = 300 } })

print("setDirty calls:", #calls)
for i, c in ipairs(calls) do
    print(string.format("  #%d mode=%s region=(%d,%d %dx%d)", i, c.mode, c.x, c.y, c.w, c.h))
end
-- 检查某个轨迹点被多少个刷新区域覆盖(超过 1 = 重复刷新)
local function cover(px, py)
    local n = 0
    for _, c in ipairs(calls) do
        if px >= c.x and px <= c.x + c.w and py >= c.y and py <= c.y + c.h then
            n = n + 1
        end
    end
    return n
end
for _, px in ipairs({ 330, 360, 390, 420, 450 }) do
    print(string.format("point (%d,300) covered by %d refreshes", px, cover(px, 300)))
end
