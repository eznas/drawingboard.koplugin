-- 描边填优化测试:1) 大面积闭合路径提速与等效性 2) 快照快路 vs 全量重绘像素完全一致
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
local time = require("ui/time")
local UIManager = require("ui/uimanager")
UIManager.setDirty = function() end
UIManager.scheduleIn = function() end
UIManager.unschedule = function() end
local shapes = require("drawingpad.shapes")
local strokes = require("drawingpad.strokes")
local DrawingCanvas = require("drawingpad.drawing_canvas")

-- 1. AET benchmark on complex closed paths (1200 vertices) vs old brute-force
local function refScanArea(pts)
    local spans = {}
    local cast = shapes.unpackPoints(shapes.packPoints(pts))
    local n = #cast / 2
    local y_min, y_max = math.huge, -math.huge
    for i = 1, n do local y = cast[2*i]; if y < y_min then y_min = y end; if y > y_max then y_max = y end end
    local area = 0
    for y = math.floor(y_min), math.ceil(y_max) do
        local xs = {}
        for i = 1, n do
            local j = (i % n) + 1
            local ax, ay = cast[2*i-1], cast[2*i]
            local bx, by = cast[2*j-1], cast[2*j]
            if (ay <= y and by > y) or (by <= y and ay > y) then
                xs[#xs + 1] = ax + (y - ay) * (bx - ax) / (by - ay)
            end
        end
        table.sort(xs)
        local i = 1
        while i < #xs do
            local x0, x1 = math.ceil(xs[i] - 0.5), math.floor(xs[i + 1] + 0.5)
            if x1 >= x0 then area = area + (x1 - x0 + 1) end
            i = i + 2
        end
    end
    return area
end

local big = {}
for i = 1, 1200 do
    local a = 2 * math.pi * i / 1200
    local r = 120 + 40 * math.sin(a * 9)
    big[#big + 1] = 250 + math.cos(a) * r
    big[#big + 1] = 300 + math.sin(a) * r
end
-- JIT 预热后再计时
refScanArea(big)
strokes._polygonFillSpans({}, big)
local t0 = time.now()
local area_ref = refScanArea(big)
local t_old = time.to_ms(time.now() - t0)
local t1 = time.now()
local spans_new = strokes._polygonFillSpans({}, big)
local area_new = 0
for _, sp in ipairs(spans_new) do area_new = area_new + (sp[3] - sp[2] + 1) end
local t_new = time.to_ms(time.now() - t1)
assert(math.abs(area_new - area_ref) / area_ref < 0.002, string.format("fill area changed too much: ref=%d new=%d", area_ref, area_new))
assert(t_new <= t_old, "AET slower: " .. t_new .. " vs " .. t_old)
print(string.format("PASS scanline AET: 1200-vertex path area %d vs %d (diff <0.2%%), time %.1fms -> %.1fms", area_ref, area_new, t_old, t_new))

-- 2. Snapshot fast-path pixel identity with full redraw
local function drawScene(c, n)
    c:_setTool("brush")
    c.width = 10
    c.gray = 0.6
    for i = 1, n do
        local y = 40 + (i * 19) % 600
        local x0 = 30 + (i % 5) * 20
        c:onPan(nil, { pos = { x = x0, y = y }, start_pos = { x = x0, y = y } })
        for k = 1, 15 do
            c:onPan(nil, { pos = { x = x0 + k * 14, y = y + math.sin(k) * 10 }, start_pos = { x = x0, y = y } })
        end
        c:onPanRelease(nil, { pos = { x = x0 + 210, y = y + 8 } })
    end
end
local function drawLoop(c)
    c:_setTool("fill")
    c.fill_mode = "path"
    c.gray = 0.8
    local ox, oy = 160, 300
    c:onPan(nil, { pos = { x = ox + 100, y = oy }, start_pos = { x = ox + 100, y = oy } })
    for k = 1, 32 do
        local a = 2 * math.pi * k / 32
        c:onPan(nil, { pos = { x = math.floor(ox + math.cos(a) * 100), y = math.floor(oy + math.sin(a) * 80) },
            start_pos = { x = ox + 100, y = oy } })
    end
    c:onPanRelease(nil, { pos = { x = ox + 100, y = oy } })
end

local c1 = DrawingCanvas:new{ on_close = function() end }
drawScene(c1, 80)
drawLoop(c1)

local c2 = DrawingCanvas:new{ on_close = function() end }
c2._takeFillSnap = function() end
drawScene(c2, 80)
drawLoop(c2)

local diff_px = 0
for y = 100, 480 do
    for x = 40, 280 do
        if c1.canvas_bb:getPixel(x, y).a ~= c2.canvas_bb:getPixel(x, y).a then
            diff_px = diff_px + 1
        end
    end
end
assert(diff_px == 0, "fast-path canvas differs from full redraw by " .. diff_px .. " pixels")
print("PASS snapshot fast-path is pixel-identical to full redraw (" .. diff_px .. " diff pixels)")
