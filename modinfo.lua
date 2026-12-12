name = "原版与DLC Bug修复"
description = "专为《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特）打造的底层原版与 DLC 缺陷修复集合，模块化设计、每项独立可控、零多余开销且不污染存档：\n\n1. 洞穴与远古生成防闪退（v1.1.0）：纯 Lua 边界安全迷宫替代存在 TileGrid.h(59) 崩溃的原版 C++ 迷宫并保护 DrawCellLine，补回洞穴不画路与 ReserveSpace 回退。\n2. 箱内粪肥/鸟粪残留苍蝇声修复（v1.2.0）：根治孤儿 flies 泄漏与父级链隐藏静音兜底。\n3. 唤醒自毁僵尸实体防卡顿（v1.3.0）：根治企鹅/渡渡鸟等在 OnEntityWake 自毁后复活进 UpdatingEnts 狂刷日志导致的连环卡顿。\n4. 存档卡顿与体积膨胀修复（v1.4.0）：关闭正式版残留 CHECKSPAWNS 并移除每实体 origspawnedFrom 调试膨胀（体积直降约 40%~55%）；合并单次保存重复写 2~6 次 saveindex 的 Bug；高速缓冲加速 DataDumper 序列化。"
author = "fuliez"
version = "1.4.0"
forumthread = ""

-- 饥荒单机版（含 WeGame / Steam 全 DLC）固定为 API Version 6
api_version = 6

dont_starve_compatible = true
reign_of_giants_compatible = true
shipwrecked_compatible = true
hamlet_compatible = true

icon_atlas = "modicon.xml"
icon = "modicon.tex"

configuration_options =
{
    {
        name = "cave_worldgen_fix",
        label = "洞穴/远古生成防闪退",
        options =
        {
            { description = "开启 (推荐)", data = true },
            { description = "关闭", data = false },
        },
        default = true,
    },
    {
        name = "ruins_world_size",
        label = "远古(洞二)地图尺寸",
        options =
        {
            { description = "小 (250·防崩溃推荐)", data = "small" },
            { description = "保持原版极小 (150)", data = "tiny" },
            { description = "标准 (350·较大)", data = "default" },
        },
        default = "small",
    },
    {
        name = "cave_worldgen_diag_log",
        label = "世界生成诊断日志",
        options =
        {
            { description = "开启 (便于排查)", data = true },
            { description = "关闭 (仅记异常)", data = false },
        },
        default = true,
    },
    {
        name = "poop_flies_fix",
        label = "箱内粪肥/鸟粪苍蝇声修复",
        options =
        {
            { description = "开启 (推荐)", data = true },
            { description = "关闭", data = false },
        },
        default = true,
    },
    {
        name = "entity_wake_fix",
        label = "唤醒自毁防卡顿",
        options =
        {
            { description = "开启 (推荐)", data = true },
            { description = "关闭", data = false },
        },
        default = true,
    },
    {
        name = "save_perf_fix",
        label = "存档卡顿修复",
        options =
        {
            { description = "开启 (推荐)", data = true },
            { description = "关闭", data = false },
        },
        default = true,
    },
    {
        name = "save_perf_diag_log",
        label = "保存耗时日志",
        options =
        {
            { description = "关闭 (默认)", data = false },
            { description = "开启 (诊断)", data = true },
        },
        default = false,
    },
}
