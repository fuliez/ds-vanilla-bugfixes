-- ============================================================================
-- 原版与DLC Bug修复 (vanilla_bugfixes) - 世界生成阶段入口 (modworldgenmain.lua)
-- 兼容《饥荒：单机版》本体 / 巨人国 (RoG) / 海难 (SW) / 哈姆雷特 (Hamlet)
--
-- 注意：单机版会在主界面加载和 WorldSim 独立生成线程中分别执行本文件；
--       仅在 WORLDGEN_MAIN 存在时安装 WorldSim / 关卡生成修复，主界面零侵入。
-- ============================================================================

if GLOBAL.rawget(GLOBAL, "WORLDGEN_MAIN") == nil then
    return
end

local cave_fix_enabled = GetModConfigData("cave_worldgen_fix")
if cave_fix_enabled == nil then
    cave_fix_enabled = true
end

if cave_fix_enabled then
    local ruins_world_size = GetModConfigData("ruins_world_size") or "small"
    local diag_log = GetModConfigData("cave_worldgen_diag_log")
    if diag_log == nil then
        diag_log = true
    end

    local CaveFix = GLOBAL.require("worldgen_cave_fix")
    CaveFix.Init(env, {
        ruins_world_size = ruins_world_size,
        diag_log = diag_log,
    })
end
