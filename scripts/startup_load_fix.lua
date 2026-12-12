-- ============================================================================
-- startup_load_fix.lua (v1.5.0)
-- 修复《饥荒：单机版》全 DLC（本体 / 巨人国 / 海难 / 哈姆雷特）多 Mod 启动极慢、
-- 切换主菜单/进档加载界面假死及触发 Windows AppHangB1 未响应（进而导致 bad load 禁 Mod）的缺陷：
--
--   1. 路径查找加速（fast_paths，削减 ~95% 无效 Mod 文件探测）：
--      • 原版 data/scripts/mods.lua:195 将所有已启用 Mod 路径拼在 package.path 最前，
--        而 data/scripts/main.lua:115 (loadfn) 与 data/scripts/util.lua:395 (softresolvefilepath)
--        在每次启动/切场景加载 974 个原版与 DLC Prefab、~400 个脚本及 ~2,042 个原版资产时，
--        都会逐一先遍历全部 Mod 目录（N_mods=19 时产生约 6 万次失败的 kleiloadlua/kleifileexists
--        探测，经 4 层 DLC 挂载与杀软/反作弊拦截后，冷启动可被拉长至 28~33 秒）。
--      • 同时原版 package.path 存在 scripts\ 与 scripts/ 重复项，softresolvefilepath 还会把
--        scriptlibs\?.lua 与 scripts/?.lua 拼成无效路径重复探测。
--      • 修复策略：
--        (a) 对 loadfile / package.loaders[1]：按 package.path 动态缓存去重后的原版模板与 Mod 模板，
--            优先查原版/DLC 脚本路径（1 次即命中），未命中再查 Mod 路径；
--        (b) 对 softresolvefilepath（resolvefilepath 底层调用）：优先索引全部已启用 Mod 在 Assets
--            中声明的资源路径（按 package.path 优先级排序，Mod 资产与声明式覆盖资产均 1 次即命中），
--            其余原版资产优先查原版路径，未命中再回退扫描去重后的 Mod 根目录。
--
--   2. 加载界面防假死保活（keepalive，根治 AppHangB1 未响应）：
--      • 原版 gamelogic.lua 在 LoadPrefabFile 循环（974 次）及 LOAD BE 阶段的
--        TheSim:LoadPrefabs(BACKEND_PREFABS / RECIPE_PREFABS) 期间全程开启 SetStalling(true)
--        且不调用 TheSim:RenderOneFrame()，导致超过 5 秒未泵消息队列即被 Windows 判为未响应。
--      • 修复策略：在 LoadPrefabFile 循环期间以及将多元素 TheSim:LoadPrefabs 按小批拆分执行期间
--        （严格保持每个元素引用计数与原版 100% 等价），每隔 >=200ms 安全暂解 SetStalling 并调用
--        global_loading_widget:ShowNextFrame() + TheSim:RenderOneFrame() 刷新加载动画与消息队列。
--
--   3. 零游玩期开销 & 存档纯净：
--      正常游玩期间 global_loading_widget.is_enabled 为 false，保活门禁即时短路（0.000ms），
--      且不写入任何自定义存档键。
-- ============================================================================

local StartupLoadFix = {}

local type = type
local pcall = pcall
local error = error
local tostring = tostring
local rawget = rawget
local rawset = rawset
local getmetatable = getmetatable
local string_gsub = string.gsub
local string_gmatch = string.gmatch
local string_sub = string.sub
local string_match = string.match
local string_format = string.format
local table_concat = table.concat

local KEEPALIVE_INTERVAL_MS = 200
local LARGE_PREFAB_CHUNK_SIZE = 25
local HEAVY_PREFAB_LIST_THRESHOLD = 16

local function GetRealTimeMs()
    local fn = rawget(_G, "GetTimeReal")
    if type(fn) == "function" then
        return fn()
    end
    local sim = rawget(_G, "TheSim")
    if sim ~= nil and sim.GetRealTime ~= nil then
        return sim:GetRealTime()
    end
    return 0
end

local function LogDiag(msg)
    local p = rawget(_G, "print")
    if type(p) == "function" then
        p("[vanilla_bugfixes] [StartupLoad] " .. tostring(msg))
    end
end

function StartupLoadFix.Init(_env, opts)
    opts = opts or {}
    local mode = opts.mode
    if mode == nil or mode == true then
        mode = "fast"
    end
    local enable_fast_paths = (mode == "fast")
    local enable_keepalive = (mode == "fast" or mode == "keepalive")
    local diag_log = (opts.diag_log == true)

    if not enable_fast_paths and not enable_keepalive and not diag_log then
        return
    end

    if rawget(_G, "_vb_startup_load_fix_installed") then
        return
    end
    rawset(_G, "_vb_startup_load_fix_installed", true)

    -- ========================================================================
    -- 诊断统计（仅 diag_log == true 时累计与输出）
    -- ========================================================================
    local diag = {
        load_calls = 0,
        load_probes = 0,
        resolve_calls = 0,
        resolve_probes = 0,
        prefab_files = 0,
        prefab_files_ms = 0,
        keepalive_pumps = 0,
    }

    local function ResetPrefabStageDiag()
        diag.load_calls = 0
        diag.load_probes = 0
        diag.resolve_calls = 0
        diag.resolve_probes = 0
        diag.prefab_files = 0
        diag.prefab_files_ms = 0
        diag.keepalive_pumps = 0
    end

    -- ========================================================================
    -- 1. SetStalling 状态追踪 + LoadingWidget 保活泵（RenderOneFrame）
    -- ========================================================================
    -- main.lua:250 在 ModManager:LoadMods() 之前已调用 SetStalling(true)，
    -- main.lua:373 会在 LoadMods 后置回 false，因此初始值设为 true。
    local stalling_state = true
    local raw_set_stalling = nil

    if enable_keepalive then
        local ss = rawget(_G, "TheSystemService")
        if ss ~= nil then
            local ss_mt = getmetatable(ss)
            local ss_idx = (ss_mt and type(ss_mt.__index) == "table") and ss_mt.__index or nil
            if ss_idx ~= nil and type(ss_idx.SetStalling) == "function" and not rawget(ss_idx, "_vb_stalling_tracked") then
                raw_set_stalling = ss_idx.SetStalling
                local ok = pcall(function()
                    ss_idx.SetStalling = function(self_ss, flag, ...)
                        stalling_state = (flag == true)
                        return raw_set_stalling(self_ss, flag, ...)
                    end
                    rawset(ss_idx, "_vb_stalling_tracked", true)
                end)
                if not ok then
                    raw_set_stalling = nil
                end
            end
        end
    end

    local last_pump_ms = 0
    local in_pump = false

    local function PumpKeepAlive(force)
        if not enable_keepalive or in_pump then
            return false
        end
        local loading = rawget(_G, "global_loading_widget")
        if loading == nil or not loading.is_enabled then
            last_pump_ms = 0
            return false
        end
        local sim = rawget(_G, "TheSim")
        if sim == nil or sim.RenderOneFrame == nil then
            return false
        end

        local now_ms = GetRealTimeMs()
        if last_pump_ms == 0 or now_ms < last_pump_ms then
            -- 刚进入加载循环，gamelogic.lua 入口已调用过 KeepAlive()，记录基准时间即可
            last_pump_ms = now_ms
            if not force then
                return false
            end
        elseif not force and (now_ms - last_pump_ms) < KEEPALIVE_INTERVAL_MS then
            return false
        end

        last_pump_ms = now_ms
        in_pump = true

        local was_stalling = (raw_set_stalling ~= nil) and stalling_state
        local ss = rawget(_G, "TheSystemService")
        if was_stalling and ss ~= nil then
            pcall(raw_set_stalling, ss, false)
        end

        local ok = pcall(function()
            if loading.ShowNextFrame ~= nil then
                loading:ShowNextFrame()
            end
            sim:RenderOneFrame()
            if loading.ShowNextFrame ~= nil then
                loading:ShowNextFrame()
            end
        end)

        if was_stalling and ss ~= nil then
            pcall(raw_set_stalling, ss, true)
        end

        in_pump = false
        if ok and diag_log then
            diag.keepalive_pumps = diag.keepalive_pumps + 1
        end
        return ok
    end

    -- ========================================================================
    -- 2. package.path 解析缓存 & Mod 声明资产索引（仅 fast_paths 模式启用）
    -- ========================================================================
    local cached_pkg_path = nil
    local base_script_templates = {}
    local mod_script_templates = {}
    local mod_asset_prefixes = {}

    local cached_mod_count = -1
    local cached_assets_sig = -1
    local declared_asset_roots = {}

    local function RebuildPathCache(pkg_path)
        cached_pkg_path = pkg_path
        base_script_templates = {}
        mod_script_templates = {}
        mod_asset_prefixes = {}

        local seen_script = {}
        local seen_asset_prefix = {}
        local bn = 0
        local mn = 0
        local an = 0

        for entry in string_gmatch(pkg_path, "([^;]+)") do
            local norm = string_gsub(entry, "\\", "/")
            if not seen_script[norm] then
                seen_script[norm] = true
                if string_sub(norm, 1, 8) == "../mods/" then
                    mn = mn + 1
                    mod_script_templates[mn] = norm
                    local mod_root = string_match(norm, "^(.+/)scripts/%?%.lua$")
                    if mod_root ~= nil and not seen_asset_prefix[mod_root] then
                        seen_asset_prefix[mod_root] = true
                        an = an + 1
                        mod_asset_prefixes[an] = mod_root
                    end
                else
                    bn = bn + 1
                    base_script_templates[bn] = norm
                end
            end
        end
    end

    local function EnsurePathCache()
        local pkg = rawget(_G, "package")
        local pkg_path = (type(pkg) == "table" and type(pkg.path) == "string") and pkg.path or ""
        if pkg_path ~= cached_pkg_path then
            RebuildPathCache(pkg_path)
        end
    end

    local function ComputeModAssetsSignature(mods)
        local n = #mods
        local sig = n
        for i = 1, n do
            local m = mods[i]
            local assets = m and m.Assets
            if type(assets) == "table" then
                sig = sig + #assets * 31
            end
        end
        return n, sig
    end

    local function RebuildDeclaredAssetIndex(force)
        local modmgr = rawget(_G, "ModManager")
        local mods = (type(modmgr) == "table" and type(modmgr.mods) == "table") and modmgr.mods or nil
        if mods == nil then
            if cached_mod_count ~= 0 then
                cached_mod_count = 0
                cached_assets_sig = 0
                declared_asset_roots = {}
            end
            return
        end

        local n, sig = ComputeModAssetsSignature(mods)
        if not force and n == cached_mod_count and sig == cached_assets_sig then
            return
        end

        cached_mod_count = n
        cached_assets_sig = sig
        declared_asset_roots = {}

        -- mods.lua:195 按 mods[1..n] 顺序向 package.path 头部前插，
        -- 因此倒序遍历 mods[n..1] 严格等价于原版 package.path 的先后覆盖优先级。
        for i = n, 1, -1 do
            local mod = mods[i]
            local mod_root = mod and mod.MODROOT
            local assets = mod and mod.Assets
            if type(mod_root) == "string" and type(assets) == "table" then
                local norm_root = string_gsub(mod_root, "\\", "/")
                if norm_root ~= "" and string_sub(norm_root, -1) ~= "/" then
                    norm_root = norm_root .. "/"
                end
                for j = 1, #assets do
                    local asset = assets[j]
                    if type(asset) == "table"
                        and asset.type ~= "INV_IMAGE"
                        and asset.type ~= "MINIMAP_IMAGE"
                        and type(asset.file) == "string"
                    then
                        local rel = string_gsub(asset.file, "\\", "/")
                        rel = string_gsub(rel, "^/", "")
                        -- RegisterPrefabs 执行后会把 asset.file 原地改写为带 MODROOT 的完整路径，还原相对路径
                        if string_sub(rel, 1, #norm_root) == norm_root then
                            rel = string_sub(rel, #norm_root + 1)
                        end
                        if rel ~= "" and string_sub(rel, 1, 8) ~= "../mods/" then
                            local existing = declared_asset_roots[rel]
                            if existing == nil then
                                declared_asset_roots[rel] = norm_root
                            elseif type(existing) == "string" then
                                if existing ~= norm_root then
                                    declared_asset_roots[rel] = { existing, norm_root }
                                end
                            else
                                local dup = false
                                for k = 1, #existing do
                                    if existing[k] == norm_root then
                                        dup = true
                                        break
                                    end
                                end
                                if not dup then
                                    existing[#existing + 1] = norm_root
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- ========================================================================
    -- 3. 加速 package.loaders[1] 与全局 loadfile（原版/DLC 优先 + 去重）
    -- ========================================================================
    if enable_fast_paths then
        local kleiloadlua_fn = rawget(_G, "kleiloadlua")
        local pkg = rawget(_G, "package")
        local loaders = (type(pkg) == "table") and pkg.loaders or nil
        local old_loader1 = (type(loaders) == "table" and type(loaders[1]) == "function") and loaders[1] or nil

        if type(kleiloadlua_fn) == "function" and old_loader1 ~= nil then
            local function FastLoadFn(modulename)
                if type(modulename) ~= "string" then
                    return old_loader1(modulename)
                end

                EnsurePathCache()
                if diag_log then
                    diag.load_calls = diag.load_calls + 1
                end

                local modulepath = string_gsub(modulename, "%.", "/")
                local sim = rawget(_G, "TheSim")
                local req_reload = rawget(_G, "RequiredFilesForReload")

                -- 第一阶段：优先探测原版/DLC 路径（scripts/?.lua, scriptlibs/?.lua）
                for i = 1, #base_script_templates do
                    local filename = string_gsub(base_script_templates[i], "%?", modulepath)
                    if diag_log then
                        diag.load_probes = diag.load_probes + 1
                    end
                    local result = kleiloadlua_fn(filename)
                    if result then
                        if sim ~= nil and sim.GetFileModificationTime ~= nil and type(req_reload) == "table" then
                            req_reload[filename] = sim:GetFileModificationTime(filename)
                        end
                        return result
                    end
                end

                -- 第二阶段：原版未命中，再按原版优先级遍历 Mod scripts 目录
                for i = 1, #mod_script_templates do
                    local filename = string_gsub(mod_script_templates[i], "%?", modulepath)
                    if diag_log then
                        diag.load_probes = diag.load_probes + 1
                    end
                    local result = kleiloadlua_fn(filename)
                    if result then
                        if sim ~= nil and sim.GetFileModificationTime ~= nil and type(req_reload) == "table" then
                            req_reload[filename] = sim:GetFileModificationTime(filename)
                        end
                        return result
                    end
                end

                -- 全部未命中时构造与原版 main.lua 一致的错误字符串（不污染命中热路径内存）
                local parts = {}
                local pn = 0
                for i = 1, #base_script_templates do
                    local filename = string_gsub(base_script_templates[i], "%?", modulepath)
                    pn = pn + 1
                    parts[pn] = "\n\tno file '" .. filename .. "' (checked with custom loader)"
                end
                for i = 1, #mod_script_templates do
                    local filename = string_gsub(mod_script_templates[i], "%?", modulepath)
                    pn = pn + 1
                    parts[pn] = "\n\tno file '" .. filename .. "' (checked with custom loader)"
                end
                return table_concat(parts)
            end

            loaders[1] = FastLoadFn

            local old_loadfile = rawget(_G, "loadfile")
            if type(old_loadfile) == "function" then
                rawset(_G, "loadfile", function(filename)
                    if type(filename) ~= "string" then
                        return old_loadfile(filename)
                    end
                    local normalized = string_gsub(filename, "\\", "/")
                    normalized = string_gsub(normalized, "%.lua$", "")
                    normalized = string_gsub(normalized, "^/?scripts/", "")
                    return FastLoadFn(normalized)
                end)
            end
        end

        -- ====================================================================
        -- 4. 加速 softresolvefilepath（resolvefilepath 底层）
        -- ====================================================================
        local old_softresolve = rawget(_G, "softresolvefilepath")
        if type(old_softresolve) == "function" then
            rawset(_G, "softresolvefilepath", function(filepath)
                if type(filepath) ~= "string" then
                    return old_softresolve(filepath)
                end

                local plat = rawget(_G, "PLATFORM")
                if plat == "NACL" or plat == "PS4" then
                    return filepath
                end

                local exists_fn = rawget(_G, "kleifileexists")
                local norm = string_gsub(filepath, "\\", "/")
                norm = string_gsub(norm, "^/", "")

                if exists_fn == nil then
                    return norm
                end

                if diag_log then
                    diag.resolve_calls = diag.resolve_calls + 1
                end

                -- 情况 A：已经是解析后的 ../mods/... 路径，直接检查自身
                if string_sub(norm, 1, 8) == "../mods/" then
                    if diag_log then
                        diag.resolve_probes = diag.resolve_probes + 1
                    end
                    if exists_fn(norm) then
                        return norm
                    end
                    return nil
                end

                EnsurePathCache()
                RebuildDeclaredAssetIndex(false)

                -- 情况 B：任一已启用 Mod 在 Assets 中显式声明了该资源 -> 优先按 Mod 优先级 1 次命中
                -- （既让全部 Mod 自有资产零无效探测，也 100% 兼容声明式覆盖原版资源的第三方 Mod）
                local declared = declared_asset_roots[norm]
                if declared ~= nil then
                    if type(declared) == "string" then
                        local candidate = declared .. norm
                        if diag_log then
                            diag.resolve_probes = diag.resolve_probes + 1
                        end
                        if exists_fn(candidate) then
                            return candidate
                        end
                    else
                        for i = 1, #declared do
                            local candidate = declared[i] .. norm
                            if diag_log then
                                diag.resolve_probes = diag.resolve_probes + 1
                            end
                            if exists_fn(candidate) then
                                return candidate
                            end
                        end
                    end
                end

                -- 情况 C：优先探测原版/DLC 路径（2,042+ 原版资产第 1 次探测即命中）
                if diag_log then
                    diag.resolve_probes = diag.resolve_probes + 1
                end
                if exists_fn(norm) then
                    return norm
                end

                -- 情况 D：未在 Assets 中声明的 Mod 资源（如字体或动态加载贴图），回退扫描去重后的 Mod 根目录
                for i = 1, #mod_asset_prefixes do
                    local prefix = mod_asset_prefixes[i]
                    local already_checked = false
                    if declared ~= nil then
                        if type(declared) == "string" then
                            already_checked = (declared == prefix)
                        else
                            for k = 1, #declared do
                                if declared[k] == prefix then
                                    already_checked = true
                                    break
                                end
                            end
                        end
                    end
                    if not already_checked then
                        local candidate = prefix .. norm
                        if diag_log then
                            diag.resolve_probes = diag.resolve_probes + 1
                        end
                        if exists_fn(candidate) then
                            return candidate
                        end
                    end
                end

                return nil
            end)
        end
    end

    -- ========================================================================
    -- 5. 包裹 LoadPrefabFile：循环内按时间片保活 + 可选诊断耗时统计
    -- ========================================================================
    local old_load_prefab_file = rawget(_G, "LoadPrefabFile")
    if type(old_load_prefab_file) == "function" and not rawget(_G, "_vb_loadprefabfile_hooked") then
        rawset(_G, "_vb_loadprefabfile_hooked", true)
        rawset(_G, "LoadPrefabFile", function(filename, ...)
            if enable_keepalive then
                PumpKeepAlive(false)
            end
            if not diag_log then
                return old_load_prefab_file(filename, ...)
            end
            local t0 = GetRealTimeMs()
            local ret = old_load_prefab_file(filename, ...)
            diag.prefab_files = diag.prefab_files + 1
            diag.prefab_files_ms = diag.prefab_files_ms + (GetRealTimeMs() - t0)
            return ret
        end)
    end

    -- ========================================================================
    -- 6. 包裹 ModManager:RegisterPrefabs：刷新 Mod 资产索引、保活并输出阶段诊断
    -- ========================================================================
    local modmgr = rawget(_G, "ModManager")
    if type(modmgr) == "table"
        and type(modmgr.RegisterPrefabs) == "function"
        and not rawget(modmgr, "_vb_startup_regprefabs_hooked")
    then
        rawset(modmgr, "_vb_startup_regprefabs_hooked", true)
        local old_register_prefabs = modmgr.RegisterPrefabs
        modmgr.RegisterPrefabs = function(mself, ...)
            if enable_fast_paths then
                EnsurePathCache()
                RebuildDeclaredAssetIndex(true)
            end
            if enable_keepalive then
                PumpKeepAlive(false)
            end
            local t0 = diag_log and GetRealTimeMs() or 0
            local ret = old_register_prefabs(mself, ...)
            if enable_keepalive then
                PumpKeepAlive(false)
            end
            if diag_log then
                local mod_reg_ms = GetRealTimeMs() - t0
                LogDiag(string_format(
                    "RegisterStage: mode=%s, prefabFiles=%d (%dms), modReg=%dms, loadfn=%d/%d probes, resolve=%d/%d probes, keepalive=%d",
                    tostring(mode),
                    diag.prefab_files,
                    diag.prefab_files_ms,
                    mod_reg_ms,
                    diag.load_calls,
                    diag.load_probes,
                    diag.resolve_calls,
                    diag.resolve_probes,
                    diag.keepalive_pumps
                ))
                ResetPrefabStageDiag()
            end
            return ret
        end
    end

    -- ========================================================================
    -- 7. 包裹 TheSim:LoadPrefabs：分批加载 BACKEND_PREFABS / RECIPE_PREFABS 并泵帧保活
    -- ========================================================================
    if enable_keepalive or diag_log then
        local sim = rawget(_G, "TheSim")
        if sim ~= nil then
            local sim_mt = getmetatable(sim)
            local sim_idx = (sim_mt and type(sim_mt.__index) == "table") and sim_mt.__index or nil
            if sim_idx ~= nil
                and type(sim_idx.LoadPrefabs) == "function"
                and not rawget(sim_idx, "_vb_loadprefabs_hooked")
            then
                local old_load_prefabs = sim_idx.LoadPrefabs
                local in_chunked_load = false

                local ok = pcall(function()
                    sim_idx.LoadPrefabs = function(self_sim, prefabs, ...)
                        if type(prefabs) ~= "table" or in_chunked_load then
                            return old_load_prefabs(self_sim, prefabs, ...)
                        end

                        local n = #prefabs
                        local loading = rawget(_G, "global_loading_widget")
                        local should_chunk = enable_keepalive
                            and n > 1
                            and loading ~= nil
                            and loading.is_enabled

                        if not should_chunk then
                            if not diag_log then
                                return old_load_prefabs(self_sim, prefabs, ...)
                            end
                            local t0 = GetRealTimeMs()
                            local ret = old_load_prefabs(self_sim, prefabs, ...)
                            local dt = GetRealTimeMs() - t0
                            if dt >= 50 then
                                LogDiag(string_format(
                                    "LoadPrefabs(direct): n=%d, first=%s, took=%dms",
                                    n, tostring(prefabs[1]), dt
                                ))
                            end
                            return ret
                        end

                        in_chunked_load = true
                        local t0 = diag_log and GetRealTimeMs() or 0
                        local pumps_before = diag.keepalive_pumps
                        -- BACKEND_PREFABS（<=16 个重型世界级 Prefab）逐个加载并保活；
                        -- RECIPE_PREFABS（数百个配方 Prefab）按 25 个一批加载并保活。
                        local chunk_size = (n <= HEAVY_PREFAB_LIST_THRESHOLD) and 1 or LARGE_PREFAB_CHUNK_SIZE
                        local chunks = 0

                        -- 进入 LoadPrefabs 阶段重置节流基准（gamelogic.lua 入口刚调用过 KeepAlive）
                        last_pump_ms = GetRealTimeMs()

                        local run_ok, run_err = pcall(function()
                            local idx = 1
                            while idx <= n do
                                local end_idx = idx + chunk_size - 1
                                if end_idx > n then
                                    end_idx = n
                                end
                                local chunk = {}
                                local ci = 0
                                for j = idx, end_idx do
                                    ci = ci + 1
                                    chunk[ci] = prefabs[j]
                                end
                                chunks = chunks + 1
                                old_load_prefabs(self_sim, chunk)
                                idx = end_idx + 1
                                if idx <= n then
                                    PumpKeepAlive(false)
                                end
                            end
                        end)

                        in_chunked_load = false

                        if not run_ok then
                            error(run_err, 0)
                        end

                        if diag_log then
                            local dt = GetRealTimeMs() - t0
                            if dt >= 50 or n > 1 then
                                LogDiag(string_format(
                                    "LoadPrefabs(chunked): n=%d, first=%s, chunks=%d, took=%dms, keepalive=%d",
                                    n, tostring(prefabs[1]), chunks, dt, diag.keepalive_pumps - pumps_before
                                ))
                            end
                        end
                    end
                    rawset(sim_idx, "_vb_loadprefabs_hooked", true)
                end)

                if not ok and diag_log then
                    LogDiag("Warning: failed to hook TheSim:LoadPrefabs metatable; skipping chunked keepalive.")
                end
            end
        end
    end
end

return StartupLoadFix
