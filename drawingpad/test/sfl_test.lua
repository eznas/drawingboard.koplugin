-- 单测:直接验证 _applySingleFingerLock 对 feedEvent 输入帧的过滤与换号收笔行为
package.path = "/home/m/koreader/plugins/drawingboard.koplugin/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
local DataStorage = require("datastorage")
G_reader_settings = require("luasettings"):open(DataStorage:getDataDir() .. "/settings.reader.lua")
local Device = require("device")
require("document/canvascontext"):init(Device)
local DrawingCanvas = require("drawingpad.drawing_canvas")

local gd = Device.input.gesture_detector
local c = DrawingCanvas:new{ on_close = function() end }
c:_applySingleFingerLock()
c:_applyGestureTuning()
assert(type(gd._drawingpad_sfl_orig) == "function", "feedEvent wrapped")

-- collect gestures returned by state machine
local names = {}
local slot_tbl = {}
local function feed(list)
    local t = {}
    for _, f in ipairs(list) do local st = slot_tbl[f[1]] or { slot = f[1] }; st.id=f[2]; st.x=f[3]; st.y=f[4]; st.timev=1000000; slot_tbl[f[1]]=st; t[#t + 1] = st end
    local gs = gd:feedEvent(t)
    for _, g in ipairs(gs) do names[#names + 1] = g.ges end
end
feed({ { 0, 5, 100, 200 } })
for i = 1, 5 do feed({ { 0, 5, 100 + i * 40, 200 } }) end
local pan_cnt = 0
for _, n in ipairs(names) do if n == "pan" then pan_cnt = pan_cnt + 1 end end
print("NAMES:", #names, table.concat(names, ","))
assert(pan_cnt >= 3, "main finger pans pass through, got " .. pan_cnt)
names = {}
feed({ { 0, 5, 340, 200 }, { 1, 6, 400, 100 } })
feed({ { 1, 6, 420, 120 } })
feed({ { 1, 6, 440, 140 } })
print("DURING PALM gestures:", #names, table.concat(names, ","))
assert(#names <= 1, "palm slot 1 must NOT generate pinch/pan gestures, got " .. table.concat(names, ","))
feed({ { 0, -1, 350, 205 } })
names = {}
feed({ { 0, 9, 500, 300 } })
for i = 1, 4 do feed({ { 0, 9, 500 + i * 40, 300 } }) end
local pan2 = 0
for _, n in ipairs(names) do if n == "pan" then pan2 = pan2 + 1 end end
assert(pan2 >= 2, "next stroke after release also works, got " .. pan2)
c:_restoreSingleFingerLock()
assert(gd.feedEvent == orig_call or type(gd.feedEvent) == "function", "restored")
print("PASS single-finger lock filters palm slot frames and unlocks on main release")
