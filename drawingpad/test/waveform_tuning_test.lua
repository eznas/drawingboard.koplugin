-- 设备端验证:画板打开期间 waveform_partial = AUTO(257),关闭后还原
local __t_src = debug.getinfo(1, "S").source
local __t_dir = __t_src:match("^@(.*)[/\\][^/\\]*$") or "."
local __t_plugin = __t_dir:match("^(.*)[/\\]drawingpad[/\\]test$") or __t_dir
package.path = __t_plugin .. "/?.lua;" .. package.path
require("setupkoenv")
G_defaults = require("luadefaults"):open()
local DataStorage = require("datastorage")
G_reader_settings = require("luasettings"):open(DataStorage:getDataDir() .. "/settings.reader.lua")
local Device = require("device")
local CanvasContext = require("document/canvascontext")
CanvasContext:init(Device)
local Screen = Device.screen
local DrawingCanvas = require("drawingpad.drawing_canvas")

local fails = {}
local wf0 = Screen.waveform_partial
if wf0 == nil then
    print("WARN: waveform_partial is nil on this device")
end
local c = DrawingCanvas:new{ on_close = function() end }
if not c.canvas_bb then c:_recreateCanvas() end
print(string.format("WF before=%s during=%s (AUTO=257)", tostring(wf0), tostring(Screen.waveform_partial)))
if Screen.waveform_partial ~= 257 and wf0 ~= nil then fails[#fails + 1] = "打开期间不是 AUTO" end
c:onCloseWidget()
print("WF after close=" .. tostring(Screen.waveform_partial))
if Screen.waveform_partial ~= wf0 then fails[#fails + 1] = "关闭后未还原" end
if #fails > 0 then
    for _, f in ipairs(fails) do print("FAIL: " .. f) end
    os.exit(1)
end
print("PASS: waveform AUTO apply/restore")
os.exit(0)
