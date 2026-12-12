-- ============================================================================
-- 原版与DLC Bug修复 (vanilla_bugfixes) - 运行时入口 (modmain.lua)
-- 兼容《饥荒：单机版》本体 / 巨人国 (RoG) / 海难 (SW) / 哈姆雷特 (Hamlet)
-- ============================================================================

local poop_flies_fix_enabled = GetModConfigData("poop_flies_fix")
if poop_flies_fix_enabled == nil then
    poop_flies_fix_enabled = true
end

if poop_flies_fix_enabled then
    local PoopFliesFix = GLOBAL.require("poop_flies_fix")
    PoopFliesFix.Init(env)
end

local entity_wake_fix_enabled = GetModConfigData("entity_wake_fix")
if entity_wake_fix_enabled == nil then
    entity_wake_fix_enabled = true
end

if entity_wake_fix_enabled then
    local EntityWakeFix = GLOBAL.require("entity_wake_fix")
    EntityWakeFix.Init(env)
end

local save_perf_fix_enabled = GetModConfigData("save_perf_fix")
if save_perf_fix_enabled == nil then
    save_perf_fix_enabled = true
end

local save_perf_diag_log = GetModConfigData("save_perf_diag_log") == true

if save_perf_fix_enabled or save_perf_diag_log then
    local SavePerfFix = GLOBAL.require("save_perf_fix")
    SavePerfFix.Init(env, {
        apply_fix = save_perf_fix_enabled,
        diag_log = save_perf_diag_log,
    })
end

local startup_load_mode = GetModConfigData("startup_load_fix")
if startup_load_mode == nil or startup_load_mode == true then
    startup_load_mode = "fast"
end

local startup_load_diag_log = GetModConfigData("startup_load_diag_log") == true

if startup_load_mode ~= false or startup_load_diag_log then
    local StartupLoadFix = GLOBAL.require("startup_load_fix")
    StartupLoadFix.Init(env, {
        mode = startup_load_mode,
        diag_log = startup_load_diag_log,
    })
end
