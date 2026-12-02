name = "原版与DLC Bug修复"
description = "专为《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特）打造的底层原版与 DLC 缺陷修复集合，模块化设计、每项修复独立可控、零多余开销且不污染存档：\n\n1. 洞穴与远古生成防闪退修复（v1.1.0，根除海难/哈姆雷特兼容下进洞二闪退隐患）：\n   • 纯 Lua 边界安全迷宫替代：替换存在 TileGrid.h(59) 越界崩溃的原版 C++ GetPointsForMetaMaze / RunMaze 并保护 DrawCellLine；\n   • TileGrid 读写越界防护 + 还原洞穴不画路与 ReserveSpace border=0 回退，默认温和放宽远古尺寸至小 (250)。\n\n2. 箱内粪肥/鸟粪残留苍蝇声修复（v1.2.0，全 DLC 通用）：\n   • 根治牦牛/大象/蝙蝠等定时排泄或打包纸拆包触发 OnDropped 时重复挂载 flies 导致的“孤儿苍蝇”泄漏，彻底消除粪肥与鸟粪放入箱子后远离时仍传出隐形苍蝇嗡嗡声的问题；\n   • 为 flies 实体补齐父级链隐藏/持有态静音兜底，兼顾哈姆雷特室内场景与猴王投掷机制。"
author = "fuliez"
version = "1.2.0"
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
}
