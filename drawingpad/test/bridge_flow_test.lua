-- 回归:双指误触打断 / start_pos 改变时不出现视觉断流,主指继续移动自动桥接续画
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

-- 1. two-finger interrupts -> next single-finger pan bridges from break point
local c = DrawingCanvas:new{ on_close = function() end }
c:_setTool("brush"); c.width = 8; c.gray = 1
c:onPan(nil, { pos = { x = 100, y = 200 }, start_pos = { x = 100, y = 200 } })
c:onPan(nil, { pos = { x = 150, y = 210 }, start_pos = { x = 100, y = 200 } })
c:onPan(nil, { pos = { x = 200, y = 220 }, start_pos = { x = 100, y = 200 } })
c:onTwoFingerPan(nil, { pos = { x = 200, y = 220 } })
assert(c._stroke == nil, "stroke closed on two-finger contract")
c:onPan(nil, { pos = { x = 230, y = 225 }, start_pos = { x = 200, y = 220 } })
c:onPan(nil, { pos = { x = 270, y = 230 }, start_pos = { x = 200, y = 220 } })
c:onPanRelease(nil, { pos = { x = 300, y = 235 } })
assert(#c.elements == 2, "two segments committed, got " .. #c.elements)
local p2 = shapes.unpackPoints(c.elements[2].points)
local p1 = shapes.unpackPoints(c.elements[1].points)
assert(p2[1] == p1[#p1-1] and p2[2] == p1[#p1],
    string.format("bridge starts at last break point (%d,%d) vs (%d,%d)", p2[1], p2[2], p1[#p1-1], p1[#p1]))
assert(p2[#p2-1] == 300 and p2[#p2] == 235, "reaches final release point")
print("PASS two-finger interruption auto-bridges from break point (" .. #p2/2 .. " pts)")

-- 2. start_pos drift mid-stroke while finger still down -> continues without losing tail
local c2 = DrawingCanvas:new{ on_close = function() end }
c2:_setTool("brush"); c2.width = 8; c2.gray = 1
c2:onPan(nil, { pos = { x = 100, y = 400 }, start_pos = { x = 100, y = 400 } })
c2:onPan(nil, { pos = { x = 150, y = 410 }, start_pos = { x = 100, y = 400 } })
c2:onPan(nil, { pos = { x = 200, y = 420 }, start_pos = { x = 110, y = 402 } })
c2:onPan(nil, { pos = { x = 250, y = 430 }, start_pos = { x = 110, y = 402 } })
c2:onPanRelease(nil, { pos = { x = 300, y = 440 } })
local total = 0
local last_end = nil
local chain_ok = true
for i, el in ipairs(c2.elements) do
    local p = shapes.unpackPoints(el.points)
    total = total + #p / 2
    if last_end and (p[1] ~= last_end[1] or p[2] ~= last_end[2]) then chain_ok = false end
    last_end = { p[#p-1], p[#p] }
end
assert(chain_ok and last_end[1] == 300 and last_end[2] == 440, "chain reaches release point with no gaps")
print("PASS start_pos drift mid-stroke continues seamlessly (" .. #c2.elements .. " linked segments, " .. total .. " pts)")
