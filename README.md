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

### 4. 存档卡顿与体积膨胀修复 (`scripts/save_perf_fix.lua`)

**问题背景**：
每次自动或手动保存游戏（`SaveGame`）都会在主线程同步冻结画面，中后期实体数达到 1.5 万～3 万时卡顿尤为明显。源码级排查确认由三处原版/全 DLC 底层缺陷叠加导致：
1. **正式版遗留 `CHECKSPAWNS = true` 与 `origspawnedFrom` 巨量调试垃圾**：`data/scripts/mainfunctions.lua:11` 在发布版中忘记关闭 `CHECKSPAWNS`，导致每次 `SpawnPrefab` 均执行 `debug.getinfo(2, "lS")` 并挂载调试定时器，且全 4 个 DLC 的 `EntityScript:GetPersistData/SetPersistData` 强制给**每一个实体**写入 `data.origspawnedFrom = { source = ".../mainfunctions.lua", line = 218 }`（全游戏零玩法逻辑读取）。仅 1.7 万实体即可凭空膨胀约 **2.0～2.4 MB 纯调试文本**（占未压缩存档 40%～55%）与 3.4 万+ 多余子表，大幅拖慢序列化、zlib 压缩、云存档写入与读档速度。
2. **单次保存重复写盘 `saveindex` 2～6 次**：`SaveIndex:SaveCurrent` 传给 `SaveGame` 的 `onsavedgame` 回调会调用 `SaveIndex:Save`，而 `SaveGame` 自身又在回调外层套了一层 `SaveGameIndex:Save`，导致每次保存把 `saveindex` 连续慢速序列化 + 压缩 + 写盘 **2 遍**；同时 `Resurrector:OnSave` 在 `SaveGame` 遍历实体中途还会为每个激活的试金石/肉块雕像再触发一次 `SaveIndex:Save`（Klei 源码注释亦明言无需此时保存）。
3. **`DataDumper` `fastmode` 百万级 C++ 边界调用**：原版 `fastmode` 每字段进行 2 层闭包分发并跨 Lua/C++ 边界调用 3～4 次 `AppendSaveString`（含大量空串与 `RemoveLastCommaSaveString`，1.7 万实体单次超百万次 C++ 边界调用），且把数百 KB 的 `map.tiles`/`map.nav` Base64 大字符串放进 `string.format("%q")` 全量重拷贝并常驻 `strvalcache`。

**修复机制（v1.4.0）**：
- **关闭 `CHECKSPAWNS` 并清除 `origspawnedFrom`**：置 `CHECKSPAWNS = false`（保留 `LOGSPAWNS` 不动），在 `EntityScript` 原型级 `SetPersistData`/`GetPersistData` 清除 `origspawnedFrom` 并在 `SimPostInit` 一次性清理加载期残留表；停用本 Mod 后原版 `SetPersistData` 原生补默认表，**100% 不坏档**。
- **合并去重 `SaveIndex:Save`**：在 `pcall` 作用域内暂缓 `SaveGame` 实体遍历期间的 `Resurrector:OnSave` 提前写盘（完整保留内存更新），并一次性合并 `SaveCurrent -> SaveGame` 的重复 `saveindex` 写入（严格写盘 1 次，且在进入外部 `onsavedcb` 如 `EnterWorld` 前立即消费标记，绝不吞掉后续合法落盘）。
- **高速缓冲版 `DataDumper` `fastmode`**：内联类型分支 + 复用 512 槽小缓冲分批 `table.concat` 刷入 `AppendSaveString`（零内存尖峰，C++ 边界调用从百万级降至数百次）+ 超长安全字符串（`> 128B` 且不含 `["\\\n\r%z]`）免拷贝直写，与原版 `RunInSandbox` 100% 语法等价。
- **可选保存耗时诊断日志**：提供默认关闭的 `save_perf_diag_log` 开关，开启后在 `log.txt` 输出单次保存各阶段毫秒耗时（`collect` / `dumper` / `write_world` / `write_index` / `total` 与未压缩体积），关闭时零日志开销。

### 5. 多 Mod 启动加速与加载界面防假死修复 (`scripts/startup_load_fix.lua`)

**问题背景**：
启用较多 Mod（例如十几个自制与工坊 Mod）并同时安装全部 DLC（巨人国 + 海难 + 哈姆雷特）后，冷启动与退回主菜单加载界面极易卡死 **20~35 秒**，进入存档的 `LOAD BE` 阶段也常卡死 **5~10 秒**，一旦超过 Windows 5 秒消息队列超时阈值便触发 **`AppHangB1`（未响应关闭）**，并在下次启动时连带触发引擎 `ModIndex: Detected bad load, disabling all mods` 清空全部 Mod 启用状态。其根因由两处底层缺陷叠加导致：
1. **多 Mod 路径线性探测风暴**：`data/scripts/mods.lua:195` 将所有已启用 Mod 的路径拼在 `package.path` 最前面（含无 `scripts/` 目录的纯图标/配置 Mod），每次启动、退菜单或读档加载 974 个去重原版/DLC Prefab、`~400` 个脚本及 `~2,042` 个唯一原版资产时，`main.lua:loadfn` 与 `util.lua:softresolvefilepath` 会逐一先遍历全部 Mod 目录，产生数万次失败的 `kleiloadlua` / `kleifileexists` 系统调用（且夹杂 `scripts\` 与 `scripts/` 重复项及 `scriptlibs/?.lua` 无效资产探测），叠加 4 层 DLC 虚拟挂载、反作弊与 Windows Defender 实时扫描后被成倍放大。
2. **加载循环与 `LOAD BE` 全程无消息泵保活**：`gamelogic.lua` 在 974 次 `LoadPrefabFile` 循环及 `TheSim:LoadPrefabs(BACKEND_PREFABS / RECIPE_PREFABS)` 单次大阻塞期间全程保持 `SetStalling(true)` 且不调用 `TheSim:RenderOneFrame()`，导致加载动画定格且主线程不响应 Windows 消息队列。

**修复机制（v1.5.0）**：
- **脚本与资产路径 查找加速（`完整加速` 模式）**：
  - 重写 `package.loaders[1]` 与全局 `loadfile`：按 `package.path` 动态缓存并去重原版/DLC 模板与 Mod 模板，优先探测原版路径（1 次即命中），未命中再按原版优先级回退扫描 Mod 目录；
  - 重写 `softresolvefilepath`（`resolvefilepath` 底层）：按 `package.path` 优先级建立全部已启用 Mod `Assets` 声明资源索引（Mod 自有资产与声明式覆盖原版资产均第 1 次探测即命中），其余原版资产优先查原版路径，未命中再回退扫描去重后的 Mod 根目录，彻底剔除无效重复探测，将启动/切换期间文件探测次数削减约 **95%**。
- **加载界面分批保活（`完整加速` 与 `仅防卡死` 模式均启用）**：
  - 包裹 `LoadPrefabFile` 与 `TheSim:LoadPrefabs`（重型世界列表 `BACKEND_PREFABS` 逐个拆批、`RECIPE_PREFABS` 按 25 个一批分块，严格保持引用计数与原版 100% 等价），配合追踪 `TheSystemService:SetStalling` 状态，每隔 `≥200ms` 暂解 stalling 并调用 `global_loading_widget:ShowNextFrame()` + `TheSim:RenderOneFrame()`，保持加载动画流畅并持续响应 Windows 消息队列，彻底避免 `AppHangB1` 未响应。
- **兼容与诊断**：提供 `完整加速（默认）/ 仅防卡死 / 关闭` 三档配置（若未来使用不走 `AddPrefabPostInit`、直接同名覆盖原版 `.lua` 的特殊第三方 Mod，可切至 `仅防卡死`），并附默认关闭的 `startup_load_diag_log` 耗时统计开关；正常游玩期开销为 `0.000ms` 且不写任何存档键。

---

## 配置项一览

| 配置项 | 默认值 | 可选值 | 说明 |
| :--- | :--- | :--- | :--- |
| 洞穴/远古生成防闪退 (`cave_worldgen_fix`) | `开启` | 开启 / 关闭 | 总开关：纯 Lua 迷宫替换 + TileGrid 越界保护 + 洞穴不画路 + `border=0` 布局回退 |
| 远古(洞二)地图尺寸 (`ruins_world_size`) | `小 (250)` | 小(250) / 原版极小(150) / 标准(350) | 调整洞穴二层最小生成尺寸，缓解挤压导致的放不下与断连 |
| 世界生成诊断日志 (`cave_worldgen_diag_log`) | `开启` | 开启 / 关闭 | 在 `log.txt` 输出洞穴实际尺寸、迷宫边界与回退次数，便于排查异常 |
| 箱内粪肥/鸟粪苍蝇声修复 (`poop_flies_fix`) | `开启` | 开启 / 关闭 | 修复粪肥与鸟粪放进箱子/容器后远离时偶尔传出隐形苍蝇嗡嗡声的原版 Bug |
| 唤醒自毁防卡顿 (`entity_wake_fix`) | `开启` | 开启 / 关闭 | 修复企鹅等实体在 `OnEntityWake` 自毁后仍被复活进每帧更新表导致狂刷日志与 1 秒级连环卡顿的原版 Bug |
| 存档卡顿修复 (`save_perf_fix`) | `开启` | 开启 / 关闭 | 关闭 `CHECKSPAWNS` 去 `origspawnedFrom` 膨胀 + 消除重复写 `saveindex` + 高速缓冲 `DataDumper` |
| 保存耗时日志 (`save_perf_diag_log`) | `关闭` | 关闭 / 开启 | 开启后在 `log.txt` 打印每次保存的各阶段毫秒耗时（可单独开启用于对比测试），默认关闭零开销 |
| 启动加速防卡死 (`startup_load_fix`) | `完整加速` | 完整加速 / 仅防卡死 / 关闭 | 优化多 Mod 路径探测削减 ~95% 启动文件开销，并在加载循环与 `LOAD BE` 分批间泵帧防 Windows 未响应 |
| 启动耗时日志 (`startup_load_diag_log`) | `关闭` | 关闭 / 开启 | 开启后在 `log.txt` 输出 Prefab 注册、路径探测次数、保活泵帧数与 `LoadPrefabs` 耗时，默认关闭零开销 |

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
│   ├── entity_wake_fix.lua      # 唤醒自毁僵尸实体防卡顿修复模块
│   ├── save_perf_fix.lua        # 存档卡顿与体积膨胀修复模块
│   └── startup_load_fix.lua     # 多 Mod 启动加速与加载界面防假死修复模块
├── modicon.png / .tex / .xml    # Mod 图标资产
└── README.md
```
