--[[--
绘图板纯渲染原语(shapes)。

只依赖 BlitBuffer 的 paintRect/getWidth/getHeight,不依赖 UI,可独立 headless 测试。
画线 = 相邻点插值 + 逐点画笔触形状(见 shapes.tip),不依赖 BlitBuffer 是否有 drawLine。

元素结构(drawElement 分派用):
- freehand / eraser: { kind, points = {x1,y1,x2,y2,...}(扁平数组), width, tip? }
- line:            { kind, x0, y0, x1, y1, width, tip? }
- rect:            { kind, x0, y0, x1, y1, width, filled? }
- circle:          { kind, cx, cy, r, width, filled? }

filled = true 时实心(填充 + 描边);空心(默认)只描边。
颜色由调用方传入(对 BB8 画布即 Blitbuffer.gray(level) 的 Color8)。
tip(笔触形状,仅画笔/直线用):circle/square/triangle/triangle_inv/diamond/slash/backslash,
缺省/其他值 = circle,向后兼容。
--]]

local ffi = require("ffi")

local shapes = {}

-- ===== 点存储:提交后的元素 points 为一个大字串(每坐标 float32,8 字节/点) =====
-- 活跃笔画(进行中)仍用扁平 double 表 {x1,y1,...};提交时 packPoints 打包。
-- 字串不可变:克隆/撤销快照可共享引用零成本;变换需 unpack→改→重 pack。
-- float32(4 字节/坐标):负坐标安全;**保留小数**——int16 每次变换取整 ≤0.5px,
-- 在拉伸/旋转后的平滑边缘上累积成波浪锯齿(2026-11-01 真机复现),float32
-- 精度 ~1e-4px/次,累积可忽略;内存 8B/点,仍比扁平 double 表省 3×。
-- 历史:int16 版 .drawing(version≤2)由 _loadProject 转换(勿改回 int16/uint16)。
function shapes.packPoints(pts)
    local n2 = #pts
    local buf = ffi.new("float[?]", n2)
    for i = 1, n2 do
        buf[i-1] = pts[i] -- 保留小数,不取整
    end
    return ffi.string(buf, n2 * 4) -- n2 个坐标 = 4*n2 字节
end

function shapes.unpackPoints(s)
    local cast = ffi.cast("float*", s)
    local n2 = #s / 4 -- 字节数/4 = 坐标个数
    local out = {}
    for i = 1, n2 do
        out[i] = cast[i-1]
    end
    return out
end

-- points 访问辅助:返回 (cast, 顶点数)。接受字串(打包)或扁平 double 表(自动打包,
-- 兼容活跃笔画/测试直传),调用方对返回的 cast 只读。
function shapes.pointCast(points)
    if type(points) ~= "string" then
        points = shapes.packPoints(points)
    end
    return ffi.cast("float*", points), #points / 8
end

-- 打包字串的可变变换:拷入 float 缓冲 → fn(buf, nc) 原地改(nc=坐标个数)→ 重新打包。
-- 也接受扁平 double 表(自动打包,兼容测试/外部直传)。不要在 fn 里取整——
-- 保留小数才能避免逐次变换的量化漂移(波浪锯齿)。
function shapes.mutatePoints(s, fn)
    if type(s) ~= "string" then
        s = shapes.packPoints(s)
    end
    local nc = #s / 4
    local buf = ffi.new("float[?]", nc)
    ffi.copy(buf, s, nc * 4)
    fn(buf, nc)
    return ffi.string(buf, nc * 4)
end

-- 旧版 int16 打包(仅 .drawing version≤2 加载转换用):解包为扁平 double 表
function shapes.unpackPointsI16(s)
    local cast = ffi.cast("int16_t*", s)
    local n2 = #s / 2
    local out = {}
    for i = 1, n2 do
        out[i] = cast[i-1]
    end
    return out
end

-- 画一个 width 见方的点(裁剪到画布内,负坐标/越界安全)
function shapes.dot(bb, x, y, width, color)
    local half = math.floor(width / 2)
    local px = math.floor(x) - half
    local py = math.floor(y) - half
    local bw, bh = bb:getWidth(), bb:getHeight()
    if px + width <= 0 or py + width <= 0 or px >= bw or py >= bh then
        return -- 完全在画布外
    end
    local x0 = math.max(px, 0)
    local y0 = math.max(py, 0)
    local x1 = math.min(px + width, bw)
    local y1 = math.min(py + width, bh)
    bb:paintRect(x0, y0, x1 - x0, y1 - y0, color)
end

-- 圆头笔刷单元:半径 width/2 的实心圆(圆形笔触,粗线采样点,消除斜线/圆的锯齿)
function shapes.roundDot(bb, x, y, width, color)
    shapes.fillCircle(bb, x, y, math.max(0.5, width / 2), color)
end

-- 单位向量(v62i 实心多边形内缩用);零向量返回 {0,0}
local function norm2(dx, dy)
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1e-6 then
        return 0, 0
    end
    return dx / len, dy / len
end

-- 填充正三角(尖朝上)或倒三角(尖朝下):逐行扫描,半宽从顶点 0 线性到中心 w/2
local function fillTriangle(bb, cx, cy, w, color, inverted)
    w = math.max(2, w)
    local half = w / 2
    local y_top = cy - half
    local y0 = math.max(0, math.floor(y_top))
    local y1 = math.min(bb:getHeight() - 1, math.ceil(cy + half))
    for y = y0, y1 do
        local t = (y - y_top) / w
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        local halfw = inverted and (half * (1 - t)) or (half * t)
        local x0 = math.max(0, math.ceil(cx - halfw))
        local x1 = math.min(bb:getWidth() - 1, math.floor(cx + halfw))
        if x1 >= x0 then
            bb:paintRect(x0, y, x1 - x0 + 1, 1, color)
        end
    end
end

-- 填充菱形(旋转 45° 的正方形):逐行扫描,半宽从顶点 0 线性到中心 w/2 再收拢
local function fillDiamond(bb, cx, cy, w, color)
    local half = w / 2
    local y0 = math.max(0, math.floor(cy - half))
    local y1 = math.min(bb:getHeight() - 1, math.ceil(cy + half))
    for y = y0, y1 do
        local halfw = half - math.abs(y - cy)
        if halfw >= 0 then
            local x0 = math.max(0, math.ceil(cx - halfw))
            local x1 = math.min(bb:getWidth() - 1, math.floor(cx + halfw))
            if x1 >= x0 then
                bb:paintRect(x0, y, x1 - x0 + 1, 1, color)
            end
        end
    end
end

-- 斜线笔触:45° 粗线段(反斜线镜像);斜线与反斜线用细一号的圆头粗线
local function fillSlash(bb, cx, cy, w, color, backslash)
    local off = w / 2
    local t = math.max(2, math.floor(w / 3))
    if backslash then
        shapes.thickLine(bb, cx - off, cy - off, cx + off, cy + off, t, color)
    else
        shapes.thickLine(bb, cx - off, cy + off, cx + off, cy - off, t, color)
    end
end

-- 笔触形状分派:在 (x,y) 处画一个宽为 width 的笔触(全部裁剪到画布内)
function shapes.tip(bb, x, y, width, color, tip)
    if tip == "square" then
        shapes.dot(bb, x, y, width, color)
    elseif tip == "triangle" then
        fillTriangle(bb, x, y, width, color, false)
    elseif tip == "triangle_inv" then
        fillTriangle(bb, x, y, width, color, true)
    elseif tip == "diamond" then
        fillDiamond(bb, x, y, width, color)
    elseif tip == "slash" then
        fillSlash(bb, x, y, width, color, false)
    elseif tip == "backslash" then
        fillSlash(bb, x, y, width, color, true)
    else
        shapes.roundDot(bb, x, y, width, color) -- circle 默认
    end
end

-- 粗线段扫描线填充:条带(沿线段两侧偏移 width/2 的两条平行边)+ 两端圆盖,
-- 逐行求 x 区间合并后填充。相比"采样圆点"拼线,边缘平滑——无圆点采样造成的
-- 边界首行虚线/扇形锯齿(粗线正方形"锯齿严重"的根因)。斜线/圆/笔画同样受益。
-- 端点退化(长度≈0)时画实心圆
function shapes.thickLineFill(bb, x0, y0, x1, y1, width, color)
    local dx, dy = x1 - x0, y1 - y0
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.001 then
        shapes.fillCircle(bb, x0, y0, math.max(0.5, width / 2), color)
        return
    end
    local r = math.max(0.5, width / 2)
    local ux, uy = dx / len, dy / len -- 单位方向
    local nx, ny = -uy, ux -- 单位法向
    local rnx, rny = nx * r, ny * r
    local y_min = math.max(0, math.floor(math.min(y0, y1) - r))
    local y_max = math.min(bb:getHeight() - 1, math.ceil(math.max(y0, y1) + r))
    local bw = bb:getWidth() - 1
    -- 中间条带 = 平行四边形 [A+nr, B+nr, B-nr, A-nr],覆盖线段全长(含两端斜切区)。
    -- 逐行求扫描线与四边的交点区间——只填"两偏移边都横跨"的中段会导致线段
    -- 两端附近的条带主体缺失,斜角矩形角上露 V 形豁口(旋转后"怪异"根因)
    -- 性能(v62p):四边端点与斜率在行循环外预计算——原来每行新建 addEdge 闭包
    -- (每行 1 次闭包分配 + 4 次调用 + 4 次除法),整笔粗线渲染是逐段调用本函数,
    -- 每段几十行,闭包开销占大头
    local e1x, e1y, e1lo, e1hi, e1s, e2x, e2y, e2lo, e2hi, e2s, e3x, e3y, e3lo, e3hi, e3s, e4x, e4y, e4lo, e4hi, e4s
    local has_edges = dy ~= 0
    if has_edges then
        local function edge(px, py, qx, qy)
            -- 返回 px, py, y范围min, y范围max, 斜率;水平边无交点,斜率置 nil 供行内跳过
            if py == qy then
                return px, py, py, py, nil
            end
            local ylo, yhi = py, qy
            if qy < py then ylo, yhi = qy, py end
            return px, py, ylo, yhi, (qx - px) / (qy - py)
        end
        -- 四边:上偏移边 A+nr→B+nr,端边 B+nr→B-nr,下偏移边 B-nr→A-nr,端边 A-nr→A+nr
        e1x, e1y, e1lo, e1hi, e1s = edge(x0 + rnx, y0 + rny, x1 + rnx, y1 + rny)
        e2x, e2y, e2lo, e2hi, e2s = edge(x1 + rnx, y1 + rny, x1 - rnx, y1 - rny)
        e3x, e3y, e3lo, e3hi, e3s = edge(x1 - rnx, y1 - rny, x0 - rnx, y0 - rny)
        e4x, e4y, e4lo, e4hi, e4s = edge(x0 - rnx, y0 - rny, x0 + rnx, y0 + rny)
    end
    for y = y_min, y_max do
        local x_lo, x_hi = math.huge, -math.huge
        -- 端盖圆盘(起点/终点)
        local h0 = r * r - (y - y0) * (y - y0)
        if h0 >= 0 then
            local h = math.sqrt(h0)
            if x0 - h < x_lo then x_lo = x0 - h end
            if x0 + h > x_hi then x_hi = x0 + h end
        end
        local h1 = r * r - (y - y1) * (y - y1)
        if h1 >= 0 then
            local h = math.sqrt(h1)
            if x1 - h < x_lo then x_lo = x1 - h end
            if x1 + h > x_hi then x_hi = x1 + h end
        end
        if has_edges then
            local x_lo2, x_hi2 = math.huge, -math.huge
            if e1s and y >= e1lo - 0.001 and y <= e1hi + 0.001 then
                local x = e1x + (y - e1y) * e1s
                if x < x_lo2 then x_lo2 = x end
                if x > x_hi2 then x_hi2 = x end
            end
            if e2s and y >= e2lo - 0.001 and y <= e2hi + 0.001 then
                local x = e2x + (y - e2y) * e2s
                if x < x_lo2 then x_lo2 = x end
                if x > x_hi2 then x_hi2 = x end
            end
            if e3s and y >= e3lo - 0.001 and y <= e3hi + 0.001 then
                local x = e3x + (y - e3y) * e3s
                if x < x_lo2 then x_lo2 = x end
                if x > x_hi2 then x_hi2 = x end
            end
            if e4s and y >= e4lo - 0.001 and y <= e4hi + 0.001 then
                local x = e4x + (y - e4y) * e4s
                if x < x_lo2 then x_lo2 = x end
                if x > x_hi2 then x_hi2 = x end
            end
            if x_hi2 >= x_lo2 then
                if x_lo2 < x_lo then x_lo = x_lo2 end
                if x_hi2 > x_hi then x_hi = x_hi2 end
            end
        else
            -- 水平线段:条带主体 = [x0,x1] 全宽(端盖圆盘已并入)
            if math.abs(y - y0) <= r then
                if x0 < x_lo then x_lo = x0 end
                if x1 > x_hi then x_hi = x1 end
            end
        end
        if x_hi >= x_lo then
            local xa = math.max(0, math.floor(x_lo))
            local xb = math.min(bw, math.ceil(x_hi))
            if xb >= xa then
                bb:paintRect(xa, y, xb - xa + 1, 1, color)
            end
        end
    end
end

-- 粗线段:circle 走扫描线条带填充(边缘平滑);非圆笔触沿线段按间距 ~width/2 采样笔触
-- 形状(保持形状可辨又连续)。tip 缺省 = circle,向后兼容。
-- micro=true(v63c):来自 crSegment 的 ~2px 微段,只盖起点笔触、跳过终点笔触——
-- 下一微段的起点即本段终点,覆盖不变;避免每个微段两端各盖一次全尺寸笔尖
-- (粗笔快速画时每事件上万次 paintRect 的一半是这种重复盖章)
function shapes.thickLine(bb, x0, y0, x1, y1, width, color, tip, micro)
    width = width or 4
    local dx, dy = x1 - x0, y1 - y0
    local dist = math.sqrt(dx * dx + dy * dy)
    if dist < 0.001 then
        shapes.tip(bb, x0, y0, width, color, tip)
        return
    end
    if tip ~= nil and tip ~= "circle" then
        local step = math.max(2, math.floor(width / 2))
        local n = math.max(1, math.ceil(dist / step))
        local last_i = micro and n - 1 or n
        for i = 0, last_i do
            local t = i / n
            shapes.tip(bb, x0 + dx * t, y0 + dy * t, width, color, tip)
        end
        return
    end
    shapes.thickLineFill(bb, x0, y0, x1, y1, width, color)
end

-- Catmull-Rom 样条段 P1→P2(过点插值、切向连续):P0/P3 为两侧邻点,决定端点切向,
-- 端点外侧用相邻点复制(P0=P1 或 P3=P2)。按 ~2px 弧长采样成短 thickLine
-- (圆头笔触保证段间无缝)。相比中点二次曲线(近似二次 B 样条,会在每个采样点处切角),
-- 过点插值在稀疏采样的闭合曲线(小圆圈)上保持圆滑——8~10 个采样点即可画出圆。
-- 控制点共线时退化为直线,零长度段安全(t=0 起点即 P1)。
function shapes.crSegment(bb, x0, y0, x1, y1, x2, y2, x3, y3, width, color, tip)
    local approx = math.abs(x1 - x2) + math.abs(y1 - y2)
    local steps = math.max(2, math.min(64, math.floor(approx / 2)))
    local px = math.floor(x1)
    local py = math.floor(y1)
    local cx0 = 2 * x1
    local cx1 = -x0 + x2
    local cx2 = 2 * x0 - 5 * x1 + 4 * x2 - x3
    local cx3 = -x0 + 3 * x1 - 3 * x2 + x3
    local cy0 = 2 * y1
    local cy1 = -y0 + y2
    local cy2 = 2 * y0 - 5 * y1 + 4 * y2 - y3
    local cy3 = -y0 + 3 * y1 - 3 * y2 + y3
    for i = 1, steps do
        local t = i / steps
        local t2 = t * t
        local t3 = t2 * t
        local qx = math.floor(0.5 * (cx0 + cx1 * t + cx2 * t2 + cx3 * t3))
        local qy = math.floor(0.5 * (cy0 + cy1 * t + cy2 * t2 + cy3 * t3))
        if qx ~= px or qy ~= py then
            shapes.thickLine(bb, px, py, qx, qy, width, color, tip, true)
            px, py = qx, qy
        end
    end
end

-- 折线(自由画笔/橡皮);ox/oy 为整体偏移(预览画在屏幕 BB 上时用)。
-- Catmull-Rom 过点平滑:首点笔触 → 每相邻两点一段 cr(P[i-1],P[i],P[i+1],P[i+2])
-- (端点邻位钳到首/末点),曲线精确通过每个采样点。
-- 与 strokes.lua 的增量渲染(_renderStrokeTail/_renderStrokeClose)逐段一致:
-- 实时笔迹与重绘完全相同。
-- 扁平点数组 {x1,y1,x2,y2,...}(活跃笔画/测试)或打包字串(已提交元素):
-- 第 i 点 = points[2i-1], points[2i]。
function shapes.polyline(bb, points, width, color, ox, oy, tip)
    ox = ox or 0
    oy = oy or 0
    local cast, n = shapes.pointCast(points)
    if n == 0 then return end
    local bw, bh = bb:getWidth(), bb:getHeight()
    -- per-segment viewport cull: a Catmull-Rom segment cannot exceed its control hull by more than width/2+2px.
    -- Skips off-region segments during partial undo/redraw without changing any in-region pixel.
    local pad = (width or 4) * 1.0 + 4
    if n == 1 then
        local x, y = cast[0] + ox, cast[1] + oy
        if x + pad >= -1 and x - pad <= bw + 1 and y + pad >= -1 and y - pad <= bh + 1 then
            shapes.tip(bb, x, y, width, color, tip)
        end
        return
    end
    if tip ~= nil and tip ~= "circle" then
        local x, y = cast[0] + ox, cast[1] + oy
        if x + pad >= -1 and x - pad <= bw + 1 and y + pad >= -1 and y - pad <= bh + 1 then
            shapes.tip(bb, x, y, width, color, tip)
        end
    end
    local inv_steps = 0.5 -- conservative bound check via 5-point samples along segment (p1,p2 midpoint and quarters)
    for i = 1, n - 1 do
        local x1, y1 = cast[2*i-2] + ox, cast[2*i-1] + oy
        local x2, y2 = cast[2*i] + ox, cast[2*i+1] + oy
        -- curve hull: P[i-1],P[i],P[i+1],P[i+2] -> bounding box of the 4 control points bounds the Bezier-like curve
        local j0, j3 = math.max(1, i - 1), math.min(n, i + 2)
        local xa, xb = math.min(x1, x2), math.max(x1, x2)
        local ya, yb = math.min(y1, y2), math.max(y1, y2)
        local xc0, yc0 = cast[2*j0-2] + ox, cast[2*j0-1] + oy
        local xc3, yc3 = cast[2*j3-2] + ox, cast[2*j3-1] + oy
        if xc0 < xa then xa = xc0 end
        if xc3 < xa then xa = xc3 end
        if xc0 > xb then xb = xc0 end
        if xc3 > xb then xb = xc3 end
        if yc0 < ya then ya = yc0 end
        if yc3 < ya then ya = yc3 end
        if yc0 > yb then yb = yc0 end
        if yc3 > yb then yb = yc3 end
        if xb + pad >= 0 and xa - pad <= bw and yb + pad >= 0 and ya - pad <= bh then
            shapes.crSegment(bb,
                cast[2*j0-2] + ox, cast[2*j0-1] + oy,
                x1, y1, x2, y2,
                cast[2*j3-2] + ox, cast[2*j3-1] + oy,
                width, color, tip)
        end
    end
    if tip ~= nil and tip ~= "circle" then
        local x, y = cast[2*n-2] + ox, cast[2*n-1] + oy
        if x + pad >= -1 and x - pad <= bw + 1 and y + pad >= -1 and y - pad <= bh + 1 then
            shapes.tip(bb, x, y, width, color, tip)
        end
    end
end

-- 矩形框(仅描边):4 条粗边
function shapes.rect(bb, x0, y0, x1, y1, width, color, tip)
    local xa, xb = math.min(x0, x1), math.max(x0, x1)
    local ya, yb = math.min(y0, y1), math.max(y0, y1)
    shapes.thickLine(bb, xa, ya, xb, ya, width, color, tip)
    shapes.thickLine(bb, xb, ya, xb, yb, width, color, tip)
    shapes.thickLine(bb, xb, yb, xa, yb, width, color, tip)
    shapes.thickLine(bb, xa, yb, xa, ya, width, color, tip)
end

-- 椭圆描边:环带扫描线填充(外椭圆 rx+w/2 与内椭圆 rx-w/2 之间逐行填充)。
-- 比"周采样点连粗线"平滑——任意旋转/线宽下轮廓连续,无采样多边形化锯齿。
-- 旋转椭圆在扫描线上的 x 区间由局部椭圆方程 A·dx²+B·dx+C≤0 解出。
function shapes.ellipse(bb, cx, cy, rx, ry, width, color, tip, rot)
    rx = math.max(0.5, rx or 1)
    ry = math.max(0.5, ry or rx)
    if rx < 1 and ry < 1 then
        shapes.tip(bb, cx, cy, width, color, tip)
        return
    end
    if tip ~= nil and tip ~= "circle" then
        -- 非圆笔触(画笔画圆):保持旧周采样连线
        local cosr, sinr = math.cos(rot or 0), math.sin(rot or 0)
        local function point(a)
            local px, py = cx + rx * math.cos(a), cy + ry * math.sin(a)
            local dx, dy = px - cx, py - cy
            return cx + dx * cosr - dy * sinr, cy + dx * sinr + dy * cosr
        end
        local step = math.max(2, math.floor(width / 2))
        local n = math.max(24, math.ceil(2 * math.pi * math.max(rx, ry) / step))
        local prev_x, prev_y = point(0)
        for i = 1, n do
            local a = 2 * math.pi * i / n
            local px, py = point(a)
            shapes.thickLine(bb, prev_x, prev_y, px, py, width, color, tip)
            prev_x, prev_y = px, py
        end
        return
    end
    -- 环带:外椭圆 = rx+w/2,内椭圆 = rx-w/2(太细时退化实心)
    local w2 = math.max(0.5, width / 2)
    local ro_rx, ro_ry = rx + w2, ry + w2
    local ri_rx, ri_ry = math.max(0.2, rx - w2), math.max(0.2, ry - w2)
    local cosr, sinr = math.cos(rot or 0), math.sin(rot or 0)
    local c2, s2 = cosr * cosr, sinr * sinr
    -- 外椭圆 AABB 半高(旋转):sqrt(ro_rx²·s² + ro_ry²·c²)
    local half_h = math.sqrt(ro_rx * ro_rx * s2 + ro_ry * ro_ry * c2)
    local y_min = math.max(0, math.floor(cy - half_h))
    local y_max = math.min(bb:getHeight() - 1, math.ceil(cy + half_h))
    local bw = bb:getWidth() - 1
    for y = y_min, y_max do
        local dy = y - cy
        local function xInterval(a_rx, a_ry)
            local A = c2 / (a_rx * a_rx) + s2 / (a_ry * a_ry)
            local B = 2 * dy * cosr * sinr * (1 / (a_rx * a_rx) - 1 / (a_ry * a_ry))
            local C = dy * dy * (s2 / (a_rx * a_rx) + c2 / (a_ry * a_ry)) - 1
            local disc = B * B - 4 * A * C
            if disc < 0 then
                return nil
            end
            local sq = math.sqrt(disc)
            return (-B - sq) / (2 * A), (-B + sq) / (2 * A)
        end
        local o_lo, o_hi = xInterval(ro_rx, ro_ry)
        if o_lo then
            local i_lo, i_hi = xInterval(ri_rx, ri_ry)
            if not i_lo then
                -- xInterval 返回相对中心的 dx,转绝对 x 需加 cx
                local xa = math.max(0, math.floor(cx + o_lo))
                local xb = math.min(bw, math.ceil(cx + o_hi))
                if xb >= xa then
                    bb:paintRect(xa, y, xb - xa + 1, 1, color)
                end
            else
                if o_lo < i_lo then
                    local xa = math.max(0, math.floor(cx + o_lo))
                    local xb = math.min(bw, math.ceil(cx + i_lo))
                    if xb >= xa then
                        bb:paintRect(xa, y, xb - xa + 1, 1, color)
                    end
                end
                if o_hi > i_hi then
                    local xa = math.max(0, math.floor(cx + i_hi))
                    local xb = math.min(bw, math.ceil(cx + o_hi))
                    if xb >= xa then
                        bb:paintRect(xa, y, xb - xa + 1, 1, color)
                    end
                end
            end
        end
    end
end

function shapes.circle(bb, cx, cy, r, width, color, tip)
    shapes.ellipse(bb, cx, cy, r, r, width, color, tip, 0)
end

-- 实心矩形:填充归一化区域(裁剪到画布)
function shapes.fillRect(bb, x0, y0, x1, y1, color)
    local xa, xb = math.min(x0, x1), math.max(x0, x1)
    local ya, yb = math.min(y0, y1), math.max(y0, y1)
    xa, ya = math.max(math.floor(xa), 0), math.max(math.floor(ya), 0)
    xb, yb = math.min(math.ceil(xb), bb:getWidth() - 1), math.min(math.ceil(yb), bb:getHeight() - 1)
    if xb < xa or yb < ya then
        return
    end
    bb:paintRect(xa, ya, xb - xa + 1, yb - ya + 1, color)
end

-- 实心圆:逐行扫描填充(裁剪到画布)
function shapes.fillCircle(bb, cx, cy, r, color)
    shapes.fillEllipse(bb, cx, cy, r, r, color)
end

-- 实心椭圆(未旋转):逐行扫描填充(裁剪到画布)
function shapes.fillEllipse(bb, cx, cy, rx, ry, color)
    rx = math.max(1, rx)
    ry = math.max(1, ry)
    local min_y = math.max(0, math.floor(cy - ry))
    local max_y = math.min(bb:getHeight() - 1, math.ceil(cy + ry))
    for y = min_y, max_y do
        local t = (y - cy) / ry
        local half = rx * math.sqrt(math.max(0, 1 - t * t))
        local x0 = math.max(0, math.floor(cx - half))
        local x1 = math.min(bb:getWidth() - 1, math.ceil(cx + half))
        if x1 >= x0 then
            bb:paintRect(x0, y, x1 - x0 + 1, 1, color)
        end
    end
end

-- 实心椭圆(任意旋转):周长 ~1px/点 高采样成多边形走扫描线(偶奇配对),
-- 与 fillEllipse 同视觉;拉伸成旋转椭圆的实心形状不再退化描边。
function shapes.fillRotatedEllipse(bb, cx, cy, rx, ry, rot, color)
    rx = math.max(1, rx)
    ry = math.max(1, ry)
    -- 采样数 ≈ 周长(2π·√((rx²+ry²)/2) 的粗近似,按 (rx+ry)·π/2 计),钳 32~512
    local n = math.max(32, math.min(512, math.ceil((rx + ry) * 1.6)))
    local c, s = math.cos(rot), math.sin(rot)
    local pts = {}
    for i = 1, n do
        local t = (i - 1) / n * 2 * math.pi
        local ex, ey = rx * math.cos(t), ry * math.sin(t)
        pts[i] = { cx + ex * c - ey * s, cy + ex * s + ey * c }
    end
    local bw, bh = bb:getWidth(), bb:getHeight()
    local rows = shapes.polyRowSpans(pts)
    for y, list in pairs(rows) do
        if y >= 0 and y < bh then
            for _, iv in ipairs(list) do
                local x0 = math.max(0, iv[1])
                local x1 = math.min(bw - 1, iv[2])
                if x1 >= x0 then
                    bb:paintRect(x0, y, x1 - x0 + 1, 1, color)
                end
            end
        end
    end
end

-- 多边形逐行扫描线栅格化(偶奇配对):返回 { [行号] = { {xa, xb}, ... }, ... },
-- 每行的区间已按 x 升序(与 _polygonFillSpans 相同取整规则:ceil(x-0.5)/floor(x+0.5))。
-- fill 旋转时把每个 span 旋转后的平行四边形带重栅格化回 span 列表用(geometry._rotateElement)。
-- 输入点用 {x, y} 数组形式(避免依赖元素点表结构)
function shapes.polyRowSpans(pts)
    local rows = {}
    local n = #pts
    if n < 3 then
        return rows
    end
    local y_min, y_max = math.huge, -math.huge
    for _, p in ipairs(pts) do
        if p[2] < y_min then y_min = p[2] end
        if p[2] > y_max then y_max = p[2] end
    end
    for y = math.floor(y_min), math.ceil(y_max) do
        local xs = {}
        for i = 1, n do
            local a, b = pts[i], pts[(i % n) + 1]
            if (a[2] <= y and b[2] > y) or (b[2] <= y and a[2] > y) then
                table.insert(xs, a[1] + (y - a[2]) * (b[1] - a[1]) / (b[2] - a[2]))
            end
        end
        table.sort(xs)
        local list = {}
        local i = 1
        while i < #xs do
            local x0 = math.ceil(xs[i] - 0.5)
            local x1 = math.floor(xs[i + 1] + 0.5)
            if x1 >= x0 then
                table.insert(list, { x0, x1 })
            end
            i = i + 2
        end
        if #list > 0 then
            rows[y] = list
        end
    end
    return rows
end

-- 多边形活动边表(AET)扫描线栅格化:返回 { [行号] = { {xa, xb}, ... }, ... }。
-- 与 polyRowSpans 结果相同,但每条边只在它的 y 范围被处理一次,每行只遍历活动边
-- (跨该行的边,通常 2-4 条)——fill 旋转时对锯齿轮廓(顶点=每行边界点,数百上千条边)
-- 逐行扫描的开销从 O(边数×行数) 降到 O(边数+行数×活动边数),大 fill 拖拽旋转不卡。
-- 输入点用 {x, y} 数组形式(闭合多边形);水平边跳过;构建边表时合并首尾相连的共线边
-- (fill 轮廓的竖直锯齿边在旋转 90°/180° 后重叠成同一条,不合并会在顶点处重复计数);
-- 边覆盖 [y0,y1] 闭区间——顶点所在行也产生覆盖,旋转 180° 后栅格化结果稳定
-- (半开区间会丢顶行、旋转翻转后 bbox 抖动)。
function shapes.polyRowsAET(pts)
    local rows = {}
    local n = #pts
    if n < 3 then
        return rows
    end
    local edges = {}
    local function add_edge(a, b)
        local dy = b[2] - a[2]
        if math.abs(dy) < 1e-9 then
            return -- 水平/近水平边不参与交点(近水平边 dy≈0 → slope 巨大,
            -- 参与共线合并会放大浮点误差,产生天文数字的 x0 平移/交点)
        end
        local y0, y1 = a[2], b[2]
        local x0 = a[1]
        if y0 > y1 then
            y0, y1, x0 = y1, y0, b[1]
        end
        local slope = (b[1] - a[1]) / dy
        local last = edges[#edges]
        -- 与上一条边首尾相连(顶点序列相邻)且斜率相同 = 共线,合并成一条。
        -- 连接点按顶点序列判断(规范化 y0/y1 后相邻边方向可能反转,不能按 y 接续判断);
        -- 合并后 y 范围取 min/max,并把 x0 平移到新 y0 处(x = x0 + slope*(y-y0))
        if last and last.ex == a[1] and last.ey == a[2]
            and math.abs(last.slope - slope) < 1e-9 then
            local ny0 = math.min(last.y0, y0)
            local ny1 = math.max(last.y1, y1)
            last.x0 = last.x0 + last.slope * (ny0 - last.y0)
            last.y0, last.y1 = ny0, ny1
            last.ex, last.ey = b[1], b[2]
        else
            table.insert(edges, { y0 = y0, y1 = y1, x0 = x0, slope = slope, ex = b[1], ey = b[2] })
        end
    end
    for i = 1, n do
        add_edge(pts[i], pts[(i % n) + 1])
    end
    if #edges < 2 then
        return rows
    end
    local y_min, y_max = math.huge, -math.huge
    for _, p in ipairs(pts) do
        if p[2] < y_min then y_min = p[2] end
        if p[2] > y_max then y_max = p[2] end
    end
    table.sort(edges, function(a, b) return a.y0 < b.y0 end)
    local eidx = 1
    local aet = {}
    for t = math.floor(y_min), math.ceil(y_max) do
        local tt = t + 0.5 -- 行中心
        -- 1) 移除已结束边(闭区间:y1 < tt 结束)
        local w = 1
        for i = 1, #aet do
            local e = aet[i]
            if e.y1 >= tt then
                aet[w] = e
                w = w + 1
            end
        end
        for i = #aet, w, -1 do
            aet[i] = nil
        end
        -- 2) 加入新边(当前行交点)
        while eidx <= #edges and edges[eidx].y0 <= tt do
            local e = edges[eidx]
            e.xcur = e.x0 + (tt - e.y0) * e.slope
            table.insert(aet, e)
            eidx = eidx + 1
        end
        -- 3) 配对输出当前行区间
        if #aet >= 2 then
            table.sort(aet, function(p, q) return p.xcur < q.xcur end)
            local list = {}
            local i = 1
            while i < #aet do
                local xa = math.ceil(aet[i].xcur - 0.5)
                local xb = math.floor(aet[i + 1].xcur + 0.5)
                if xb >= xa then
                    table.insert(list, { xa, xb })
                end
                i = i + 2
            end
            if #list > 0 then
                rows[t] = list
            end
        end
        -- 4) 活动边 x 推进到下一行(加入的边本轮已输出,不能再累加,否则交点超前一行)
        for i = 1, #aet do
            aet[i].xcur = aet[i].xcur + aet[i].slope
        end
    end
    return rows
end

-- 半透明渲染代理:拦截 paintRect,把墨色按 alpha(0-1)真混合到目标 BB 现有像素上
-- (dest = α·墨色 + (1-α)·dest):白底上等于变浅,叠在墨迹上则透出下层(纯灰度做不到)。
-- shapes 全部原语只用 paintRect/getWidth/getHeight(见文件头),代理包装即对全部元素生效。
-- 坐标/裁剪/负偏移交给 real:paintRect 原生处理;混合走 setPixelBlend 逐像素 setter。
-- ponytail: 逐像素 Lua setter,整幅大填充约 0.1s 级(仅提交/重绘时一次);不够快再换 getPixelP 指针循环
-- 混合模式(灰度画布,ink=墨色灰度 0 黑~255 白,d=目标像素,a255=不透明度 0-255):
--   normal   直通 alpha: out = d + a·(ink-d)(原生 setPixelBlend,不读 dest)
--            v63b 起已从 UI 移除,仅作旧元素(el.blend=nil 或 "normal")兼容路径保留
--   multiply 正片叠底: out = (1-a)·d + a·ink·d/255 —— 墨与下层相乘,叠墨越叠越深(新默认)
--   dodge    线性减淡: out = (1-a)·d + a·min(255, ink+d) —— 加色提亮,深墨近乎不变
-- multiply/dodge 必须读 dest,只能逐像素 Lua(blendModePixel);调用方须保证 bb 是
-- BB8 画布/区域临时 BB(_alphaBB 已做类型守卫,屏幕预览 BB 回退不透明/normal)
function shapes.blendModePixel(bb, x, y, ink, a255, mode)
    local Blitbuffer = require("ffi/blitbuffer")
    local d = bb:getPixel(x, y).a
    local out
    if mode == "multiply" then
        out = d * (65025 - a255 * (255 - ink)) / 65025
    elseif mode == "dodge" then
        local add = ink + d
        if add > 255 then add = 255 end
        out = (d * (255 - a255) + add * a255) / 255
    else
        out = (d * (255 - a255) + ink * a255) / 255
    end
    out = math.floor(out + 0.5)
    if out < 0 then out = 0 elseif out > 255 then out = 255 end
    bb:setPixel(x, y, Blitbuffer.Color8(out))
end

-- 混合模式快路(v63b):对固定 (ink, a255, mode),out 只依赖 dest 字节(0-255)
-- → 预计算 256 项查找表(uint8 数组),混合循环每像素零 FFI 函数调用。
-- 表达式与 blendModePixel 逐项一致(乘除顺序不变,浮点同点),有 256 全值断言
-- v63c:模块级缓存——区域重放时每个半透明元素都会重建同参数 LUT(每元素一次
-- 256 循环浮点),纯浪费;缓存只读共享(调用方从不写 lut)。上限 64 条,满则
-- 整表清空重建(防随机灰度/透明度组合无限增长)。
local _blendLUTCache = {}
local _blendLUTCacheN = 0
local function buildBlendLUTImpl(mode, ink, a255)
    local ffi = require("ffi")
    local lut = ffi.new("uint8_t[256]")
    local na = 255 - a255
    if mode == "multiply" then
        for d = 0, 255 do
            local out = math.floor(d * (65025 - a255 * (255 - ink)) / 65025 + 0.5)
            if out < 0 then out = 0 elseif out > 255 then out = 255 end
            lut[d] = out
        end
    elseif mode == "dodge" then
        for d = 0, 255 do
            local add = ink + d
            if add > 255 then add = 255 end
            local out = math.floor((d * na + add * a255) / 255 + 0.5)
            if out < 0 then out = 0 elseif out > 255 then out = 255 end
            lut[d] = out
        end
    else
        for d = 0, 255 do
            local out = math.floor((d * na + ink * a255) / 255 + 0.5)
            if out < 0 then out = 0 elseif out > 255 then out = 255 end
            lut[d] = out
        end
    end
    return lut
end
function shapes.buildBlendLUT(mode, ink, a255)
    -- mode 可为 nil(alphaProxy 无参构造),按 normal 处理(与 impl 的 else 分支一致)
    local key = (mode or "normal") .. ":" .. ink .. ":" .. a255
    local lut = _blendLUTCache[key]
    if lut then
        return lut
    end
    lut = buildBlendLUTImpl(mode, ink, a255)
    if _blendLUTCacheN >= 64 then
        _blendLUTCache = {}
        _blendLUTCacheN = 0
    end
    _blendLUTCache[key] = lut
    _blendLUTCacheN = _blendLUTCacheN + 1
    return lut
end

-- LUT 行混合:BB8(BlitBuffer8)像素 = Color8(1 字节)连续排布,cast 成 uint8_t*
-- 后 row[x] 直接数值读写,零 FFI 函数调用。
-- 调用方保证 real 为 BB8、rotation=0、inverse=0(见 drawFilledAlpha/alphaProxy 守卫)
function shapes.blendRowLUT(real, x0, x1, y, lut)
    local ffi = require("ffi")
    local row = ffi.cast("uint8_t*", real.data) + real.stride * y
    for x = x0, x1 do
        row[x] = lut[row[x]]
    end
end

-- 半透明渲染代理:拦截 paintRect,把墨色按 alpha(0-1)真混合到目标 BB 现有像素上
-- (dest = α·墨色 + (1-α)·dest):白底上等于变浅,叠在墨迹上则透出下层(纯灰度做不到)。
-- shapes 全部原语只用 paintRect/getWidth/getHeight(见文件头),代理包装即对全部元素生效。
-- 坐标/裁剪/负偏移交给 real:paintRect 原生处理;混合走 setPixelBlend 逐像素 setter。
-- mode(可省,默认 normal)= 透明度混合模式,见 blendModePixel;三模式全部走
-- BB8 指针行混合 + LUT(守卫 rotation/inverse,异常回退原生逐像素 setter)
-- ponytail: 快路每像素零 FFI 调用;慢路径(原生 setter)仅旋转/inverse 画布
function shapes.alphaProxy(real, alpha, mode)
    local Blitbuffer = require("ffi/blitbuffer")
    local a255 = math.max(0, math.min(255, math.floor(alpha * 255 + 0.5)))
    local blend_setter = real.setPixelBlend
    -- 单槽 LUT 缓存:同一元素 ink 恒定,描边填按行 paintRect 不重复构造
    local lut, lut_ink
    return {
        __dp_alpha = a255, -- 半透明标记(drawFilledAlpha 判定用,与 __dp_real 成对)
        __dp_real = real, -- 半透明实心形状单次合成用
        __dp_blend = mode or "normal", -- 混合模式(drawFilledAlpha/文字写回共用)
        getWidth = function() return real:getWidth() end,
        getHeight = function() return real:getHeight() end,
        paintRect = function(_, x, y, w, h, value)
            local v = value:getColor8()
            if real:getRotation() == 0 and real:getInverse() == 0 then
                local ink = v.a
                if lut_ink ~= ink then
                    lut = shapes.buildBlendLUT(mode, ink, a255)
                    lut_ink = ink
                end
                -- 手动裁剪(仿 getBoundedRect:BB8 自建画布无旋转,画布坐标恒等映射)
                local rw, rh = real:getWidth(), real:getHeight()
                local X0, Y0 = x, y
                local X1, Y1 = x + w - 1, y + h - 1
                if X0 < 0 then X0 = 0 end
                if Y0 < 0 then Y0 = 0 end
                if X1 > rw - 1 then X1 = rw - 1 end
                if Y1 > rh - 1 then Y1 = rh - 1 end
                -- v63c:cast/require 提出行循环(原 blendRowLUT 每行一次 cast+require,
                -- 大区域行混合纯浪费);像素循环与 blendRowLUT/drawFilledAlpha 同款零 FFI 调用
                local ffi = require("ffi")
                local base = ffi.cast("uint8_t*", real.data)
                local stride = real.stride
                for yy = Y0, Y1 do
                    local row = base + stride * yy
                    for xx = X0, X1 do
                        local pv = row[xx]
                        row[xx] = lut[pv]
                    end
                end
            else
                real:paintRect(x, y, w, h, Blitbuffer.Color8A(v.a, a255), blend_setter)
            end
        end,
    }
end

-- 按元素类型绘制(画布重放与屏幕预览共用);颜色由调用方传入,ox/oy 为整体偏移

-- 半透明元素(rect/poly/circle 实心 + freehand/eraser/line 笔迹)单次合成(v62j/v62q):
-- 填充+描边直接画会多处交叠(描边压填充边界、四角描边带互叠+圆头笔帽小圆盘);
-- 笔迹则是逐 ~2px 小段混合,相邻段圆头大量重叠,重叠处 alpha 反复应用 → 笔迹比
-- 同 alpha 的路径填充(逐像素单次混合)明显更不透明。两者同一治法:整体画到临时 BB
-- (内部不透明覆盖,交叠无所谓),再逐像素对真画布一次性 alpha 混合 → 单一透明度。
-- ponytail: 每次重放 O(元素面积) Lua 像素循环;半透明大元素多到真机区域重放变卡时,
-- 再按元素缓存合成结果
function shapes.drawFilledAlpha(bb, el, color, ox, oy)
    local Blitbuffer = require("ffi/blitbuffer")
    local real, a255 = bb.__dp_real, bb.__dp_alpha
    ox, oy = ox or 0, oy or 0
    local kind = el.kind
    local x0, y0, x1, y1
    -- bbox 必须含 ox/oy:区域重放在"区域大小临时 BB"上用负偏移画,漏加会被
    -- 钳制到错误范围 → 移动后半透明形状消失/显示不全
    if kind == "rect" then
        x0, x1 = math.min(el.x0, el.x1) + ox, math.max(el.x0, el.x1) + ox
        y0, y1 = math.min(el.y0, el.y1) + oy, math.max(el.y0, el.y1) + oy
    elseif kind == "line" then
        x0, x1 = math.min(el.x0, el.x1) + ox, math.max(el.x0, el.x1) + ox
        y0, y1 = math.min(el.y0, el.y1) + oy, math.max(el.y0, el.y1) + oy
    elseif kind == "circle" then
        local rx, ry = el.rx or el.r, el.ry or el.rx or el.r
        -- 旋转椭圆的轴对齐半宽/半高:√(rx²sin²+ry²cos²) / √(rx²cos²+ry²sin²)
        -- (压缩后 rx≠ry,旋转 90° 时纵向投影可达 rx,只用 ry 会上下截断)
        local rot = el.rot or 0
        local cs, sn = math.cos(rot), math.sin(rot)
        local hw = math.sqrt(rx * rx * cs * cs + ry * ry * sn * sn)
        local hh = math.sqrt(rx * rx * sn * sn + ry * ry * cs * cs)
        x0, x1 = el.cx - hw + ox, el.cx + hw + ox
        y0, y1 = el.cy - hh + oy, el.cy + hh + oy
    else
        x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
        local cast, pn = shapes.pointCast(el.points)
        for i = 1, pn do
            local x, y = cast[2*i-2] + ox, cast[2*i-1] + oy
            if x < x0 then x0 = x end
            if x > x1 then x1 = x end
            if y < y0 then y0 = y end
            if y > y1 then y1 = y end
        end
    end
    -- 笔尖形状超出采样点的最大半径(单边,按 width 系数):circle/diamond=0.5;
    -- square/triangle 底角=0.71;slash/backslash=对角 0.707w+条带 t/2(max(2,w/3))≈0.87。
    -- 旧 pad(0.5w+2)对圆/菱形够用,大宽度斜线笔尖被 tmp 裁掉 → 笔迹四角被切
    -- (任何非 100% 透明度都走 tmp 合成,与透明度数值无关)
    local TIP_PAD = { slash = 0.88, backslash = 0.88, square = 0.72, triangle = 0.72, triangle_inv = 0.72 }
    local pad = (el.width or 1) * (TIP_PAD[el.tip] or 0.5) + 2
    x0, y0 = math.floor(x0 - pad), math.floor(y0 - pad)
    x1, y1 = math.ceil(x1 + pad), math.ceil(y1 + pad)
    local cw, ch = real:getWidth(), real:getHeight()
    x0, y0 = math.max(0, x0), math.max(0, y0)
    x1, y1 = math.min(cw - 1, x1), math.min(ch - 1, y1)
    if x1 < x0 or y1 < y0 then
        return
    end
    local tmp = Blitbuffer.new(x1 - x0 + 1, y1 - y0 + 1, Blitbuffer.TYPE_BB8)
    tmp:fill(Blitbuffer.COLOR_WHITE)
    -- tmp 是真 BB(无 __dp_alpha)→ 递归走不透明路径,交叠被不透明覆盖
    shapes.drawElement(tmp, el, color, ox - x0, oy - y0)
    local ink = color:getColor8().a
    -- 混合模式:随代理记录(per-element,区域重绘复现一致);三模式全部 LUT 化
    -- (normal 公式同样只依赖 dest 字节,快路比原生 setPixelBlend setter 回调快 ~6x)
    local mode = bb.__dp_blend or "normal"
    if real:getRotation() == 0 and real:getInverse() == 0 then
        -- 快路(v63b/c):tmp 掩码与 dest 均为 BB8 字节布局,指针直读写 + 256 项 LUT,
        -- 每像素零 FFI 调用——叠加多层后收笔区域重放 O(层数×面积) 的逐像素 Lua
        -- 回调是卡顿主因(基线 8 层 400×400 相交重放 185ms → 快路后见 blend_bench)
        local lut = shapes.buildBlendLUT(mode, ink, a255)
        -- BlitBuffer8.data 是 Color8*(1 字节 struct),cast uint8_t* 后数值读写
        local ffi = require("ffi")
        local tbase = ffi.cast("uint8_t*", tmp.data)
        local rbase = ffi.cast("uint8_t*", real.data)
        for ty = 0, y1 - y0 do
            local trow = tbase + tmp.stride * ty
            local rrow = rbase + real.stride * (ty + y0) + x0
            for tx = 0, x1 - x0 do
                if trow[tx] ~= 255 then
                    rrow[tx] = lut[rrow[tx]]
                end
            end
        end
        tmp:free()
        return
    end
    -- 旋转/inverse 异常兜底:逐像素 setter(三模式)
    local C8A, spb = Blitbuffer.Color8A, real.setPixelBlend
    for ty = 0, y1 - y0 do
        local sy = ty + y0
        for tx = 0, x1 - x0 do
            if tmp:getPixel(tx, ty).a ~= 255 then
                if mode == "multiply" or mode == "dodge" then
                    shapes.blendModePixel(real, tx + x0, sy, ink, a255, mode)
                else
                    spb(real, tx + x0, sy, C8A(ink, a255))
                end
            end
        end
    end
    tmp:free()
end

function shapes.drawElement(bb, el, color, ox, oy)
    local Blitbuffer = require("ffi/blitbuffer")
    local kind = el.kind
    -- v62j:半透明实心形状走单次合成(见 drawFilledAlpha;tmp 递归时 bb 是真 BB 不进此分支)
    if el.filled and (kind == "rect" or kind == "poly" or kind == "circle")
        and type(bb) == "table" and bb.__dp_real and bb.__dp_alpha and bb.__dp_alpha < 255 then
        return shapes.drawFilledAlpha(bb, el, color, ox, oy)
    end
    -- v62q:半透明笔迹(freehand/eraser/line)同样单次合成——逐段混合在段间圆头重叠处
    -- 反复应用 alpha,笔迹比同 alpha 的路径填充明显更不透明
    if (kind == "freehand" or kind == "eraser" or kind == "line")
        and type(bb) == "table" and bb.__dp_real and bb.__dp_alpha and bb.__dp_alpha < 255 then
        return shapes.drawFilledAlpha(bb, el, color, ox, oy)
    end
    if kind == "fill" then
        -- 填充元素高速重放:原先逐行调 bb:paintRect(每次经过 getBoundedRect + C FFI 函数调用),
        -- 一个覆盖半屏的 fill 有几千个 span,几十个叠加元素在区域重绘时达数万次调用,真机可卡十几秒。
        -- 1) 原生 BB8(rotation=0, inverse=0, 非透明代理):直接按行写像素内存(8字节对齐块写加速);
        -- 2) 半透明代理(__dp_alpha < 255):用 LUT 混合直接写目标 BB 内存(不再需要临时大 BB 合成);
        -- 3) 兜底才走原 paintRect 逐行路径(旋转/inverse 非默认或画布 BB 类型非 BB8)。
        ox = ox or 0
        oy = oy or 0
        local spans = el.spans
        local nsp = #spans
        local ink = color:getColor8().a
        local direct_bb = (type(bb) == "table" and not bb.__dp_real and bb.getType
            and bb:getType() == Blitbuffer.TYPE_BB8 and bb:getRotation() == 0 and bb:getInverse() == 0) and bb or nil
        if direct_bb then
            local ffi = require("ffi")
            local base = ffi.cast("uint8_t*", direct_bb.data)
            local stride = direct_bb.stride
            local bw, bh = direct_bb:getWidth(), direct_bb:getHeight()
            for i = 1, nsp do
                local sp = spans[i]
                local yy = sp[1] + oy
                if yy >= 0 and yy < bh then
                    local xa = math.floor(sp[2]) + ox
                    local xb = math.floor(sp[3]) + ox
                    if xa < 0 then xa = 0 end
                    if xb >= bw then xb = bw - 1 end
                    if xb >= xa then
                        local row = base + stride * yy
                        for xx = xa, xb do row[xx] = ink end
                    end
                end
            end
            return
        end
        if type(bb) == "table" and bb.__dp_real and bb.__dp_alpha then
            local real = bb.__dp_real
            if real:getType() == Blitbuffer.TYPE_BB8 and real:getRotation() == 0 and real:getInverse() == 0 then
                local ffi = require("ffi")
                local base = ffi.cast("uint8_t*", real.data)
                local stride = real.stride
                local a255 = bb.__dp_alpha
                local mode = bb.__dp_blend or "normal"
                local lut = shapes.buildBlendLUT(mode, ink, a255)
                local bw, bh = real:getWidth(), real:getHeight()
                for i = 1, nsp do
                    local sp = spans[i]
                    local yy = sp[1] + oy
                    if yy >= 0 and yy < bh then
                        local xa = math.floor(sp[2]) + ox
                        local xb = math.floor(sp[3]) + ox
                        if xa < 0 then xa = 0 end
                        if xb >= bw then xb = bw - 1 end
                        local row = base + stride * yy
                        for xx = xa, xb do row[xx] = lut[row[xx]] end
                    end
                end
                return
            end
        end
        local bw, bh = bb:getWidth(), bb:getHeight()
        for i = 1, nsp do
            local sp = spans[i]
            local yy = sp[1] + oy
            if yy >= 0 and yy < bh then
                local xa = math.floor(sp[2]) + ox
                local xb = math.floor(sp[3]) + ox
                if xa < 0 then xa = 0 end
                if xb > bw - 1 then xb = bw - 1 end
                if xb >= xa then
                    bb:paintRect(xa, yy, xb - xa + 1, 1, color)
                end
            end
        end
    elseif kind == "image" then
        -- 图片对象(v64l base 空间窗口):rot=0 走快路径——_bb 轴对齐子窗 blit
        -- (cx0/cy0/cww/cwh 为 base 窗口,零重采样);rot≠0 渲染提交点预建的
        -- _disp 显示缓存(窗口 R(rot) 后的外包,内容=倾斜窗口区域行拷贝)。
        -- 半透明代理(alphaProxy)只拦 paintRect——图片恒不透明直画,代理时取真 bb
        if el._bb then
            local target = bb
            if type(target) == "table" and target.__dp_real then
                target = target.__dp_real
            end
            if (el.rot or 0) ~= 0 and el._disp then
                -- v64v:只画窗口四边形的行跨度——旋转图 AABB 四角不落画布,
                -- 对背景的遮挡不超出(倾斜)对象框;跨度表在 _disp 重建时缓存
                if el._disp_spans then
                    local dx, dy = el.x + (ox or 0), el.y + (oy or 0)
                    for y, sp in pairs(el._disp_spans) do
                        target:blitFrom(el._disp, dx + sp[1], dy + y - 1,
                            sp[1], y - 1, sp[2] - sp[1], 1)
                    end
                else
                    target:blitFrom(el._disp, el.x + (ox or 0), el.y + (oy or 0))
                end
            else
                -- base 窗口字段为浮点(缩放不取整防漂移),blit 前取整
                local bbw, bbh = el._bb:getWidth(), el._bb:getHeight()
                local cx0 = math.floor(math.max(0, math.min(el.cx0 or 0, bbw - 1)) + 0.5)
                local cy0 = math.floor(math.max(0, math.min(el.cy0 or 0, bbh - 1)) + 0.5)
                local w = math.floor(math.min(el.cww or el.w, bbw - cx0) + 0.5)
                local h = math.floor(math.min(el.cwh or el.h, bbh - cy0) + 0.5)
                if w > 0 and h > 0 then
                    target:blitFrom(el._bb, el.x + (ox or 0), el.y + (oy or 0),
                        cx0, cy0, w, h)
                end
            end
        end
    elseif kind == "freehand" or kind == "eraser" then
        shapes.polyline(bb, el.points, el.width, color, ox, oy, el.tip)
    elseif kind == "poly" then
        -- 多边形(旋转后的矩形):实心先扫描线填充(v61k:不再退化为空心)再闭合描边
        -- poly.points 为打包字串(4 字节/点);n = 顶点数
        local cast, n = shapes.pointCast(el.points)
        -- v62i:半透明实心 = 填充按线宽一半内缩,否则描边叠在填充上双重混合(alpha 两次
        -- 应用 ≈ 1-(1-a)²)显出深色轮廓;内缩后 填充与描边带相接不重叠。不透明照旧
        local inset = 0
        if el.filled and type(bb) == "table" and bb.__dp_alpha and bb.__dp_alpha < 255 and n >= 4 then
            inset = math.floor(el.width / 2 + 0.5)
        end
        local function px(i) return cast[2*i-2] + (ox or 0) end
        local function py(i) return cast[2*i-1] + (oy or 0) end
        if el.filled and n >= 3 then
            local poly = {}
            if inset > 0 then
                -- 每个顶点沿两条相邻边方向各内缩 inset(矩形内偏移的逐顶点公式)
                for i = 1, n do
                    local pj, nk = i == 1 and n or i - 1, i == n and 1 or i + 1
                    local ax, ay = px(i), py(i)
                    local u1x, u1y = norm2(px(pj) - ax, py(pj) - ay)
                    local u2x, u2y = norm2(px(nk) - ax, py(nk) - ay)
                    poly[i] = { ax + (u1x + u2x) * inset, ay + (u1y + u2y) * inset }
                end
            else
                for i = 1, n do
                    poly[i] = { px(i), py(i) }
                end
            end
            local bw, bh = bb:getWidth(), bb:getHeight()
            local rows = shapes.polyRowSpans(poly)
            for y, list in pairs(rows) do
                if y >= 0 and y < bh then
                    for _, iv in ipairs(list) do
                        local x0 = math.max(0, iv[1])
                        local x1 = math.min(bw - 1, iv[2])
                        if x1 >= x0 then
                            bb:paintRect(x0, y, x1 - x0 + 1, 1, color)
                        end
                    end
                end
            end
        end
        for i = 2, n do
            shapes.thickLine(bb, px(i-1), py(i-1), px(i), py(i), el.width, color, el.tip)
        end
        if n >= 3 then
            shapes.thickLine(bb, px(n), py(n), px(1), py(1), el.width, color, el.tip)
        end
    elseif kind == "line" then
        shapes.thickLine(bb, el.x0 + (ox or 0), el.y0 + (oy or 0),
            el.x1 + (ox or 0), el.y1 + (oy or 0), el.width, color, el.tip)
    elseif kind == "rect" then
        if el.filled then
            -- v62i:半透明填充内缩线宽一半(见 poly 分支注释),不透明照旧铺满
            local x0 = el.x0 + (ox or 0)
            local y0 = el.y0 + (oy or 0)
            local x1 = el.x1 + (ox or 0)
            local y1 = el.y1 + (oy or 0)
            local inset = (type(bb) == "table" and bb.__dp_alpha and bb.__dp_alpha < 255) and math.floor(el.width / 2 + 0.5) or 0
            if inset > 0 and (x1 - x0 - 2 * inset) >= 1 and (y1 - y0 - 2 * inset) >= 1 then
                shapes.fillRect(bb, x0 + inset, y0 + inset, x1 - inset, y1 - inset, color)
            elseif inset == 0 then
                shapes.fillRect(bb, x0, y0, x1, y1, color)
            end
        end
        shapes.rect(bb, el.x0 + (ox or 0), el.y0 + (oy or 0),
            el.x1 + (ox or 0), el.y1 + (oy or 0), el.width, color, el.tip)
    elseif kind == "circle" then
        -- 圆/椭圆:rx/ry 支持非等比缩放成椭圆,rot 支持旋转(实心旋转椭圆扫描线填充)
        local rx, ry = el.rx or el.r, el.ry or el.rx or el.r
        local rot = el.rot or 0
        if el.filled then
            -- v62i:半透明填充半径内缩线宽一半,与描边环带相接不重叠
            local inset = (type(bb) == "table" and bb.__dp_alpha and bb.__dp_alpha < 255) and math.floor(el.width / 2 + 0.5) or 0
            local irx, iry = rx - inset, ry - inset
            if irx > 0 and iry > 0 then
                if rot == 0 then
                    shapes.fillEllipse(bb, el.cx + (ox or 0), el.cy + (oy or 0), irx, iry, color)
                else
                    shapes.fillRotatedEllipse(bb, el.cx + (ox or 0), el.cy + (oy or 0), irx, iry, rot, color)
                end
            end
        end
        shapes.ellipse(bb, el.cx + (ox or 0), el.cy + (oy or 0), rx, ry, el.width, color, el.tip, rot)
    end
end

return shapes
