-- 回归:画线中途停顿触发 hold/hold_pan 时不断流(219 真机问题)
local __t_src = debug.getinfo(1, "S").source
local __t_dir = __t_src:match("^@(.*)[/\\][^/\\]*$") or "."
local __t_plugin = __t_dir:match("^(.*)[/\\]drawingpad[/\\]test$") or __t_dir
package.path = __t_plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
local DataStorage = require("datastorage")
G_reader_settings = require("luasettings"):open(DataStorage:getDataDir() .. "/settings.reader.lua")
local Device = require("device")
require("document/canvascontext"):init(Device)
local DrawingCanvas = require("drawingpad.drawing_canvas")
local shapes = require("drawingpad.shapes")

local c = DrawingCanvas:new{ on_close = function() end }
c:_setTool("brush")
c.width = 8
c.gray = 1

-- 1) pan 正常画几段
c:onPan(nil, { pos = { x = 100, y = 200 }, start_pos = { x = 100, y = 200 } })
c:onPan(nil, { pos = { x = 150, y = 210 }, start_pos = { x = 100, y = 200 } })
c:onPan(nil, { pos = { x = 200, y = 220 }, start_pos = { x = 100, y = 200 } })
assert(c._stroke, "stroke started")

-- 2) 中途停顿:gesturedetector 从 panState 转 holdState 发 hold
c:onHold(nil, { pos = { x = 200, y = 220 } })
assert(c._stroke ~= nil, "onHold must NOT finish an in-progress stroke")
assert(#c.elements == 0, "no premature commit on hold")

-- 3) 停顿后手指继续移动:KOReader 在 holdState 只发 hold_pan(带 start_pos 和 pos)
for _, p in ipairs({ { 250, 230 }, { 300, 240 }, { 350, 250 }, { 400, 260 } }) do
    c:onHoldPan(nil, { pos = { x = p[1], y = p[2] }, start_pos = { x = 100, y = 200 } })
end
assert(c._stroke ~= nil and #c.elements == 0, "hold_pan continues the same stroke")

-- 4) 抬笔 hold_release → onPanRelease
c:onHoldRelease(nil, { pos = { x = 420, y = 265 } })
assert(#c.elements == 1, "exactly one stroke committed, got " .. #c.elements)
local el = c.elements[1]
local pts = shapes.unpackPoints(el.points)
assert(pts[#pts - 1] == 420 and pts[#pts] == 265, string.format("last point = (%d,%d), expected (420,265)", pts[#pts - 1], pts[#pts]))
-- 中间停顿后移动段(300,240)确实包含在轨迹里(不是断掉的只有开头一小段)
local found_mid = false
for i = 1, #pts - 1, 2 do
    if math.abs(pts[i] - 300) <= 2 and math.abs(pts[i + 1] - 240) <= 2 then found_mid = true end
end
assert(found_mid, "mid-stroke hold_pan points preserved")
print("PASS hold/hold_pan pause does not break stroke (single continuous stroke, " .. (#pts / 2) .. " points)")
