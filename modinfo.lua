name = "原版与DLC Bug修复"
description = "专为《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特）打造的底层原版与 DLC 缺陷修复集合，模块化设计、每项修复独立可控、零多余开销且不污染存档：\n\n1. 洞穴与远古生成防闪退修复（v1.1.0）：\n   • 纯 Lua 边界安全迷宫替代存在 TileGrid.h(59) 崩溃的原版 C++ 迷宫生成器并保护 DrawCellLine；\n   • TileGrid 越界防护 + 还原洞穴不画路与 ReserveSpace border=0 回退，默认温和放宽远古尺寸至小 (250)。\n\n2. 箱内粪肥/鸟粪残留苍蝇声修复（v1.2.0）：\n   • 根治定时排泄/打包纸拆包导致的孤儿 flies 泄漏，消除存箱后远离仍传出隐形嗡嗡声；\n   • 补齐 flies 父级链隐藏/持有态静音兜底，兼容哈姆雷特室内与猴王投掷。\n\n3. 唤醒自毁僵尸实体防卡顿修复（v1.3.0）：\n   • 根治冬末春初企鹅（及渡渡鸟/企鹅冰）在 OnEntityWake 自毁后仍被引擎复活进 UpdatingEnts，每帧狂刷 Stale Component Reference 将 log.txt 撑爆至数百 MB 并引发 1 秒级连环卡顿的底层 Bug。"
author = "fuliez"
version = "1.3.0"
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
}
