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
local DrawingCanvas = require("drawingpad.drawing_canvas")
local canvas = DrawingCanvas:new{ on_close = function() end }
if not canvas.canvas_bb then canvas:_recreateCanvas() end
canvas:_setTool("brush")
canvas.gray = 0.25
canvas.gray_random = false
canvas.width = 4
canvas:onPan(nil, { pos = { x = 300, y = 300 }, start_pos = { x = 300, y = 300 } })
canvas:onPan(nil, { pos = { x = 340, y = 300 }, start_pos = { x = 300, y = 300 } })
for i = 1, 20 do
  canvas:onPan(nil, { pos = { x = 340 + i * 6, y = 300 }, start_pos = { x = 300, y = 300 } })
end
local function probe(label)
  local seen = {}
  for x = 300, 460 do
    for y = 296, 304 do
      local v = canvas.canvas_bb:getPixel(x, y).a
      seen[v] = (seen[v] or 0) + 1
    end
  end
  local parts = {}
  for v, n in pairs(seen) do parts[#parts+1] = string.format("%d x%d", v, n) end
  print(label, table.concat(parts, ", "))
end
probe("LIVE canvas pixel values:")
print("live stroke gray:", canvas._stroke and canvas._stroke.gray)
canvas:onPanRelease(nil, { pos = { x = 460, y = 300 } })
probe("AFTER PENUP canvas pixel values:")
