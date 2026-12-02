-- ============================================================================
-- worldgen_cave_fix.lua
-- 修复《饥荒：单机版》海难/哈姆雷特兼容分支（DLC0002/DLC0003）下的洞穴与远古
-- 世界生成崩溃及高失败率问题：
--
-- 1. TileGrid 越界防崩溃（TileGrid.h(59): idx < (uint32_t)(mWidth * mHeight)）
--    对 WorldSim:SetTile / ReserveTile / GetTile / GetVisualTileAtPosition 加
--    [0, w-1] x [0, h-1] 边界与 NaN/Inf 防护，阻断越界写入触发的 C++ 断言强退。
-- 2. 还原原版/巨人国洞穴规则
--    - 禁止在洞穴一层/二层执行 DrawRoads（DLC0002/0003 注释了 if prefab ~= "cave"）；
--    - 当 DLC0002/0003 强加的 border = 1 导致 WorldSim:ReserveSpace 放不下
--      RuinsStart / AltarRoom / Barracks / CaveStart 等布局时，自动回退 border = 0。
-- 3. 远古二层地图尺寸调优
--    - 可将 CAVE_LEVEL_2 的 world_size 由极挤的 "tiny"(150) 调整为 "small"(250)，
--      缓解 map_padding=20 挤压导致的大量建筑放不下、断连重试与迷宫贴边风险。
-- ============================================================================

local CaveFix = {}

local VALID_RUINS_SIZES = {
    tiny = true,
    small = true,
    default = true,
}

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
    table.insert(overrides, { key, value })
end

local function IsInvalidCoord(x, y, w, h)
    if type(x) ~= "number" or type(y) ~= "number" then
        return true
    end
    -- NaN or +/-Infinity check
    if x ~= x or y ~= y or x == math.huge or x == -math.huge or y == math.huge or y == -math.huge then
        return true
    end
    if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then
        return false
    end
    if x < 0 or y < 0 then
        return true
    end
    local ix = math.floor(x)
    local iy = math.floor(y)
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
    -- 2. WorldSim 原型防护（越界 TileGrid 保护 + 洞穴 ReserveSpace 留边回退）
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

    local GROUND = rawget(GLOBAL, "GROUND")
    local IMPASSABLE_TILE = (type(GROUND) == "table" and GROUND.IMPASSABLE) or 1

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
        table.insert(hooked_methods, "SetTile")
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
        table.insert(hooked_methods, "ReserveTile")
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
        table.insert(hooked_methods, "GetTile")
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
        table.insert(hooked_methods, "GetVisualTileAtPosition")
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
        table.insert(hooked_methods, "ReserveSpace")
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

    DiagPrint(string.format(
        "Cave worldgen fix active (level_type=%s, current_level=%s, ruins_world_size=%s, hooks=%s)",
        tostring(level_type), tostring(current_level), tostring(ruins_world_size),
        table.concat(hooked_methods, ",")
    ))

    -- 2.4 洞穴生成关键步骤诊断日志（便于确认地图实际尺寸与迷宫坐标边界）
    if diag_log then
        if type(orig_convert_to_tile_map) == "function" then
            rawset(ws_idx, "ConvertToTileMap", function(self, ...)
                local ret = orig_convert_to_tile_map(self, ...)
                local w, h = GetSafeWorldSize(self)
                DiagPrint("ConvertToTileMap -> actual grid size:", tostring(w), "x", tostring(h))
                return ret
            end)
        end

        if type(orig_run_maze) == "function" then
            rawset(ws_idx, "RunMaze", function(self, mazetype, val, nodes, ...)
                local ncount = type(nodes) == "table" and #nodes or 0
                DiagPrint("RunMaze start (nodes=" .. tostring(ncount) .. ", val=" .. tostring(val) .. ")")
                local xs, ys, types = orig_run_maze(self, mazetype, val, nodes, ...)
                local xmin, xmax = ComputeMinMax(xs)
                local ymin, ymax = ComputeMinMax(ys)
                DiagPrint(string.format(
                    "RunMaze done (pts=%s, x=[%s..%s], y=[%s..%s])",
                    tostring(type(xs) == "table" and #xs or 0),
                    tostring(xmin), tostring(xmax), tostring(ymin), tostring(ymax)
                ))
                return xs, ys, types
            end)
        end

        if type(orig_get_meta_maze) == "function" then
            rawset(ws_idx, "GetPointsForMetaMaze", function(self, nodes, ...)
                local ncount = type(nodes) == "table" and #nodes or 0
                DiagPrint("GetPointsForMetaMaze start (nodes=" .. tostring(ncount) .. ")")
                local xs, ys, types = orig_get_meta_maze(self, nodes, ...)
                local xmin, xmax = ComputeMinMax(xs)
                local ymin, ymax = ComputeMinMax(ys)
                local w, h = GetSafeWorldSize(self)
                DiagPrint(string.format(
                    "GetPointsForMetaMaze done (pts=%s, x=[%s..%s], y=[%s..%s], grid=%sx%s)",
                    tostring(type(xs) == "table" and #xs or 0),
                    tostring(xmin), tostring(xmax), tostring(ymin), tostring(ymax),
                    tostring(w), tostring(h)
                ))
                return xs, ys, types
            end)
        end

        if type(orig_draw_cell_line) == "function" then
            rawset(ws_idx, "DrawCellLine", function(self, n1, n2, conn_type, tile, ...)
                DiagPrint("DrawCellLine:", tostring(n1), "->", tostring(n2))
                return orig_draw_cell_line(self, n1, n2, conn_type, tile, ...)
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
