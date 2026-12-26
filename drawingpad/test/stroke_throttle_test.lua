-- 笔画节流前沿触发回归:距上次刷新 ≥ 窗口 → 立即刷(不排定时器);
-- 窗口内 → 排尾沿定时器(速率上限不变)。修"波形阻塞结束后还要再等一个窗口"。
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
local time = require("ui/time")
local const = require("drawingpad.const")
local DrawingCanvas = require("drawingpad.drawing_canvas")

local canvas = DrawingCanvas:new{ on_close = function() end }
if not canvas.canvas_bb then canvas:_recreateCanvas() end
canvas:_setTool("brush")
canvas.width = 4

local flushes, scheduled = 0, 0
local real_setDirty = UIManager.setDirty
UIManager.setDirty = function(uim, w, mode, region, dither)
    if w == canvas and mode == "[partial]" then flushes = flushes + 1 end
    return real_setDirty(uim, w, mode, region, dither)
end
local real_scheduleIn = UIManager.scheduleIn
UIManager.scheduleIn = function(uim, when, fn)
    scheduled = scheduled + 1
    return real_scheduleIn(uim, when, fn)
end
UIManager.unschedule = function() end

local fails = {}
local function pan(x, y)
    canvas:onPan(nil, { pos = { x = x, y = y }, start_pos = { x = 10, y = 300 } })
end

-- 连续快速移动:同一窗口内只允许 1 次前沿刷 + 1 个尾沿定时器
pan(10, 300); pan(60, 300)
local f0, s0 = flushes, scheduled
for i = 1, 30 do pan(60 + i * 3, 300 + i) end
if flushes - f0 > 1 or scheduled - s0 ~= 1 then
    fails[#fails+1] = string.format("窗口内应只排 1 个定时器(前沿刷≤1):flush+%d sched+%d",
        flushes - f0, scheduled - s0)
end

-- 模拟波形阻塞:上次刷新距今已超窗口 → 下一个点立即刷,不排新定时器
canvas:_flushStrokeRepaint()
flushes, scheduled = 0, 0
local now = time.now()
local real_now = time.now
time.now = function() return now + time.s(const.STROKE_REFRESH_INTERVAL + 0.2) end
local ok, err = pcall(pan, 400, 300)
time.now = real_now
if not ok then fails[#fails+1] = "超窗口 extend 报错: " .. tostring(err) end
if flushes ~= 1 or scheduled ~= 0 then
    fails[#fails+1] = string.format("超窗口应立即刷且不排定时器:flush=%d sched=%d", flushes, scheduled)
end

canvas:onPanRelease(nil, { pos = { x = 400, y = 300 } })
if #canvas.layers[canvas.active_layer] ~= 1 then
    fails[#fails+1] = "笔画未提交"
end

if #fails > 0 then
    for _, f in ipairs(fails) do print("FAIL: " .. f) end
    print("FAIL: stroke_throttle_test")
    os.exit(1)
end
print("PASS: stroke_throttle_test (leading-edge flush)")
os.exit(0)
