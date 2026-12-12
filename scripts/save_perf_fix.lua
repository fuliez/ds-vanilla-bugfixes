-- ============================================================================
-- save_perf_fix.lua (v1.4.0)
-- 修复《饥荒：单机版》全 DLC（本体 / 巨人国 / 海难 / 哈姆雷特）保存游戏时的
-- 底层性能缺陷与存档膨胀 Bug：
--
--   1. 关闭正式版残留的 CHECKSPAWNS = true 并移除无用调试字段 origspawnedFrom：
--      Klei 在 data/scripts/mainfunctions.lua:11 忘记关闭 CHECKSPAWNS，导致每次
--      SpawnPrefab 均调用 debug.getinfo(2, "lS") 并挂调试定时器，且全 4 个 DLC 的
--      EntityScript:GetPersistData/SetPersistData 强制为每个实体写入
--      origspawnedFrom = { source = ".../mainfunctions.lua", line = 218 }（约 125B/实体，
--      1.7 万实体即产生 ~2.2 MB 纯调试垃圾，占未压缩存档体积 40%~55%）。
--      移除后停用本 Mod 仍 100% 兼容原版读档（原版 SetPersistData 原生兜底缺省值）。
--
--   2. 消除单次保存期间重复写盘 SaveIndex:Save（从 2~6 次降至严格 1 次）：
--      • Resurrector:OnSave 在 SaveGame 遍历实体中途为每个激活的试金石/肉块雕像
--        触发提前 SaveIndex:Save（Klei 源码注释亦明言无需此时保存）；
--      • SaveIndex:SaveCurrent 传给 SaveGame 的 onsavedgame 会调用 SaveIndex:Save，
--        而 SaveGame 自身又包了一层 SaveGameIndex:Save，导致每次保存连续把 saveindex
--        慢速序列化 + zlib 压缩 + 云盘写入 2 遍。
--      在 pcall 作用域内合并去重，确保每个 SaveCurrent 仅写 1 次 saveindex，且绝不
--      干扰跨世界 EnterWorld 等后续回调的正常落盘。
--
--   3. 优化 DataDumper fastmode 序列化路径：
--      原版 fastmode 每字段进行 2 层闭包分发并跨 Lua/C++ 边界调用 3~4 次
--      AppendSaveString（含大量空串与 RemoveLastCommaSaveString，1.7 万实体单次超
--      百万次 C++ 调用），且将数百 KB 的 map.tiles / map.nav 经 string.format("%q")
--      全量拷贝并常驻 strvalcache。
--      改为内联类型分支 + 复用 512 槽小缓冲分批 table.concat 刷入 AppendSaveString
--      （零内存尖峰，C++ 边界调用降至数百次）+ 超长安全字符串免拷贝直写。
-- ============================================================================

local SavePerfFix = {}

local type = type
local pairs = pairs
local pcall = pcall
local error = error
local tostring = tostring
local rawget = rawget
local rawset = rawset
local table_concat = table.concat
local string_format = string.format
local string_match = string.match
local string_find = string.find
local string_dump = string.dump

local FLUSH_LIMIT = 512
local LARGE_STR_THRESHOLD = 128
local UNSAFE_STR_PATTERN = "[\"\\\n\r%z]"
local QUOTE_CHAR = "\""

local LUA_RESERVED_KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for",
    "function", "if", "in", "local", "nil", "not", "or", "repeat",
    "return", "then", "true", "until", "while",
}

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

-- ============================================================================
-- 核心实现 3：高速缓冲版 DataDumper (fastmode + USE_SAVEBUFFER)
-- 输出与原版 dumper.lua 语法 100% 等价，可直接被原版 RunInSandbox 无损加载
-- ============================================================================

local function FastDataDumper(value, varname, init_save, append_save, get_save)
    local keycache = {}
    for i = 1, #LUA_RESERVED_KEYWORDS do
        local kw = LUA_RESERVED_KEYWORDS[i]
        keycache[kw] = "[\"" .. kw .. "\"]="
    end
    local strvalcache = {}

    local buf = {}
    local buf_n = 0

    local function flush()
        if buf_n > 0 then
            append_save(table_concat(buf, "", 1, buf_n))
            buf_n = 0
        end
    end

    local dump_value

    local function dump_table(tbl)
        buf_n = buf_n + 1
        buf[buf_n] = "{"
        local numidx = 1
        local first = true

        for k, val in pairs(tbl) do
            if first then
                first = false
            else
                buf_n = buf_n + 1
                buf[buf_n] = ","
            end

            if k == numidx then
                numidx = numidx + 1
            else
                local kt = type(k)
                if kt == "string" then
                    local ks = keycache[k]
                    if ks == nil then
                        if #k <= LARGE_STR_THRESHOLD then
                            if string_match(k, "^[_%a][_%w]*$") then
                                ks = k .. "="
                            else
                                ks = "[" .. string_format("%q", k) .. "]="
                            end
                            keycache[k] = ks
                        else
                            ks = "[" .. string_format("%q", k) .. "]="
                        end
                    end
                    buf_n = buf_n + 1
                    buf[buf_n] = ks
                elseif kt == "number" then
                    buf_n = buf_n + 1
                    buf[buf_n] = "["
                    buf_n = buf_n + 1
                    buf[buf_n] = k
                    buf_n = buf_n + 1
                    buf[buf_n] = "]="
                elseif kt == "boolean" then
                    buf_n = buf_n + 1
                    buf[buf_n] = k and "[true]=" or "[false]="
                else
                    buf_n = buf_n + 1
                    buf[buf_n] = "["
                    dump_value(k)
                    buf_n = buf_n + 1
                    buf[buf_n] = "]="
                end
            end

            local vt = type(val)
            if vt == "number" then
                buf_n = buf_n + 1
                buf[buf_n] = val
            elseif vt == "string" then
                if #val <= LARGE_STR_THRESHOLD then
                    local qs = strvalcache[val]
                    if qs == nil then
                        qs = string_format("%q", val)
                        strvalcache[val] = qs
                    end
                    buf_n = buf_n + 1
                    buf[buf_n] = qs
                elseif not string_find(val, UNSAFE_STR_PATTERN) then
                    -- 超长安全字符串（如 map.tiles / map.nav Base64）：免拷贝直接写入 C++ 缓冲，不进 strvalcache
                    flush()
                    append_save(QUOTE_CHAR)
                    append_save(val)
                    append_save(QUOTE_CHAR)
                else
                    flush()
                    append_save(string_format("%q", val))
                end
            elseif vt == "boolean" then
                buf_n = buf_n + 1
                buf[buf_n] = val and "true" or "false"
            elseif vt == "table" then
                dump_table(val)
            elseif vt == "nil" then
                buf_n = buf_n + 1
                buf[buf_n] = "nil"
            elseif vt == "function" then
                buf_n = buf_n + 1
                buf[buf_n] = string_format("loadstring(%q)", string_dump(val))
            elseif vt == "userdata" then
                error("Cannot dump userdata (" .. tostring(val) .. ")")
            elseif vt == "thread" then
                error("Cannot dump threads")
            else
                error("Cannot dump unsupported type (" .. tostring(vt) .. ")")
            end

            if buf_n >= FLUSH_LIMIT then
                flush()
            end
        end

        buf_n = buf_n + 1
        buf[buf_n] = "}"
        if buf_n >= FLUSH_LIMIT then
            flush()
        end
    end

    dump_value = function(val)
        local vt = type(val)
        if vt == "table" then
            dump_table(val)
        elseif vt == "number" then
            buf_n = buf_n + 1
            buf[buf_n] = val
        elseif vt == "string" then
            if #val <= LARGE_STR_THRESHOLD then
                local qs = strvalcache[val]
                if qs == nil then
                    qs = string_format("%q", val)
                    strvalcache[val] = qs
                end
                buf_n = buf_n + 1
                buf[buf_n] = qs
            elseif not string_find(val, UNSAFE_STR_PATTERN) then
                flush()
                append_save(QUOTE_CHAR)
                append_save(val)
                append_save(QUOTE_CHAR)
            else
                flush()
                append_save(string_format("%q", val))
            end
        elseif vt == "boolean" then
            buf_n = buf_n + 1
            buf[buf_n] = val and "true" or "false"
        elseif vt == "nil" then
            buf_n = buf_n + 1
            buf[buf_n] = "nil"
        elseif vt == "function" then
            buf_n = buf_n + 1
            buf[buf_n] = string_format("loadstring(%q)", string_dump(val))
        elseif vt == "userdata" then
            error("Cannot dump userdata (" .. tostring(val) .. ")")
        elseif vt == "thread" then
            error("Cannot dump threads")
        else
            error("Cannot dump unsupported type (" .. tostring(vt) .. ")")
        end
    end

    if varname == nil then
        varname = "return "
    elseif string_match(varname, "^[%a_][%w_]*$") then
        varname = varname .. " = "
    end

    init_save()
    buf_n = 1
    buf[1] = varname
    dump_value(value)
    flush()
    return get_save()
end

-- ============================================================================
-- 模块安装与全链路钩子协同
-- ============================================================================

SavePerfFix._apply_fix = true
SavePerfFix._diag_log = false
SavePerfFix._in_savecurrent_depth = 0
SavePerfFix._in_savegame_depth = 0
SavePerfFix._current_savegame_name = nil
SavePerfFix._defer_mid_savegame_index = false
SavePerfFix._coalesce_single_nested_save = false
SavePerfFix._diag_state = nil

local function InstallEntityOrigSpawnFix()
    -- 1) 关闭正式版遗留的 CHECKSPAWNS = true（保留 LOGSPAWNS 不动）
    if rawget(_G, "CHECKSPAWNS") == true then
        rawset(_G, "CHECKSPAWNS", false)
    end

    -- 2) 原型级 Hook EntityScript：屏蔽 origspawnedFrom 读写，零侵入兼容全 4 个 DLC
    local EntityScriptClass = rawget(_G, "EntityScript")
    if EntityScriptClass ~= nil and not EntityScriptClass._vb_save_perf_ent_hooked then
        EntityScriptClass._vb_save_perf_ent_hooked = true

        local old_SetPersistData = EntityScriptClass.SetPersistData
        if type(old_SetPersistData) == "function" then
            EntityScriptClass.SetPersistData = function(self, data, newents)
                local r1, r2 = old_SetPersistData(self, data, newents)
                if self.origspawnedFrom ~= nil then
                    self.origspawnedFrom = nil
                end
                return r1, r2
            end
        end

        local old_GetPersistData = EntityScriptClass.GetPersistData
        if type(old_GetPersistData) == "function" then
            EntityScriptClass.GetPersistData = function(self)
                if self.origspawnedFrom ~= nil then
                    self.origspawnedFrom = nil
                end
                return old_GetPersistData(self)
            end
        end
    end
end

local function InstallDataDumperOptimization()
    if rawget(_G, "_vb_save_perf_dumper_hooked") then
        return
    end
    local old_DataDumper = rawget(_G, "DataDumper")
    if type(old_DataDumper) ~= "function" then
        return
    end
    rawset(_G, "_vb_save_perf_dumper_hooked", true)

    rawset(_G, "DataDumper", function(value, varname, fastmode, ident)
        local diag = (SavePerfFix._diag_log and SavePerfFix._in_savegame_depth > 0) and SavePerfFix._diag_state or nil
        if diag ~= nil and diag.t_dumper_start == nil then
            diag.t_dumper_start = GetRealTimeMs()
        end

        local result
        if SavePerfFix._apply_fix and fastmode and rawget(_G, "USE_SAVEBUFFER") ~= false then
            local init_save = rawget(_G, "InitSaveString")
            local append_save = rawget(_G, "AppendSaveString")
            local get_save = rawget(_G, "GetSaveString")
            if type(init_save) == "function" and type(append_save) == "function" and type(get_save) == "function" then
                result = FastDataDumper(value, varname, init_save, append_save, get_save)
            else
                result = old_DataDumper(value, varname, fastmode, ident)
            end
        else
            result = old_DataDumper(value, varname, fastmode, ident)
        end

        if diag ~= nil and diag.t_dumper_end == nil then
            diag.t_dumper_end = GetRealTimeMs()
        end
        return result
    end)
end

local function InstallSaveDeduplicationHooks()
    -- 1) 轻量包裹 SavePersistentString：在 SaveGame 落盘世界文件瞬间解除 mid-SaveGame 延迟标记并计时
    if not rawget(_G, "_vb_save_perf_sps_hooked") then
        local old_SavePersistentString = rawget(_G, "SavePersistentString")
        if type(old_SavePersistentString) == "function" then
            rawset(_G, "_vb_save_perf_sps_hooked", true)
            rawset(_G, "SavePersistentString", function(name, data, encode, callback, local_save)
                if SavePerfFix._in_savegame_depth > 0 and name == SavePerfFix._current_savegame_name then
                    SavePerfFix._defer_mid_savegame_index = false
                    local diag = SavePerfFix._diag_log and SavePerfFix._diag_state or nil
                    if diag ~= nil then
                        diag.world_bytes = type(data) == "string" and #data or 0
                        diag.t_write_world_start = GetRealTimeMs()
                        local wrapped_cb = function(...)
                            if diag.t_write_world_end == nil then
                                diag.t_write_world_end = GetRealTimeMs()
                            end
                            if callback ~= nil then
                                return callback(...)
                            end
                        end
                        return old_SavePersistentString(name, data, encode, wrapped_cb, local_save)
                    end
                end
                return old_SavePersistentString(name, data, encode, callback, local_save)
            end)
        end
    end

    -- 2) 包裹全局 SaveGame：追踪实体收集期（拦截 Resurrector:OnSave 提前写 saveindex）并合并 SaveCurrent 的双重 saveindex 写入
    if not rawget(_G, "_vb_save_perf_savegame_hooked") then
        local old_SaveGame = rawget(_G, "SaveGame")
        if type(old_SaveGame) == "function" then
            rawset(_G, "_vb_save_perf_savegame_hooked", true)
            rawset(_G, "SaveGame", function(savename, cb)
                local prev_name = SavePerfFix._current_savegame_name
                local prev_defer = SavePerfFix._defer_mid_savegame_index
                local prev_coalesce = SavePerfFix._coalesce_single_nested_save
                local prev_diag = SavePerfFix._diag_state

                SavePerfFix._in_savegame_depth = SavePerfFix._in_savegame_depth + 1
                SavePerfFix._current_savegame_name = savename
                SavePerfFix._defer_mid_savegame_index = SavePerfFix._apply_fix
                SavePerfFix._coalesce_single_nested_save = false

                local diag = nil
                if SavePerfFix._diag_log then
                    diag = {
                        savename = tostring(savename),
                        t_start = GetRealTimeMs(),
                        t_dumper_start = nil,
                        t_dumper_end = nil,
                        t_write_world_start = nil,
                        t_write_world_end = nil,
                        write_idx_ms = 0,
                        write_idx_count = 0,
                        world_bytes = 0,
                        skipped_mid_idx = 0,
                        skipped_dup_idx = 0,
                    }
                    SavePerfFix._diag_state = diag
                end

                local from_savecurrent = SavePerfFix._apply_fix and (SavePerfFix._in_savecurrent_depth > 0)
                local wrapped_cb = cb
                if from_savecurrent and cb ~= nil then
                    wrapped_cb = function(...)
                        -- 仅在 SaveCurrent 传入的 onsavedgame 回调内启用一次性的重复 SaveIndex:Save 合并，
                        -- 并在调用真正的 onsavedcb（例如 EnterWorld）前立即消费清零，绝不吞掉后续合法落盘。
                        local inner_prev = SavePerfFix._coalesce_single_nested_save
                        SavePerfFix._coalesce_single_nested_save = true
                        local ok_cb, err_cb = pcall(cb, ...)
                        SavePerfFix._coalesce_single_nested_save = inner_prev
                        if not ok_cb then
                            error(err_cb)
                        end
                    end
                end

                local ok, err = pcall(old_SaveGame, savename, wrapped_cb)

                if diag ~= nil and ok then
                    local t_end = GetRealTimeMs()
                    local collect_ms = (diag.t_dumper_start ~= nil) and (diag.t_dumper_start - diag.t_start) or 0
                    local dumper_ms = (diag.t_dumper_start ~= nil and diag.t_dumper_end ~= nil)
                        and (diag.t_dumper_end - diag.t_dumper_start) or 0
                    local write_world_ms = (diag.t_write_world_start ~= nil and diag.t_write_world_end ~= nil)
                        and (diag.t_write_world_end - diag.t_write_world_start) or 0
                    local total_ms = t_end - diag.t_start
                    print(string_format(
                        "[vanilla_bugfixes] SaveGame(%s,fix=%s): collect=%.1fms dumper=%.1fms write_world=%.1fms write_index=%.1fms(x%d) total=%.1fms raw=%dKB skipped_idx=%d(mid=%d,dup=%d)",
                        diag.savename,
                        SavePerfFix._apply_fix and "on" or "off",
                        collect_ms,
                        dumper_ms,
                        write_world_ms,
                        diag.write_idx_ms,
                        diag.write_idx_count or 0,
                        total_ms,
                        math.floor((diag.world_bytes or 0) / 1024),
                        (diag.skipped_mid_idx or 0) + (diag.skipped_dup_idx or 0),
                        diag.skipped_mid_idx or 0,
                        diag.skipped_dup_idx or 0
                    ))
                end

                SavePerfFix._in_savegame_depth = SavePerfFix._in_savegame_depth - 1
                SavePerfFix._current_savegame_name = prev_name
                SavePerfFix._defer_mid_savegame_index = prev_defer
                SavePerfFix._coalesce_single_nested_save = prev_coalesce
                SavePerfFix._diag_state = prev_diag

                if not ok then
                    error(err)
                end
            end)
        end
    end

    -- 3) 原型级 Hook SaveIndex：追踪 SaveCurrent 作用域并合并去重 SaveIndex:Save
    local SaveIndexClass = rawget(_G, "SaveIndex")
    if SaveIndexClass ~= nil and not SaveIndexClass._vb_save_perf_hooked then
        SaveIndexClass._vb_save_perf_hooked = true

        local old_SaveCurrent = SaveIndexClass.SaveCurrent
        if type(old_SaveCurrent) == "function" then
            SaveIndexClass.SaveCurrent = function(self, onsavedcb, direction, cave_num)
                SavePerfFix._in_savecurrent_depth = SavePerfFix._in_savecurrent_depth + 1
                local ok, r1, r2 = pcall(old_SaveCurrent, self, onsavedcb, direction, cave_num)
                SavePerfFix._in_savecurrent_depth = SavePerfFix._in_savecurrent_depth - 1
                if not ok then
                    error(r1)
                end
                return r1, r2
            end
        end

        local old_Save = SaveIndexClass.Save
        if type(old_Save) == "function" then
            SaveIndexClass.Save = function(self, callback, indexname, isbackup)
                local is_main_index = (not isbackup) and (indexname == nil or indexname == self:GetSaveIndexName())
                if is_main_index then
                    -- (a) SaveGame 遍历实体期间（Resurrector:OnSave）跳过提前写盘；内存 resurrectors 表已更新，
                    --     随后由 SaveGame 末尾的唯一一次 SaveIndex:Save 原子落盘
                    if SavePerfFix._defer_mid_savegame_index then
                        if SavePerfFix._diag_state ~= nil then
                            SavePerfFix._diag_state.skipped_mid_idx = (SavePerfFix._diag_state.skipped_mid_idx or 0) + 1
                        end
                        if callback ~= nil then
                            return callback()
                        end
                        return
                    end

                    -- (b) SaveCurrent 的 onsavedgame 紧接着 SaveGame 再次触发的完全重复 SaveIndex:Save：
                    --     先清零一次性标记再回调，防止干扰 onsavedcb 内部（如 EnterWorld）的合法写入
                    if SavePerfFix._coalesce_single_nested_save then
                        SavePerfFix._coalesce_single_nested_save = false
                        if SavePerfFix._diag_state ~= nil then
                            SavePerfFix._diag_state.skipped_dup_idx = (SavePerfFix._diag_state.skipped_dup_idx or 0) + 1
                        end
                        if callback ~= nil then
                            return callback()
                        end
                        return
                    end

                    -- 仅在开启诊断日志且处于 SaveGame 内时统计本次真实 saveindex 写盘耗时（不含外部回调）
                    local diag = (SavePerfFix._diag_log and SavePerfFix._in_savegame_depth > 0) and SavePerfFix._diag_state or nil
                    if diag ~= nil then
                        diag.write_idx_count = (diag.write_idx_count or 0) + 1
                        local t0 = GetRealTimeMs()
                        local counted = false
                        local wrapped_cb = function(...)
                            if not counted then
                                counted = true
                                diag.write_idx_ms = (diag.write_idx_ms or 0) + (GetRealTimeMs() - t0)
                            end
                            if callback ~= nil then
                                return callback(...)
                            end
                        end
                        local r1, r2 = old_Save(self, wrapped_cb, indexname, isbackup)
                        if not counted then
                            counted = true
                            diag.write_idx_ms = (diag.write_idx_ms or 0) + (GetRealTimeMs() - t0)
                        end
                        return r1, r2
                    end
                end

                return old_Save(self, callback, indexname, isbackup)
            end
        end
    end
end

function SavePerfFix.Init(env, opts)
    local apply_fix = true
    local diag_log = false
    if type(opts) == "table" then
        if opts.apply_fix ~= nil then
            apply_fix = (opts.apply_fix == true)
        end
        diag_log = (opts.diag_log == true)
    end
    SavePerfFix._apply_fix = apply_fix
    SavePerfFix._diag_log = diag_log

    if not apply_fix and not diag_log then
        return
    end

    if apply_fix then
        InstallEntityOrigSpawnFix()
    end
    InstallDataDumperOptimization()
    InstallSaveDeduplicationHooks()

    if env ~= nil and env.AddGamePostInit ~= nil then
        env.AddGamePostInit(function()
            if SavePerfFix._apply_fix then
                InstallEntityOrigSpawnFix()
            end
            InstallDataDumperOptimization()
            InstallSaveDeduplicationHooks()
        end)
    end

    if env ~= nil and env.AddSimPostInit ~= nil then
        env.AddSimPostInit(function()
            if SavePerfFix._apply_fix then
                InstallEntityOrigSpawnFix()
            end
            InstallDataDumperOptimization()
            InstallSaveDeduplicationHooks()

            -- 一次性清理世界加载阶段（Mod 介入前）已挂在实体上的 origspawnedFrom 调试表，立即释放内存
            if SavePerfFix._apply_fix then
                local ents = rawget(_G, "Ents")
                if type(ents) == "table" then
                    for _, ent in pairs(ents) do
                        if ent ~= nil and ent.origspawnedFrom ~= nil then
                            ent.origspawnedFrom = nil
                        end
                    end
                end
            end
        end)
    end
end

-- 暴露纯函数便于外部测试或审计验证
SavePerfFix._FastDataDumper = FastDataDumper

return SavePerfFix
