name = "原版与DLC Bug修复"
description = "专为《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特）打造的底层原版与 DLC 缺陷修复集合，模块化设计、每项修复独立可控，零正常游玩开销且不污染存档：\n\n1. 洞穴与远古生成防闪退修复（修复海难/哈姆雷特兼容下进洞穴二层必闪退问题）：\n   • WorldSim TileGrid 越界保护：拦截 SetTile / ReserveTile / GetTile / GetVisualTileAtPosition 越界坐标访问，防止远古迷宫贴边触发 C++ TileGrid.h(59) 断言闪退；\n   • 还原巨人国洞穴规则：在洞穴生成中关闭 DLC0002/0003 误启用的道路绘制（roads = never），并在 ReserveSpace 因强制 border=1 无法放下 RuinsStart / 远古祭坛 / 兵营等建筑时自动回退至原版 border=0 布局；\n   • 远古二层尺寸调优：默认将洞穴二层最小尺寸由过挤的极小（150）温和放宽至小（250，与洞穴一层实测规模相当），避免大量建筑刷不出与地图断连重试。\n\n（后续可按需扩展世界穿越、海难等其他原版/DLC Bug 修复模块。）"
author = "fuliez"
version = "1.0.0"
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
}
