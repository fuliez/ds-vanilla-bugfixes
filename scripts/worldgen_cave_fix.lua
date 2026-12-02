-- ============================================================================
-- worldgen_cave_fix.lua (v1.1.0)
-- 修复《饥荒：单机版》海难/哈姆雷特兼容分支（DLC0002/DLC0003）下的洞穴与远古
-- 世界生成崩溃及高失败率问题：
--
-- 1. 彻底替换崩溃根源 C++ 迷宫生成器（TileGrid.h(59)）
--    实测日志证实：C++ 原生 WorldSim:GetPointsForMetaMaze(nodes) 在节点多边形
--    靠近网格边缘时会直接触发底层断言：
--      Assert failure 'idx < ((uint32_t)(mWidth*mHeight))' at TileGrid.h(59)
--    同类 C++ 迷宫模块 WorldSim:RunMaze / DrawCellLine 同样存在贴边越界风险，
--    且 RunMaze 偶发返回 0 点导致迷宫清空、神圣区整片断连。
--    本模块在洞穴世界生成期间：
--    - 使用 100% 纯 Lua 边界安全实现替换 WorldSim:GetPointsForMetaMaze（8×8 网格
--      严格限制在 [2, w-10] × [2, h-10]，永不调用存在越界缺陷的 C++ 实现）；
--    - 使用 100% 纯 Lua 边界安全实现替换 WorldSim:RunMaze（4 格步长 2×2 砖路
--      Growing-Tree 迷宫严格限制在 [3, w-5] × [3, h-5]，并确保宝箱坐标对齐与
--      入口/花园连接桥可靠连通）；
--    - 对 WorldSim:DrawCellLine 增加端点/多边形边界预检，贴边时自动走纯 Lua
--      安全画桥，绝不触发底层 TileGrid 越界。
-- 2. TileGrid 读写越界防护（全局生效）
--    对 WorldSim:SetTile / ReserveTile / GetTile / GetVisualTileAtPosition 加
--    [0, w-1] x [0, h-1] 边界与 NaN/Inf 防护。
-- 3. 还原原版/巨人国洞穴规则
--    - 禁止在洞穴一层/二层执行 DrawRoads（DLC0002/0003 注释了 if prefab ~= "cave"）；
--    - 当 DLC0002/0003 强加的 border = 1 导致 WorldSim:ReserveSpace 放不下
--      RuinsStart / AltarRoom / Barracks / CaveStart 等布局时，自动回退 border = 0。
-- 4. 远古二层地图尺寸调优
--    - 默认将 CAVE_LEVEL_2 的 world_size 由极挤的 "tiny"(150) 调整为 "small"(250)，
--      缓解 map_padding=20 挤压导致的大量建筑放不下与地图断连重试。
-- ============================================================================

local CaveFix = {}

local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local math_abs = math.abs
local math_random = math.random
local math_huge = math.huge
local table_insert = table.insert
local table_remove = table.remove
local table_sort = table.sort
local table_concat = table.concat

local VALID_RUINS_SIZES = {
    tiny = true,
    small = true,
    default = true,
}

-- MAZE_CELL_EXITS 方向定义（与 constants.lua / object_layout.lua 严格一致）：
-- NORTH(1) = +Y, EAST(2) = +X, SOUTH(4) = -Y, WEST(8) = -X
local FOUR_DIRS = {
    { dx = 0, dy = 1, bit = 1, opp = 4 },  -- NORTH (+Y)
    { dx = 1, dy = 0, bit = 2, opp = 8 },  -- EAST  (+X)
    { dx = 0, dy = -1, bit = 4, opp = 1 }, -- SOUTH (-Y)
    { dx = -1, dy = 0, bit = 8, opp = 2 }, -- WEST  (-X)
}

local DEAD_END_MASKS = {
    [1] = true,
    [2] = true,
    [4] = true,
    [8] = true,
}

local function IsFiniteNumber(v)
    return type(v) == "number" and v == v and v ~= math_huge and v ~= -math_huge
end

local function ClampInt(v, lo, hi)
    local iv = math_floor(v)
    if iv < lo then
        return lo
    end
    if iv > hi then
        return hi
    end
    return iv
end

local function ParseGenParameters(GLOBAL)
    local rawget = GLOBAL.rawget
    local pcall = GLOBAL.pcall
    local gen_str = rawget(GLOBAL, "GEN_PARAMETERS")
    if type(gen_str) ~= "string" or gen_str == "" then
        return "", nil
    end

    local json = rawget(GLOBAL, "json")
    if type(json) ~= "table" or type(json.decode) ~= "function" then
        return "", nil
    end

    local ok, params = pcall(json.decode, gen_str)
    if not ok or type(params) ~= "table" then
        return "", nil
    end

    local level_type = string.lower(tostring(params.level_type or ""))
    return level_type, params.current_level
end

local function SetOrAppendOverride(overrides, key, value)
    if type(overrides) ~= "table" then
        return
    end
    for i = 1, #overrides do
        local entry = overrides[i]
        if type(entry) == "table" and entry[1] == key then
            entry[2] = value
            return
        end
    end
    table_insert(overrides, { key, value })
end

local function IsInvalidCoord(x, y, w, h)
    if not IsFiniteNumber(x) or not IsFiniteNumber(y) then
        return true
    end
    if not IsFiniteNumber(w) or not IsFiniteNumber(h) or w <= 0 or h <= 0 then
        return false
    end
    if x < 0 or y < 0 then
        return true
    end
    local ix = math_floor(x)
    local iy = math_floor(y)
    return ix >= w or iy >= h
end

local function ComputeMinMax(list)
    if type(list) ~= "table" or #list == 0 then
        return nil, nil
    end
    local lo = list[1]
    local hi = list[1]
    for i = 2, #list do
        local v = list[i]
        if type(v) == "number" then
            if type(lo) ~= "number" or v < lo then
                lo = v
            end
            if type(hi) ~= "number" or v > hi then
                hi = v
            end
        end
    end
    return lo, hi
end

local function CellKey(cx, cy)
    return cy * 10000 + cx
end

local function CollectNodesTiles(ws, nodes, w, h, get_points_fn)
    local tile_set = {}
    local tile_xs = {}
    local tile_ys = {}
    local count = 0
    local min_x, max_x = w, -1
    local min_y, max_y = h, -1

    if type(nodes) ~= "table" then
        return tile_set, tile_xs, tile_ys, 0, min_x, max_x, min_y, max_y
    end

    for i = 1, #nodes do
        local node_id = nodes[i]
        if node_id ~= nil then
            local px, py = get_points_fn(ws, node_id)
            if type(px) == "table" and type(py) == "table" then
                local n = math_min(#px, #py)
                for j = 1, n do
                    local raw_x = px[j]
                    local raw_y = py[j]
                    if IsFiniteNumber(raw_x) and IsFiniteNumber(raw_y) then
                        local ix = math_floor(raw_x)
                        local iy = math_floor(raw_y)
                        if ix >= 0 and ix < w and iy >= 0 and iy < h then
                            local k = iy * w + ix
                            if not tile_set[k] then
                                tile_set[k] = true
                                count = count + 1
                                tile_xs[count] = ix
                                tile_ys[count] = iy
                                if ix < min_x then min_x = ix end
                                if ix > max_x then max_x = ix end
                                if iy < min_y then min_y = iy end
                                if iy > max_y then max_y = iy end
                            end
                        end
                    end
                end
            end
        end
    end

    return tile_set, tile_xs, tile_ys, count, min_x, max_x, min_y, max_y
end

local function FindConnectedComponents(cell_map, cell_list)
    local visited = {}
    local comps = {}

    for i = 1, #cell_list do
        local start = cell_list[i]
        local skey = start.key
        if not visited[skey] then
            local comp = {}
            local queue = { start }
            local qhead = 1
            local qtail = 1
            visited[skey] = true

            while qhead <= qtail do
                local cur = queue[qhead]
                qhead = qhead + 1
                comp[#comp + 1] = cur

                for d = 1, 4 do
                    local dir = FOUR_DIRS[d]
                    local nkey = CellKey(cur.cx + dir.dx, cur.cy + dir.dy)
                    local nb = cell_map[nkey]
                    if nb ~= nil and not visited[nkey] then
                        visited[nkey] = true
                        qtail = qtail + 1
                        queue[qtail] = nb
                    end
                end
            end

            comps[#comps + 1] = comp
        end
    end

    table_sort(comps, function(a, b)
        return #a > #b
    end)

    return comps
end

-- ============================================================================
-- 纯 Lua 边界安全 MetaMaze 生成器（替代 C++ WorldSim:GetPointsForMetaMaze）
-- 1. 每个 8x8 房间原点严格限制在 [2, w-10] × [2, h-10]，保证房间内所有格子
--    与实体绝对处于 [0, w-1] × [0, h-1] 内（同时兼容 Vanilla/RoG/SW/Hamlet）。
-- 2. 仅保留最大 4-连通分量，并用 Growing-Tree 迷宫 + 少量环路赋予合法出口掩码
--    （1..15），死胡同房间置为负数以生成 bosses 房间，完全还原原版远古遗迹结构。
-- ============================================================================
local function BuildSafeMetaMaze(ws, nodes, w, h, get_points_fn)
    local CELL_SIZE = 8
    local SAFE_MIN = 2
    local max_gx = w - 10
    local max_gy = h - 10

    if max_gx < SAFE_MIN or max_gy < SAFE_MIN then
        return {}, {}, {}
    end

    local tile_set, _, _, tile_count, min_x, max_x, min_y, max_y =
        CollectNodesTiles(ws, nodes, w, h, get_points_fn)
    if tile_count == 0 then
        return {}, {}, {}
    end

    local origin_x = ClampInt(min_x, SAFE_MIN, max_gx)
    local origin_y = ClampInt(min_y, SAFE_MIN, max_gy)
    local limit_x = math_min(max_gx, max_x)
    local limit_y = math_min(max_gy, max_y)

    -- 扫描候选 8x8 网格并统计与节点地块的重合度（0..64）
    local raw_cells = {}
    local cx = 0
    local gx = origin_x
    while gx <= limit_x do
        local cy = 0
        local gy = origin_y
        while gy <= limit_y do
            local overlap = 0
            for oy = 0, CELL_SIZE - 1 do
                local row_base = (gy + oy) * w + gx
                for ox = 0, CELL_SIZE - 1 do
                    if tile_set[row_base + ox] then
                        overlap = overlap + 1
                    end
                end
            end
            if overlap > 0 then
                raw_cells[#raw_cells + 1] = {
                    cx = cx,
                    cy = cy,
                    gx = gx,
                    gy = gy,
                    key = CellKey(cx, cy),
                    overlap = overlap,
                }
            end
            cy = cy + 1
            gy = origin_y + cy * CELL_SIZE
        end
        cx = cx + 1
        gx = origin_x + cx * CELL_SIZE
    end

    if #raw_cells == 0 then
        return {}, {}, {}
    end

    -- 优先选取重合度 >= 50% (32/64) 的房间，若房间数不足则渐进放宽阈值
    local thresholds = { 32, 16, 1 }
    local selected_list = nil
    local selected_map = nil
    for t = 1, #thresholds do
        local min_ov = thresholds[t]
        local list = {}
        local map = {}
        for i = 1, #raw_cells do
            local c = raw_cells[i]
            if c.overlap >= min_ov then
                list[#list + 1] = c
                map[c.key] = c
            end
        end
        if #list >= 2 or (t == #thresholds and #list >= 1) then
            selected_list = list
            selected_map = map
            break
        end
    end

    if not selected_list or #selected_list == 0 then
        return {}, {}, {}
    end

    local comps = FindConnectedComponents(selected_map, selected_list)
    local main_comp = comps[1]
    if not main_comp or #main_comp == 0 then
        return {}, {}, {}
    end

    -- 重建仅含主连通分量的查找表并初始化出口状态
    local comp_map = {}
    for i = 1, #main_comp do
        local cell = main_comp[i]
        cell.visited = false
        cell.exits = { [1] = false, [2] = false, [4] = false, [8] = false }
        comp_map[cell.key] = cell
    end

    -- Growing-Tree 4-向迷宫挖掘（75% 最新节点 + 25% 随机节点）
    local start_cell = main_comp[math_random(1, #main_comp)]
    start_cell.visited = true
    local active = { start_cell }

    while #active > 0 do
        local pick_idx = (math_random() < 0.75) and #active or math_random(1, #active)
        local cur = active[pick_idx]

        local unvisited = {}
        for d = 1, 4 do
            local dir = FOUR_DIRS[d]
            local nb = comp_map[CellKey(cur.cx + dir.dx, cur.cy + dir.dy)]
            if nb ~= nil and not nb.visited then
                unvisited[#unvisited + 1] = { cell = nb, dir = dir }
            end
        end

        if #unvisited > 0 then
            local choice = unvisited[math_random(1, #unvisited)]
            local nb = choice.cell
            local dir = choice.dir
            cur.exits[dir.bit] = true
            nb.exits[dir.opp] = true
            nb.visited = true
            active[#active + 1] = nb
        else
            table_remove(active, pick_idx)
        end
    end

    -- 适量开放约 12% 额外连通边，还原原版战车区/猴区街区的自然回环
    for i = 1, #main_comp do
        local cur = main_comp[i]
        for d = 1, 2 do -- 仅检查 NORTH(1) 与 EAST(2) 避免重复
            local dir = FOUR_DIRS[d]
            if not cur.exits[dir.bit] then
                local nb = comp_map[CellKey(cur.cx + dir.dx, cur.cy + dir.dy)]
                if nb ~= nil and math_random() < 0.12 then
                    cur.exits[dir.bit] = true
                    nb.exits[dir.opp] = true
                end
            end
        end
    end

    local xs = {}
    local ys = {}
    local types = {}
    for i = 1, #main_comp do
        local cell = main_comp[i]
        local e = cell.exits
        local mask = (e[1] and 1 or 0) + (e[2] and 2 or 0) + (e[4] and 4 or 0) + (e[8] and 8 or 0)
        if mask == 0 then
            mask = 15 -- 单格分量兜底为 FOUR_WAY，确保 MAZE_CELL_EXITS_INV 永不越界
        end
        local cell_type = DEAD_END_MASKS[mask] and -mask or mask
        xs[i] = cell.gx
        ys[i] = cell.gy
        types[i] = cell_type
    end

    return xs, ys, types
end

-- ============================================================================
-- 纯 Lua 边界安全迷宫生成器（替代 C++ WorldSim:RunMaze，用于 TheLabyrinth）
-- 1. 清除 nodes 内地块为 IMPASSABLE，在 [3, w-5] × [3, h-5] 安全区内以 4 格步长
--    挖掘 2×2 宽的 GROUND.BRICK Growing-Tree 迷宫。
-- 2. 自动桥接因狭窄地形裂开的局部子块，并将各 BGLabyrinth 节点中心与最近走廊
--    连结（仅在 nodes 内部短距补齐 1~2 格断口），大幅降低远古断连重试率。
-- 3. 死胡同返回 xs = gx - 1, ys = gy - 1, type = 0，使 forest_map.lua 的
--    (xs + 1.5, ys + 1.5) 精准落在 2×2 砖块正中心生成远古守护箱（pandoraschest）。
-- ============================================================================
local function BuildSafeLabyrinthMaze(ws, val, nodes, w, h, funcs, tiles)
    local STEP = 4
    local SAFE_MIN = 3
    local max_gx = w - 5
    local max_gy = h - 5

    if max_gx < SAFE_MIN or max_gy < SAFE_MIN then
        return {}, {}, {}
    end

    local tile_set, tile_xs, tile_ys, tile_count, min_x, max_x, min_y, max_y =
        CollectNodesTiles(ws, nodes, w, h, funcs.get_points)
    if tile_count == 0 then
        return {}, {}, {}
    end

    local impassable = tiles.impassable
    local brick = tiles.brick
    local underground = tiles.underground
    local set_tile = funcs.set_tile
    local get_tile = funcs.get_tile

    -- 1. 清除本迷宫任务的所有地块为虚空（仅清除 tile_set，绝不破坏相邻房间）
    for i = 1, tile_count do
        set_tile(ws, tile_xs[i], tile_ys[i], impassable)
    end

    local painted = {}
    local function PaintBrickSafe(tx, ty)
        if tx < 2 or tx > w - 3 or ty < 2 or ty > h - 3 then
            return false
        end
        local k = ty * w + tx
        if not tile_set[k] then
            local cur = get_tile(ws, tx, ty)
            -- 保护相邻非迷宫房间（如 LabyrinthGuarden / RuinsStart）的原有可行走地面
            if type(cur) == "number" and cur > impassable and cur < underground then
                return false
            end
        end
        set_tile(ws, tx, ty, brick)
        painted[k] = true
        return true
    end

    local function PaintBlock2x2(bx, by)
        PaintBrickSafe(bx, by)
        PaintBrickSafe(bx + 1, by)
        PaintBrickSafe(bx, by + 1)
        PaintBrickSafe(bx + 1, by + 1)
    end

    local function PaintBridgeL(x1, y1, x2, y2)
        local cx = ClampInt(x1, 2, w - 4)
        local cy = ClampInt(y1, 2, h - 4)
        local tx = ClampInt(x2, 2, w - 4)
        local ty = ClampInt(y2, 2, h - 4)
        PaintBlock2x2(cx, cy)
        while cx ~= tx do
            local step = (tx > cx) and math_min(2, tx - cx) or -math_min(2, cx - tx)
            cx = cx + step
            PaintBlock2x2(cx, cy)
        end
        while cy ~= ty do
            local step = (ty > cy) and math_min(2, ty - cy) or -math_min(2, cy - ty)
            cy = cy + step
            PaintBlock2x2(cx, cy)
        end
    end

    -- 2. 在 4 格晶格上收集候选 2×2 迷宫格
    local origin_x = ClampInt(min_x, SAFE_MIN, max_gx)
    local origin_y = ClampInt(min_y, SAFE_MIN, max_gy)
    local limit_x = math_min(max_gx, max_x)
    local limit_y = math_min(max_gy, max_y)

    local cell_list = {}
    local cell_map = {}
    local cx = 0
    local gx = origin_x
    while gx <= limit_x do
        local cy = 0
        local gy = origin_y
        while gy <= limit_y do
            local hits = 0
            if tile_set[gy * w + gx] then hits = hits + 1 end
            if tile_set[gy * w + gx + 1] then hits = hits + 1 end
            if tile_set[(gy + 1) * w + gx] then hits = hits + 1 end
            if tile_set[(gy + 1) * w + gx + 1] then hits = hits + 1 end
            if hits >= 1 then
                local cell = {
                    cx = cx,
                    cy = cy,
                    gx = gx,
                    gy = gy,
                    key = CellKey(cx, cy),
                    visited = false,
                    degree = 0,
                }
                cell_list[#cell_list + 1] = cell
                cell_map[cell.key] = cell
            end
            cy = cy + 1
            gy = origin_y + cy * STEP
        end
        cx = cx + 1
        gx = origin_x + cx * STEP
    end

    if #cell_list == 0 then
        return {}, {}, {}
    end

    local comps = FindConnectedComponents(cell_map, cell_list)
    local active_comps = { comps[1] }
    local carved_cells = {}
    for i = 1, #comps[1] do
        carved_cells[#carved_cells + 1] = comps[1][i]
    end

    -- 若迷宫区域在狭窄处分裂为多个局部块，用短砖桥连通距离 <= 16 格的子块
    for c_idx = 2, #comps do
        local sub = comps[c_idx]
        local best_dist = math_huge
        local best_a, best_b = nil, nil
        for i = 1, #carved_cells do
            local a = carved_cells[i]
            for j = 1, #sub do
                local b = sub[j]
                local dist = math_abs(a.gx - b.gx) + math_abs(a.gy - b.gy)
                if dist < best_dist then
                    best_dist = dist
                    best_a = a
                    best_b = b
                end
            end
        end
        if best_a ~= nil and best_b ~= nil and best_dist <= 16 then
            PaintBridgeL(best_a.gx, best_a.gy, best_b.gx, best_b.gy)
            best_a.degree = best_a.degree + 1
            best_b.degree = best_b.degree + 1
            active_comps[#active_comps + 1] = sub
            for j = 1, #sub do
                carved_cells[#carved_cells + 1] = sub[j]
            end
        end
    end

    -- 3. 按 Growing-Tree 4-向算法在每个活跃分量中挖掘 2×2 砖块走廊
    local newest_prob = 0.72
    if type(val) == "number" then
        if val <= 0 then
            newest_prob = 0.88
        elseif val >= 4 then
            newest_prob = 0.55
        end
    end

    for c_idx = 1, #active_comps do
        local comp = active_comps[c_idx]
        local local_map = {}
        for i = 1, #comp do
            local_map[comp[i].key] = comp[i]
        end

        local start_cell = comp[math_random(1, #comp)]
        start_cell.visited = true
        PaintBlock2x2(start_cell.gx, start_cell.gy)
        local active = { start_cell }

        while #active > 0 do
            local pick_idx = (math_random() < newest_prob) and #active or math_random(1, #active)
            local cur = active[pick_idx]

            local unvisited = {}
            for d = 1, 4 do
                local dir = FOUR_DIRS[d]
                local nb = local_map[CellKey(cur.cx + dir.dx, cur.cy + dir.dy)]
                if nb ~= nil and not nb.visited then
                    unvisited[#unvisited + 1] = { cell = nb, dir = dir }
                end
            end

            if #unvisited > 0 then
                local choice = unvisited[math_random(1, #unvisited)]
                local nb = choice.cell
                nb.visited = true
                cur.degree = cur.degree + 1
                nb.degree = nb.degree + 1

                local mid_x = math_floor((cur.gx + nb.gx) / 2)
                local mid_y = math_floor((cur.gy + nb.gy) / 2)
                PaintBlock2x2(mid_x, mid_y)
                PaintBlock2x2(nb.gx, nb.gy)
                active[#active + 1] = nb
            else
                table_remove(active, pick_idx)
            end
        end
    end

    -- 4. 确保每个 BGLabyrinth 节点中心与最近迷宫走廊可靠相接（仅短距补齐，不破坏迷宫路径）
    if type(funcs.get_site) == "function" then
        for i = 1, #nodes do
            local sx, sy = funcs.get_site(ws, nodes[i])
            if IsFiniteNumber(sx) and IsFiniteNumber(sy) then
                local ix = ClampInt(sx, 2, w - 4)
                local iy = ClampInt(sy, 2, h - 4)
                if tile_set[iy * w + ix] and not painted[iy * w + ix] then
                    local best_dist = math_huge
                    local best_cell = nil
                    for j = 1, #carved_cells do
                        local c = carved_cells[j]
                        local dist = math_abs(c.gx - ix) + math_abs(c.gy - iy)
                        if dist < best_dist then
                            best_dist = dist
                            best_cell = c
                        end
                    end
                    if best_cell ~= nil and best_dist <= 10 then
                        PaintBridgeL(ix, iy, best_cell.gx, best_cell.gy)
                        if best_dist >= 2 then
                            best_cell.degree = best_cell.degree + 1
                        end
                    end
                end
            end
        end
    end

    -- 5. 收集死胡同（degree == 1）作为远古守护箱（pandoraschest）刷新点
    local xs = {}
    local ys = {}
    local types = {}
    for i = 1, #carved_cells do
        local c = carved_cells[i]
        if c.degree == 1 then
            local gx0, gy0 = c.gx, c.gy
            -- 仅在 2×2 砖块全部落地成功时返回宝箱点，确保不落入虚空
            if painted[gy0 * w + gx0]
                and painted[gy0 * w + gx0 + 1]
                and painted[(gy0 + 1) * w + gx0]
                and painted[(gy0 + 1) * w + gx0 + 1]
            then
                local idx = #xs + 1
                xs[idx] = gx0 - 1
                ys[idx] = gy0 - 1
                types[idx] = 0
            end
        end
    end

    return xs, ys, types
end

-- ============================================================================
-- 纯 Lua 边界安全画桥回退（仅当 DrawCellLine 任一节点贴近边界时启用）
-- ============================================================================
local function DrawSafeCellLineLua(ws, x1, y1, x2, y2, tile, w, h, set_tile)
    local ix1 = ClampInt(x1, 2, w - 3)
    local iy1 = ClampInt(y1, 2, h - 3)
    local ix2 = ClampInt(x2, 2, w - 3)
    local iy2 = ClampInt(y2, 2, h - 3)

    local dx = math_abs(ix2 - ix1)
    local dy = math_abs(iy2 - iy1)
    local sx = (ix1 < ix2) and 1 or -1
    local sy = (iy1 < iy2) and 1 or -1
    local err = dx - dy

    local x, y = ix1, iy1
    local steps = 0
    local max_steps = (w + h) * 2
    while steps < max_steps do
        steps = steps + 1
        for ox = 0, 1 do
            for oy = 0, 1 do
                local px = x + ox
                local py = y + oy
                if px >= 1 and px < w - 1 and py >= 1 and py < h - 1 then
                    set_tile(ws, px, py, tile)
                end
            end
        end
        if x == ix2 and y == iy2 then
            break
        end
        local e2 = 2 * err
        if e2 > -dy then
            err = err - dy
            x = x + sx
        end
        if e2 < dx then
            err = err + dx
            y = y + sy
        end
    end
end

function CaveFix.Init(env, cfg)
    local GLOBAL = env.GLOBAL
    local rawget = GLOBAL.rawget
    local rawset = GLOBAL.rawset
    local getmetatable = GLOBAL.getmetatable

    local ruins_world_size = cfg and cfg.ruins_world_size or "small"
    if not VALID_RUINS_SIZES[ruins_world_size] then
        ruins_world_size = "small"
    end
    local diag_log = (cfg == nil) or (cfg.diag_log ~= false)

    local level_type, current_level = ParseGenParameters(GLOBAL)
    local is_cave = (level_type == "cave")

    local function DiagPrint(...)
        if diag_log then
            print("[vanilla_bugfixes]", ...)
        end
    end

    -- ========================================================================
    -- 1. 关卡预初始化：修复 CAVE_LEVEL_1 / CAVE_LEVEL_2 覆盖参数
    -- ========================================================================
    env.AddLevelPreInit("CAVE_LEVEL_1", function(level)
        if type(level) ~= "table" then
            return
        end
        if type(level.overrides) ~= "table" then
            level.overrides = {}
        end
        -- 还原 Vanilla/RoG 行为：洞穴中不运行 DrawRoads
        SetOrAppendOverride(level.overrides, "roads", "never")
        DiagPrint("Applied CAVE_LEVEL_1 overrides: roads=never")
    end)

    env.AddLevelPreInit("CAVE_LEVEL_2", function(level)
        if type(level) ~= "table" then
            return
        end
        if type(level.overrides) ~= "table" then
            level.overrides = {}
        end
        -- 还原 Vanilla/RoG 行为：洞穴中不运行 DrawRoads
        SetOrAppendOverride(level.overrides, "roads", "never")
        -- 调整远古地图尺寸（默认由 "tiny"(150) 放宽至 "small"(250)）
        SetOrAppendOverride(level.overrides, "world_size", ruins_world_size)
        DiagPrint("Applied CAVE_LEVEL_2 overrides: roads=never, world_size=" .. tostring(ruins_world_size))
    end)

    -- ========================================================================
    -- 2. WorldSim 原型防护（全局越界保护 + 洞穴迷宫纯 Lua 安全替代 + 留边回退）
    -- ========================================================================
    local ws = rawget(GLOBAL, "WorldSim")
    if ws == nil then
        return
    end
    local ws_mt = getmetatable(ws)
    local ws_idx = ws_mt ~= nil and (type(ws_mt.__index) == "table" and ws_mt.__index or ws_mt) or nil
    if type(ws_idx) ~= "table" then
        print("[vanilla_bugfixes] WARNING: WorldSim metatable table not accessible; skipping native hooks")
        return
    end

    if rawget(ws_idx, "_vbf_cave_worldgen_hooked") then
        return
    end
    rawset(ws_idx, "_vbf_cave_worldgen_hooked", true)

    local orig_get_world_size = rawget(ws_idx, "GetWorldSize")
    local orig_set_tile = rawget(ws_idx, "SetTile")
    local orig_reserve_tile = rawget(ws_idx, "ReserveTile")
    local orig_get_tile = rawget(ws_idx, "GetTile")
    local orig_get_visual_tile = rawget(ws_idx, "GetVisualTileAtPosition")
    local orig_reserve_space = rawget(ws_idx, "ReserveSpace")
    local orig_convert_to_tile_map = rawget(ws_idx, "ConvertToTileMap")
    local orig_run_maze = rawget(ws_idx, "RunMaze")
    local orig_get_meta_maze = rawget(ws_idx, "GetPointsForMetaMaze")
    local orig_draw_cell_line = rawget(ws_idx, "DrawCellLine")
    local orig_reset_all = rawget(ws_idx, "ResetAll")
    local orig_get_points_for_site = rawget(ws_idx, "GetPointsForSite")
    local orig_get_site = rawget(ws_idx, "GetSite")
    local orig_get_site_centroid = rawget(ws_idx, "GetSiteCentroid")
    local orig_get_site_polygon = rawget(ws_idx, "GetSitePolygon")

    local GROUND = rawget(GLOBAL, "GROUND")
    local IMPASSABLE_TILE = (type(GROUND) == "table" and GROUND.IMPASSABLE) or 1
    local BRICK_TILE = (type(GROUND) == "table" and GROUND.BRICK) or 18
    local UNDERGROUND_TILE = (type(GROUND) == "table" and GROUND.UNDERGROUND) or 128

    local oob_counts = {
        SetTile = 0,
        ReserveTile = 0,
        GetTile = 0,
        GetVisualTileAtPosition = 0,
    }
    local border_fallback_count = 0

    local function LogOob(fn_name, x, y, w, h)
        oob_counts[fn_name] = (oob_counts[fn_name] or 0) + 1
        local count = oob_counts[fn_name]
        if count <= 10 or (count % 50 == 0) then
            print(string.format(
                "[vanilla_bugfixes] Blocked OOB WorldSim:%s(x=%s, y=%s) on %sx%s grid (#%d)",
                fn_name, tostring(x), tostring(y), tostring(w), tostring(h), count
            ))
        end
    end

    local function GetSafeWorldSize(self)
        if type(orig_get_world_size) ~= "function" then
            return nil, nil
        end
        return orig_get_world_size(self)
    end

    local hooked_methods = {}

    -- 2.1 TileGrid 写操作越界保护：SetTile & ReserveTile（对全模式安全生效）
    if type(orig_set_tile) == "function" then
        table_insert(hooked_methods, "SetTile")
        rawset(ws_idx, "SetTile", function(self, x, y, ...)
            local w, h = GetSafeWorldSize(self)
            if IsInvalidCoord(x, y, w, h) then
                LogOob("SetTile", x, y, w, h)
                return
            end
            return orig_set_tile(self, x, y, ...)
        end)
    end

    if type(orig_reserve_tile) == "function" then
        table_insert(hooked_methods, "ReserveTile")
        rawset(ws_idx, "ReserveTile", function(self, x, y, ...)
            local w, h = GetSafeWorldSize(self)
            if IsInvalidCoord(x, y, w, h) then
                LogOob("ReserveTile", x, y, w, h)
                return
            end
            return orig_reserve_tile(self, x, y, ...)
        end)
    end

    -- 2.2 TileGrid 读操作越界保护：GetTile & GetVisualTileAtPosition
    if type(orig_get_tile) == "function" then
        table_insert(hooked_methods, "GetTile")
        rawset(ws_idx, "GetTile", function(self, x, y, ...)
            local w, h = GetSafeWorldSize(self)
            if IsInvalidCoord(x, y, w, h) then
                LogOob("GetTile", x, y, w, h)
                return IMPASSABLE_TILE
            end
            return orig_get_tile(self, x, y, ...)
        end)
    end

    if type(orig_get_visual_tile) == "function" then
        table_insert(hooked_methods, "GetVisualTileAtPosition")
        rawset(ws_idx, "GetVisualTileAtPosition", function(self, x, y, ...)
            local w, h = GetSafeWorldSize(self)
            if IsInvalidCoord(x, y, w, h) then
                LogOob("GetVisualTileAtPosition", x, y, w, h)
                return IMPASSABLE_TILE
            end
            return orig_get_visual_tile(self, x, y, ...)
        end)
    end

    -- 以下逻辑仅在洞穴/远古生成期间启用，绝不干扰地表、海难、火山与哈姆雷特
    if not is_cave then
        return
    end

    -- 2.3 洞穴静态布局留边回退：DLC0002/0003 强加 border=1 放不下时自动回退 border=0
    if type(orig_reserve_space) == "function" then
        table_insert(hooked_methods, "ReserveSpace")
        rawset(ws_idx, "ReserveSpace", function(self, node_id, size, start_mask, fill_mask, layout_position, a6, a7, ...)
            local rcx, rcy = orig_reserve_space(self, node_id, size, start_mask, fill_mask, layout_position, a6, a7, ...)
            if rcx == nil and type(a6) == "number" and a6 > 0 then
                rcx, rcy = orig_reserve_space(self, node_id, size, start_mask, fill_mask, layout_position, 0, a7, ...)
                if rcx ~= nil then
                    border_fallback_count = border_fallback_count + 1
                    DiagPrint(string.format(
                        "ReserveSpace fallback (border %s -> 0) rescued node=%s size=%s (#%d)",
                        tostring(a6), tostring(node_id), tostring(size), border_fallback_count
                    ))
                end
            end
            return rcx, rcy
        end)
    end

    -- 2.4 纯 Lua 边界安全 GetPointsForMetaMaze（彻底绕过 C++ TileGrid.h(59) 崩溃）
    if type(orig_get_meta_maze) == "function" and type(orig_get_points_for_site) == "function" then
        table_insert(hooked_methods, "GetPointsForMetaMaze(LuaSafe)")
        rawset(ws_idx, "GetPointsForMetaMaze", function(self, nodes)
            local ncount = type(nodes) == "table" and #nodes or 0
            local w, h = GetSafeWorldSize(self)
            if not IsFiniteNumber(w) or not IsFiniteNumber(h) or w < 16 or h < 16 then
                DiagPrint("Safe GetPointsForMetaMaze skipped: invalid grid size", tostring(w), tostring(h))
                return {}, {}, {}
            end
            local xs, ys, types = BuildSafeMetaMaze(self, nodes, math_floor(w), math_floor(h), orig_get_points_for_site)
            local xmin, xmax = ComputeMinMax(xs)
            local ymin, ymax = ComputeMinMax(ys)
            DiagPrint(string.format(
                "Safe GetPointsForMetaMaze done (nodes=%d, pts=%d, x=[%s..%s], y=[%s..%s], grid=%dx%d)",
                ncount, #xs, tostring(xmin), tostring(xmax), tostring(ymin), tostring(ymax),
                math_floor(w), math_floor(h)
            ))
            return xs, ys, types
        end)
    end

    -- 2.5 纯 Lua 边界安全 RunMaze（彻底规避同源 C++ maze.cpp 越界与 0 点空迷宫问题）
    if type(orig_run_maze) == "function"
        and type(orig_get_points_for_site) == "function"
        and type(orig_set_tile) == "function"
        and type(orig_get_tile) == "function"
    then
        table_insert(hooked_methods, "RunMaze(LuaSafe)")
        local maze_funcs = {
            get_points = orig_get_points_for_site,
            get_site = orig_get_site,
            set_tile = orig_set_tile,
            get_tile = orig_get_tile,
        }
        local maze_tiles = {
            impassable = IMPASSABLE_TILE,
            brick = BRICK_TILE,
            underground = UNDERGROUND_TILE,
        }
        rawset(ws_idx, "RunMaze", function(self, mazetype, val, nodes)
            local ncount = type(nodes) == "table" and #nodes or 0
            local w, h = GetSafeWorldSize(self)
            if not IsFiniteNumber(w) or not IsFiniteNumber(h) or w < 16 or h < 16 then
                DiagPrint("Safe RunMaze skipped: invalid grid size", tostring(w), tostring(h))
                return {}, {}, {}
            end
            local xs, ys, types = BuildSafeLabyrinthMaze(
                self, val, nodes, math_floor(w), math_floor(h), maze_funcs, maze_tiles
            )
            local xmin, xmax = ComputeMinMax(xs)
            local ymin, ymax = ComputeMinMax(ys)
            DiagPrint(string.format(
                "Safe RunMaze done (nodes=%d, val=%s, chests=%d, x=[%s..%s], y=[%s..%s], grid=%dx%d)",
                ncount, tostring(val), #xs, tostring(xmin), tostring(xmax), tostring(ymin), tostring(ymax),
                math_floor(w), math_floor(h)
            ))
            return xs, ys, types
        end)
    end

    -- 2.6 DrawCellLine 贴边安全预检与纯 Lua 回退
    if type(orig_draw_cell_line) == "function" and type(orig_set_tile) == "function" then
        table_insert(hooked_methods, "DrawCellLine(Guarded)")

        local function IsNodeSafeForNativeLine(self, node_id, w, h)
            local margin = 4
            if type(orig_get_site) == "function" then
                local sx, sy = orig_get_site(self, node_id)
                if not IsFiniteNumber(sx) or not IsFiniteNumber(sy) then
                    return false
                end
                if sx < margin or sx > w - 1 - margin or sy < margin or sy > h - 1 - margin then
                    return false
                end
            end
            if type(orig_get_site_polygon) == "function" then
                local px, py = orig_get_site_polygon(self, node_id)
                if type(px) == "table" and type(py) == "table" then
                    local n = math_min(#px, #py)
                    for i = 1, n do
                        local vx, vy = px[i], py[i]
                        if not IsFiniteNumber(vx) or not IsFiniteNumber(vy)
                            or vx < 2 or vx > w - 3 or vy < 2 or vy > h - 3
                        then
                            return false
                        end
                    end
                end
            end
            return true
        end

        local function GetNodeAnchor(self, node_id)
            if type(orig_get_site_centroid) == "function" then
                local cx, cy = orig_get_site_centroid(self, node_id)
                if IsFiniteNumber(cx) and IsFiniteNumber(cy) then
                    return cx, cy
                end
            end
            if type(orig_get_site) == "function" then
                local sx, sy = orig_get_site(self, node_id)
                if IsFiniteNumber(sx) and IsFiniteNumber(sy) then
                    return sx, sy
                end
            end
            return nil, nil
        end

        rawset(ws_idx, "DrawCellLine", function(self, n1, n2, conn_type, tile, ...)
            local w, h = GetSafeWorldSize(self)
            if IsFiniteNumber(w) and IsFiniteNumber(h) and w >= 16 and h >= 16 then
                local iw, ih = math_floor(w), math_floor(h)
                if not IsNodeSafeForNativeLine(self, n1, iw, ih)
                    or not IsNodeSafeForNativeLine(self, n2, iw, ih)
                then
                    local x1, y1 = GetNodeAnchor(self, n1)
                    local x2, y2 = GetNodeAnchor(self, n2)
                    if x1 ~= nil and x2 ~= nil then
                        DiagPrint("DrawCellLine edge fallback (LuaSafe):", tostring(n1), "->", tostring(n2))
                        DrawSafeCellLineLua(self, x1, y1, x2, y2, tile or BRICK_TILE, iw, ih, orig_set_tile)
                    else
                        DiagPrint("DrawCellLine skipped invalid nodes:", tostring(n1), "->", tostring(n2))
                    end
                    return
                end
            end
            DiagPrint("DrawCellLine:", tostring(n1), "->", tostring(n2))
            return orig_draw_cell_line(self, n1, n2, conn_type, tile, ...)
        end)
    end

    DiagPrint(string.format(
        "Cave worldgen fix v1.1.0 active (level_type=%s, current_level=%s, ruins_world_size=%s, hooks=%s)",
        tostring(level_type), tostring(current_level), tostring(ruins_world_size),
        table_concat(hooked_methods, ",")
    ))

    -- 2.7 洞穴生成关键步骤诊断日志
    if diag_log then
        if type(orig_convert_to_tile_map) == "function" then
            rawset(ws_idx, "ConvertToTileMap", function(self, ...)
                local ret = orig_convert_to_tile_map(self, ...)
                local w, h = GetSafeWorldSize(self)
                DiagPrint("ConvertToTileMap -> actual grid size:", tostring(w), "x", tostring(h))
                return ret
            end)
        end

        if type(orig_reset_all) == "function" then
            rawset(ws_idx, "ResetAll", function(self, ...)
                DiagPrint("WorldSim:ResetAll called (retrying generation)")
                return orig_reset_all(self, ...)
            end)
        end
    end
end

return CaveFix
