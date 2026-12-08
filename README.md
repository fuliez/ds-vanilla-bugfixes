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
2. 洞穴二层独有的 C++ 迷宫生成器 `WorldSim:GetPointsForMetaMaze(nodes)`（战车区/猴区 `8×8` 房间网）在节点多边形靠近网格边缘时，会在 **C++ 内部直接越界访问 `TileGrid`** 触发 `TileGrid.h(59)` 断言强退（即使拦截 Lua 侧 `SetTile` 也无法兜住 C++ 内部崩溃）；同源 C++ `WorldSim:RunMaze`（大迷宫）除同类边界隐患外，还偶发返回 0 点清空迷宫导致整片神圣区断连。

**修复机制（v1.1.0）**：
- **纯 Lua 边界安全迷宫替换（根除 `TileGrid.h(59)`）**：在洞穴世界生成期间彻底绕过存在缺陷的 C++ 迷宫实现：
  - `WorldSim:GetPointsForMetaMaze`：纯 Lua 8×8 MetaMaze 生成器，严格限制所有房间坐标于 `[2, w-10] × [2, h-10]`，保留最大 4-连通分量、按 `MAZE_CELL_EXITS` 掩码生成带自然回环的迷宫并保持死胡同 Boss 房机制；
  - `WorldSim:RunMaze`：纯 Lua 4 格步长 2×2 砖块 Growing-Tree 迷宫生成器，严格限制于 `[3, w-5] × [3, h-5]`，避免 0 点空迷宫、精准对齐远古守护箱（`pandoraschest`）坐标并确保节点中心与迷宫走廊可靠连通；
  - `WorldSim:DrawCellLine`：调用前校验两端节点位置与多边形边界，若贴近地图边缘则自动回退至纯 Lua 边界安全画桥。
- **TileGrid 读写越界防护**：在 `worldgen_main` 线程中对 `WorldSim:SetTile`、`ReserveTile`、`GetTile`、`GetVisualTileAtPosition` 增加 `[0, w-1] × [0, h-1]` 及 `NaN/Inf` 检查（全模式生效）。
- **还原巨人国洞穴规则**：为 `CAVE_LEVEL_1` / `CAVE_LEVEL_2` 自动补回 `roads = "never"` 避免洞穴画路；在洞穴中当 `WorldSim:ReserveSpace` 因 `border = 1` 放置失败时，自动回退至原版/巨人国的 `border = 0` 重试，大幅恢复远古祭坛/起点/兵营完整生成率。
- **远古二层尺寸调优**：默认将 `CAVE_LEVEL_2` 的 `world_size` 由过挤的 `"tiny"`（最小 `150`）温和放宽为 `"small"`（最小 `250`，与洞穴一层实测 `~260–280` 规模相当），同时保留在 Mod 设置中切回 `"tiny"` 或改为 `"default"` 的选项。
- **零游玩开销 & 存档纯净**：仅在生成新世界的独立线程中生效，正常游玩开销为 `0.000ms`；生成后的洞穴/远古存档与原版 100% 一致，停用本 Mod 绝不坏档。

### 2. 箱内粪肥/鸟粪残留苍蝇声修复 (`scripts/poop_flies_fix.lua`)

**问题背景**：
把粪肥（`poop`）或鸟粪（`guano`）放进箱子、冰箱、切斯特或地上背包后，虽然看不到苍蝇，但离开箱子 3 格以外时偶尔会持续传出苍蝇嗡嗡声，走近箱子检查时又立刻静音。其根因由两处原版/DLC 缺陷叠加导致：
1. 本体/巨人国/海难的 `poop.lua` 以及全版本（含哈姆雷特）的 `guano.lua` 在实体构造时已调用 `inst.flies = inst:SpawnChild("flies")`，但 `OnDropped` 回调未判重、未清理旧值就直接再次执行 `inst.flies = inst:SpawnChild("flies")` 覆盖引用；而 `DLC0002/0003` 的 `PeriodicSpawner`（牦牛、大象、蝙蝠、猴子等定时排泄）与全版本的 `Unwrappable`（打包纸拆包）在 `SpawnPrefab` 后都会立刻调用 `OnDropped()`，导致第 1 个 `flies` 脱离 `inst.flies` 引用、永久残留在 `inst.children` 中。
2. 拾取或存箱时仅销毁了第 2 个 `flies`；由于引擎 `EntityScript:RemoveFromScene()` 不会向 `children` 传播 `inlimbo`，残留的孤儿 `flies` 虽随父级隐藏动画，但其 `flies:IsInLimbo()` 始终为 `false`，在玩家远离箱子 `≥ 3` 格时便通过 `playerprox.onfar` 持续播放 `"dontstarve/common/flies"`。

**修复机制（v1.2.0）**：
- **源头去重与全生命周期清理（`poop` / `guano`）**：通过事件监听（`ondropped` / `onpickup` / `onputininventory` / `enterlimbo` / `exitlimbo` / `onignite`）而非覆盖原回调，完整兼容全 DLC（含哈姆雷特猪镇粪便管理与猴王威尔伯投掷粪肥），确保地面未燃烧态严格仅保留 1 个有效 `flies` 子实体，入包/入箱/入 limbo/燃烧时清空 `inst.flies` 及 `inst.children` 中全部 `flies`；`exitlimbo` 采用 `DoTaskInTime(0)` 延迟校验，避免容器间搬运产生多余临时实体。
- **苍蝇实体兜底防护（`flies`）**：包装 `playerprox.onfar`，向上检查父级链（含嵌套容器）；若任一祖先处于 limbo / `INTERIOR_LIMBO` / 持有态则强制静音，且当直接父级为已持有/入箱物品时自动清理该泄漏 `flies`（对哈姆雷特室内非物品父级如猪头、粪堆仅静音不销毁）。
- **零额外运行时开销 & 存档纯净**：无任何 `OnUpdate` 或定时扫描，反而减少了泄漏苍蝇的 `0.333s` 轮询任务，且不写入任何存档数据。

### 3. 唤醒自毁僵尸实体防卡顿修复 (`scripts/entity_wake_fix.lua`)

**问题背景**：
在开启海难（`DLC0002`）或哈姆雷特（`DLC0003`）兼容的存档中，每逢**冬季最后 3 天至春季**，跑图经过休眠的企鹅巢穴后，游戏常会莫名出现**每隔一段时间突发 1~1.8 秒卡顿、且短时间内连续卡 2~3 次**的严重问题，甚至单局 `log.txt` 会被刷到数百 MB。其根因由三处原版/DLC 缺陷连环叠加导致：
1. `penguin.lua:OnEntityWake` 在非冬季或冬季剩余 `< 3` 天时，会在唤醒瞬间直接调用 `inst:Remove()` 销毁企鹅（海难/哈姆雷特成长替换的 `doydoy` 与融化销毁的 `penguin_ice` 亦存在同类唤醒自毁路径）。
2. `data/scripts/mainfunctions.lua` 的全局 `OnEntityWake(guid)` 在调用完 `inst:OnEntityWake()` 后**未校验 `inst:IsValid()`**，继续为已销毁实体执行 `inst:RestartBrain()`、`SGManager:Wake()` 以及全部组件的 `v:OnEntityWake()`（同时在 `Combat`/`Sleeper` 上挂回永久定时任务）。
3. `DLC0002/0003` 新增的 `TeamAttacker:OnEntityWake()` 无条件调用 `self.inst:StartUpdatingComponent(self)`，将已销毁的企鹅永久重新塞回全局每帧更新表 `UpdatingEnts`。此后每只“僵尸企鹅”每帧（30 FPS）执行 `ShouldGoHome() -> self.inst.Transform:GetWorldPosition()`，疯狂向 `log.txt` 刷屏 `Stale Component Reference`（数十只企鹅即可达 1,800 行/秒、约 15 MB/分钟），在同步写/刷盘与 Windows NTFS 脏页落盘/安全扫描时成簇阻塞主线程 1 秒以上。

**修复机制（v1.3.0）**：
- **全局 `OnEntityWake` / `OnEntitySleep` 有效性门禁**：对原版 `mainfunctions.lua` 实现在 `PushEvent("entitywake")`、`inst:OnEntityWake()` / `inst:OnEntitySleep()` 及组件遍历的每个节点插入 `inst:IsValid()` 早退；若已被第三方 Mod 提前包装，则完整保留原链式调用并在唤醒期间实体失效时兜底清理僵尸状态。
- **`EntityScript` 原型级防僵尸门禁**：阻止已 `retired` / 无效实体再次进入 `StartUpdatingComponent`、`StartWallUpdatingComponent` 与 `RestartBrain`，并在 `Remove()` 后补齐清空 `NewUpdatingEnts` / `NewWallUpdatingEnts`（顺带修补原版/巨人国同帧销毁残留项）。
- **`TeamAttacker` 原型级双保险**：在 `TeamAttacker:OnEntityWake` 与 `TeamAttacker:OnUpdate` 入口校验实体有效性，一旦遇到失效实体立刻自愈脱队，彻底杜绝任何路径下的 `Stale Component Reference` 日志风暴。
- **零额外运行时开销 & 存档纯净**：日常游玩开销约 `0.000ms`（反而根除僵尸实体每帧更新与数百 MB 日志 I/O 阻塞），不写入任何存档数据。

---

## 配置项一览

| 配置项 | 默认值 | 可选值 | 说明 |
| :--- | :--- | :--- | :--- |
| 洞穴/远古生成防闪退 (`cave_worldgen_fix`) | `开启` | 开启 / 关闭 | 总开关：纯 Lua 迷宫替换 + TileGrid 越界保护 + 洞穴不画路 + `border=0` 布局回退 |
| 远古(洞二)地图尺寸 (`ruins_world_size`) | `小 (250)` | 小(250) / 原版极小(150) / 标准(350) | 调整洞穴二层最小生成尺寸，缓解挤压导致的放不下与断连 |
| 世界生成诊断日志 (`cave_worldgen_diag_log`) | `开启` | 开启 / 关闭 | 在 `log.txt` 输出洞穴实际尺寸、迷宫边界与回退次数，便于排查异常 |
| 箱内粪肥/鸟粪苍蝇声修复 (`poop_flies_fix`) | `开启` | 开启 / 关闭 | 修复粪肥与鸟粪放进箱子/容器后远离时偶尔传出隐形苍蝇嗡嗡声的原版 Bug |
| 唤醒自毁防卡顿 (`entity_wake_fix`) | `开启` | 开启 / 关闭 | 修复企鹅等实体在 `OnEntityWake` 自毁后仍被复活进每帧更新表导致狂刷日志与 1 秒级连环卡顿的原版 Bug |

---

## 目录结构

```text
vanilla_bugfixes/
├── modinfo.lua                  # Mod 元数据与配置项（API v6，全 DLC 兼容）
├── modworldgenmain.lua          # 世界生成阶段入口（仅 WORLDGEN_MAIN 激活）
├── modmain.lua                  # 运行时修复入口
├── scripts/
│   ├── worldgen_cave_fix.lua    # 洞穴与远古生成防闪退修复模块
│   ├── poop_flies_fix.lua       # 箱内粪肥/鸟粪残留苍蝇声修复模块
│   └── entity_wake_fix.lua      # 唤醒自毁僵尸实体防卡顿修复模块
├── modicon.png / .tex / .xml    # Mod 图标资产
└── README.md
```
