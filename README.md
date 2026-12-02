# 原版与DLC Bug修复 (`vanilla_bugfixes`)

专为《饥荒：单机版》（Don't Starve Singleplayer，API Version 6）打造的底层原版与 DLC 缺陷修复集合，全面兼容 **本体 / 巨人国 (RoG) / 海难 (SW) / 哈姆雷特 (Hamlet)**。

所有修复按独立模块拆分、各自提供配置开关，且坚持**不污染存档结构、不破坏原版机制、零多余运行时开销**。

---

## 已包含的修复模块

### 1. 洞穴与远古世界生成防闪退修复 (`scripts/worldgen_cave_fix.lua`)

**问题背景**：
在开启海难（`DLC0002`）或哈姆雷特（`DLC0003`）兼容的存档中进入洞穴，尤其是首次生成**洞穴二层（远古遗迹 / `CAVE_LEVEL_2`）**时，极易发生频繁重试甚至直接触发 C++ 底层断言崩溃：
```text
Assert failure 'idx < ((uint32_t)(mWidth*mHeight))' at .../TileGrid.h(59)
```
其根因由两处原版/DLC 缺陷叠加导致：
1. `DLC0002/0003` 为适配海难岛屿，在 `graphnode.lua` 中为所有静态布局强加了 `border = 1` 留边、在 `forest_map.lua` 中注释掉了 `if prefab ~= "cave"` 导致洞穴内也跑 `DrawRoads`，并引入 `map_padding = 20` 挤压洞穴 `"tiny"`（`150`）地图，导致 `RuinsStart`、`AltarRoom`、`Barracks`、`CaveStart` 等建筑大面积放不下或大片断连，反复触发世界生成重试。
2. 洞穴二层独有的 `Labyrinth` / `Maze` 阶段向地图网格写入 `8×8` 房间与占位时缺乏边界校验，一旦贴近网格边缘即触发 `TileGrid.h(59)` 越界断言强退。

**修复机制**：
- **TileGrid 边界与异常坐标防护**：在 `worldgen_main` 线程中对 `WorldSim:SetTile`、`ReserveTile`、`GetTile`、`GetVisualTileAtPosition` 增加 `[0, w-1] × [0, h-1]` 及 `NaN/Inf` 检查，阻断越界写入引发的 C++ 断言闪退。
- **还原巨人国洞穴规则**：为 `CAVE_LEVEL_1` / `CAVE_LEVEL_2` 自动补回 `roads = "never"` 避免洞穴画路；在洞穴中当 `WorldSim:ReserveSpace` 因 `border = 1` 放置失败时，自动回退至原版/巨人国的 `border = 0` 重试，大幅恢复远古祭坛/起点/兵营完整生成率。
- **远古二层尺寸调优**：默认将 `CAVE_LEVEL_2` 的 `world_size` 由过挤的 `"tiny"`（最小 `150`）温和放宽为 `"small"`（最小 `250`，与洞穴一层实测 `~260–280` 规模相当），同时保留在 Mod 设置中切回 `"tiny"` 或改为 `"default"` 的选项。
- **零游玩开销 & 存档纯净**：仅在生成新世界的独立线程中生效，正常游玩开销为 `0.000ms`；生成后的洞穴/远古存档与原版 100% 一致，停用本 Mod 绝不坏档。

---

## 配置项一览

| 配置项 | 默认值 | 可选值 | 说明 |
| :--- | :--- | :--- | :--- |
| 洞穴/远古生成防闪退 (`cave_worldgen_fix`) | `开启` | 开启 / 关闭 | 总开关：TileGrid 越界保护 + 洞穴不画路 + `border=0` 布局回退 |
| 远古(洞二)地图尺寸 (`ruins_world_size`) | `小 (250)` | 小(250) / 原版极小(150) / 标准(350) | 调整洞穴二层最小生成尺寸，缓解挤压导致的放不下与断连 |
| 世界生成诊断日志 (`cave_worldgen_diag_log`) | `开启` | 开启 / 关闭 | 在 `log.txt` 输出洞穴实际尺寸、迷宫边界与回退次数，便于排查异常 |

---

## 目录结构

```text
vanilla_bugfixes/
├── modinfo.lua                  # Mod 元数据与配置项（API v6，全 DLC 兼容）
├── modworldgenmain.lua          # 世界生成阶段入口（仅 WORLDGEN_MAIN 激活）
├── modmain.lua                  # 运行时修复入口（预留给后续穿越/海难等修复）
├── scripts/
│   └── worldgen_cave_fix.lua    # 洞穴与远古生成防闪退修复模块
├── modicon.png / .tex / .xml    # Mod 图标资产
└── README.md
```
