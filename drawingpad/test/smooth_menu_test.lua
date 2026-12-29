-- 186 波浪与菜单命中回归:5点滑动平均去手抖 + 保拐角 + 底栏按钮命中框覆盖整格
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
local const = require("drawingpad.const")

local function maxPerpDev(pts, x0, y0, x1, y1)
    local vx, vy = x1 - x0, y1 - y0
    local L = math.sqrt(vx * vx + vy * vy)
    local maxd = 0
    for i = 1, #pts / 2 do
        local d = math.abs((pts[2 * i - 1] - x0) * vy - (pts[2 * i] - y0) * vx) / L
        if d > maxd then maxd = d end
    end
    return maxd
end

-- 1. 手抖斜线
local c = DrawingCanvas:new{ on_close = function() end }
c:_setTool("brush")
c.width = 24
c.gray = 0.5
local ox, oy = 50, 520
local raw = {}
for i = 0, 30 do
    local s = i * 10
    local jitter = 8 * math.sin(i * 1.2) + 3 * math.sin(i * 2.3)
    raw[#raw + 1] = { x = ox + 0.78 * s - (-0.62) * jitter, y = oy - 0.62 * s + 0.78 * jitter }
end
c:onPan(nil, { pos = { x = raw[1].x, y = raw[1].y }, start_pos = { x = raw[1].x, y = raw[1].y } })
for i = 2, #raw do
    c:onPan(nil, { pos = { x = raw[i].x, y = raw[i].y }, start_pos = { x = raw[1].x, y = raw[1].y } })
end
c:onPanRelease(nil, { pos = { x = raw[#raw].x, y = raw[#raw].y } })
local shapes = require("drawingpad.shapes")
local out = shapes.unpackPoints(c.elements[1].points)
out = { out[13], out[14], out[25], out[26], out[37], out[38], out[49], out[50] }
local rf = {}
for _, p in ipairs(raw) do rf[#rf + 1] = p.x; rf[#rf + 1] = p.y end
local rf_mid = {}
for i = 7, #rf - 10 do rf_mid[#rf_mid+1] = rf[i] end
local raw_dev = maxPerpDev(rf_mid, ox, oy, raw[#raw].x, raw[#raw].y)
local out_dev = maxPerpDev(out, ox, oy, raw[#raw].x, raw[#raw].y)
assert(out_dev < raw_dev * 0.5, string.format("wave reduced: raw=%.1f out=%.1f", raw_dev, out_dev))
print(string.format("PASS wave smoothing: max perpendicular dev %.1f -> %.1f px", raw_dev, out_dev))

-- 2. L 型直角拐弯保持(水平腿偏差 < 1px)
local c2 = DrawingCanvas:new{ on_close = function() end }
c2:_setTool("brush")
c2.width = 12
c2.gray = 1
local lpts = { { 80, 500 }, { 130, 500 }, { 180, 500 }, { 230, 500 }, { 280, 500 }, { 330, 500 },
               { 330, 540 }, { 330, 580 }, { 330, 620 }, { 330, 660 } }
c2:onPan(nil, { pos = { x = 80, y = 500 }, start_pos = { x = 80, y = 500 } })
for i = 2, #lpts do
    c2:onPan(nil, { pos = { x = lpts[i].x, y = lpts[i].y }, start_pos = { x = 80, y = 500 } })
end
c2:onPanRelease(nil, { pos = { x = 330, y = 660 } })
local lout = shapes.unpackPoints(c2.elements[1].points)
assert(maxPerpDev(lout, 80, 500, 330, 500) < 1, "horizontal leg stays straight")
print("PASS L-corner stays sharp (horizontal leg dev < 1px)")

-- 3. 底栏按钮命中框覆盖整格宽
local screen_w = Device.screen:getWidth()
local cell_w = math.floor(screen_w / #const.TOOLBAR_ICONS)
for _, id in ipairs({ "cat_tool", "cat_prop", "cat_func", "cat_layer" }) do
    local btn = c._toolbar_btns and c._toolbar_btns[id]
    assert(btn and btn.dimen, "toolbar btn " .. id .. " exists")
    assert(btn.dimen.w >= cell_w - 1, string.format("%s hit width=%d cell_w=%d", id, btn.dimen.w, cell_w))
end
print("PASS toolbar button hit boxes cover full cell width (" .. cell_w .. "px)")
