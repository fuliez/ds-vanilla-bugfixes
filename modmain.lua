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
