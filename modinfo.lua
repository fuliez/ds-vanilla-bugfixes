name = "原版与DLC Bug修复"
description = "专为《饥荒：单机版》（本体 / 巨人国 / 海难 / 哈姆雷特）打造的底层原版与 DLC 缺陷修复集合，模块化设计、独立可控、零多余开销且不污染存档：\n\n1. 洞穴与远古生成防闪退（v1.1.0）：纯 Lua 边界安全迷宫替代 TileGrid.h(59) 崩溃的原版 C++ 迷宫并补回洞穴规则。\n2. 箱内粪肥/鸟粪苍蝇声修复（v1.2.0）：根治孤儿 flies 泄漏与父级链隐藏静音兜底。\n3. 唤醒自毁僵尸实体防卡顿（v1.3.0）：根治企鹅/渡渡鸟唤醒自毁后狂刷日志导致的连环卡顿。\n4. 存档卡顿与体积膨胀修复（v1.4.0）：关闭 CHECKSPAWNS 去 origspawnedFrom 膨胀、合并重复写 saveindex、高速缓冲 DataDumper。\n5. 多 Mod 启动加速与加载防假死（v1.5.0）：优化脚本/资源路径查找（原版与 Mod 声明资产索引优先，削减 ~95% 无效探测），并在加载循环与 LOAD BE 分批预载间自动泵帧防 Windows 未响应崩溃。"
author = "fuliez"
version = "1.5.0"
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
    {
        name = "startup_load_fix",
        label = "启动加速防卡死",
        options =
        {
            { description = "完整加速", data = "fast" },
            { description = "仅防卡死", data = "keepalive" },
            { description = "关闭", data = false },
        },
        default = "fast",
    },
    {
        name = "startup_load_diag_log",
        label = "启动耗时日志",
        options =
        {
            { description = "关闭 (默认)", data = false },
            { description = "开启 (诊断)", data = true },
        },
        default = false,
    },
}
