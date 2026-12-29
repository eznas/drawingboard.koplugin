-- 219 取证场景回归:start_pos 每帧漂移但轨迹连续时,必须画成一条连续线而非碎点线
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
local shapes = require("drawingpad.shapes")
local DrawingCanvas = require("drawingpad.drawing_canvas")

local c = DrawingCanvas:new{ on_close = function() end }
c:_setTool("brush"); c.width = 24; c.gray = 0.5
c:onPan(nil, { pos = { x = 526, y = 1144 }, start_pos = { x = 526, y = 1144 } })
-- simulate exact pattern from dp_flow.log: pos steps of 5~30px, start_pos changing every frame
local x, y = 120, 600
for i = 1, 120 do
    x = x + 12
    y = y - 4
    c:onPan(nil, { pos = { x = x, y = y }, start_pos = { x = x - 8, y = y + 3 } })
end
c:onPanRelease(nil, { pos = { x = x, y = y } })
assert(#c.elements == 1, "expected 1 single continuous stroke, got " .. #c.elements)
local p = shapes.unpackPoints(c.elements[1].points)
print("PTS_START_END", p[1], p[2], p[#p-1], p[#p], "expect", x, y)
assert(math.abs(p[#p-1] - x) <= 1 and math.abs(p[#p] - y) <= 1, "end preserved")
print("PASS start_pos per-frame drift with continuous motion yields ONE stroke (" .. #p/2 .. " points, 0 breaks)")
