# Civ6 Gameplay Tweaks 开发与运行交接文档

## 1. 项目概览与当前状态

- 仓库：`git@github.com:tjyst123/civ6-gameplay-tweaks.git`（分支 `master`）
- Mod 名称：`Civ6 Gameplay Tweaks`
- Mod ID：`7f4c9a2e-6d31-4b8e-9a5c-2e8b1f0d6c41`（`version="2"`）
- 目标环境：Windows 最新版《文明 6：风云变幻》（`4873eb62-8ccc-4574-b784-dda455e74e68`），兼容 **Better Balanced Game (BBG)**（软引用 `cb84075d-5007-4207-b662-c35a5f7be260`）
- 当前状态：
  - 已完成全部代码、UI、本地化（中/英双语 35 个词条）、`README.md` 与打包脚本交付。
  - 2026-12-08 新增 AI 伟人估值减半与“城邦宣战跟随宗主限制”规则，并纳入静态校验范围。
  - 2026-12-13 双端联机日志确认 PR #3 新增的城邦宣战规则会在第 9 回合触发模拟状态分叉；该规则现改为仅单人启用，多人局在执行脚本逻辑前直接退出。
  - macOS 本地原有静态检查通过（XML/modinfo 结构与文件一致性、42 个 UI 控件绑定、`LOC_CGT_*` 双语完整度、`sqlite3` SQL 执行、Lua 脚本块平衡/词法顺序/Gameplay-UI 上下文隔离/扁平参数表/零 emoji）。
  - **Windows 实机（风云变幻原版及开启 BBG）运行验证尚未执行**，需要在 Windows 端按第 5 节清单完成实机联调。

## 2. 目录结构与加载架构

```text
civ6-gameplay-tweaks/
├── Civ6GameplayTweaks.modinfo        # Mod 清单、依赖声明与 LoadOrder 配置
├── Data/
│   └── CGT_GameplayTweaks.sql        # UpdateDatabase (LoadOrder=200000500)
├── Text/
│   └── CGT_Text.xml                  # UpdateText (LoadOrder=200000500, zh_Hans_CN + en_US)
├── Scripts/                          # AddGameplayScripts (LoadOrder=25000, 后端规则线程)
│   ├── CGT_Barbarians.lua
│   ├── CGT_EraScore.lua
│   ├── CGT_MilitaryEngineer.lua
│   └── CGT_CityStateWarRules.lua
├── UI/                               # AddUserInterfaces (Context=InGame, LoadOrder=25000, 前端 UI 线程)
│   ├── CGT_EngineerUnitPanel.xml / .lua
│   ├── CGT_RailroadChooser.xml / .lua
│   └── CGT_EngineerTransferChooser.xml / .lua
├── README.md                         # 面向玩家的安装与功能说明
├── HANDOFF.md                        # 本交接文档（打包时排除）
└── dist/                             # 打包输出目录（Git 忽略）
    └── Civ6GameplayTweaks-v2.zip
```

### 2.1 BBG 兼容设计原则

1. **禁止 UI 替换**：BBG 7.5.0 使用 `<ReplaceUIScript>` 替换 `UnitPanel`（`LoadOrder=19999`）、`ProductionPanel`、`WorldRankings`、`TradeOverview`，并导入兼容版 `traderoutechooser.lua`（`LoadOrder=301`）。本 Mod 不使用 `ReplaceUIScript` 或 `ImportFiles`，而是通过 `<AddUserInterfaces>`（`LoadOrder=25000`）注入 `/InGame/UnitPanel/StandardActionsStack` 及独立侧滑面板，从架构上避免与 BBG 或其他 HUD Mod 冲突。
2. **数据库后置加载**：SQL 与文本更新使用 `LoadOrder=200000500`，晚于 BBG 的 `BBG_LoadLast`（`200000000`）。
3. **铁路规则动态读取**：BBG 将 `ROUTE_RAILROAD` 的前置科技从 `TECH_STEAM_POWER` 改为 `TECH_SCIENTIFIC_THEORY`，并删除了煤炭消耗（仅保留 1 铁）。`CGT_MilitaryEngineer.lua`、`CGT_EngineerUnitPanel.lua` 与 `CGT_RailroadChooser.lua` 均在运行时查询 `GameInfo.Routes_XP2["ROUTE_RAILROAD"]` 与 `GameInfo.Route_ResourceCosts()`，不写死科技名与资源配方。
4. **观战者过滤**：所有枚举存活主要文明的逻辑（蛮族平均科技计算、时代分判定、城邦宣战限制）均显式排除 `LeaderTypeName == "LEADER_SPECTATOR"`。

### 2.2 Civ 6 上下文隔离约束（后续修改必守）

- `Scripts/*.lua` 运行在 **Gameplay 上下文**：
  - 禁止调用 `Game.GetLocalPlayer()`、`Game.GetTradeManager()`、`ContextPtr`、`UILens`、`UI.GetHeadSelectedUnit()`。
  - 状态修改（`:SetProperty`、`ImprovementBuilder`、`RouteBuilder`、`UnitManager.MoveUnit/PlaceUnit/ChangeMovesRemaining`、`Game.GetEras():ChangePlayerEraScore`）只能放在此上下文。
- `UI/*.lua` 运行在 **InGame UI 上下文**：
  - `TradeManager:GetTradeRoutePath(...)`、`UILens`、`UI.DarkenLightenColor(...)` 与按钮渲染只能放在 UI 上下文。
  - `.modinfo` 的 `<AddUserInterfaces>` 只列 `.xml` 文件名，同 basename 的 `.lua` 由引擎自动配对加载（需同时列入 `<Files>`）。
  - UI 向 Gameplay 发指令统一使用 `UI.RequestPlayerOperation(localPlayerID, PlayerOperations.EXECUTE_SCRIPT, kParameters)`，且 `kParameters` 必须为**严格扁平表**（禁止嵌套子表，否则引擎崩溃）。

## 3. 核心机制与持久化状态索引

### 3.1 跨上下文 `EXECUTE_SCRIPT` 接口

| `kParameters.OnStart` | 触发入口 | 扁平参数字段 | 行为 |
| --- | --- | --- | --- |
| `CGT_StartAutoRailroad` | `UI/CGT_RailroadChooser.lua` | `UnitID`, `DestOwner`, `DestCityID`, `DestName`, `PathCSV` | 校验工程师在己方市中心、有移动力且首格匹配后写入任务并立即执行本回合步进 |
| `CGT_CancelAutoRailroad` | `UI/CGT_EngineerUnitPanel.lua` | `UnitID` | 清除任务属性并在单位位置显示取消提示 |
| `CGT_TransferEngineerToCity` | `UI/CGT_EngineerTransferChooser.lua` | `UnitID`, `DestCityID` | 校验目标城非当前城且无其他支援单位占用后执行 `UnitManager.PlaceUnit` 并清空剩余移动力 |

### 3.2 存档持久化属性（`:SetProperty` / `:GetProperty`）

| 宿主对象 | 属性键 | 用途 |
| --- | --- | --- |
| `Game` | `CGT_BarbInitDone` | 标记开局/中途加载时的已有营地与单位清点已完成 |
| `Game` | `CGT_LastYieldEraCheckTurn` | 10 回合经济/信仰第一时代分检查的读档去重回合号 |
| `Plot`（营地地块） | `CGT_CampActive`, `CGT_CampSpawnCount` | 标识当前活跃营地及该营地累计生命周期已生成单位数（上限 5，死亡不退还；营地移除时清空） |
| `Plot`（主要文明首都） | `CGT_CS_WAR_BLOCK_<MinorCivilizationType>` | 标记该玩家当前是否因宗主外交状态而不能宣战对应类型城邦；动态修饰器据此附加以城邦为目标的宣战禁令 |
| `Unit`（蛮族单位） | `CGT_BarbTracked`, `CGT_BarbSpawnTurn`, `CGT_BarbUnmatchedTurn`, `CGT_PendingDestroy` | 读档防重、与同期 `ImprovementAddedToMap` 乱序对账、标记待延迟销毁单位 |
| `Unit`（军事工程师） | `CGT_RR_Active`, `CGT_RR_PathCSV`, `CGT_RR_Index`, `CGT_RR_DestOwner`, `CGT_RR_DestCityID`, `CGT_RR_DestName`, `CGT_RR_PausedTurn` | 自动修路任务全量状态（支持跨回合与保存/读档续跑） |
| `Player` | `CGT_EraTech_<idx>`, `CGT_EraCivic_<idx>` | 非可重复科技/市政的超前时代分防重标记 |

### 3.3 各模块实现要点

1. **蛮族营地（`Data/CGT_GameplayTweaks.sql` + `Scripts/CGT_Barbarians.lua`）**：
   - SQL 将 `BARBARIAN_TECH_PERCENT` 设为 `100`，防止引擎在平均线前提前解锁科技。
   - 营地生命周期 5 兵上限通过广度优先邻接格搜索（半径 3，兼容圆柱地图跨边界包裹）匹配最近营地，排除俘获的平民单位（`FORMATION_CLASS_CIVILIAN`）及无营地来源的游击队/叛军；超限或文艺复兴及之后新刷营地单位通过 `m_PendingDestroyQueue` 在 `Events.GameCoreEventPublishComplete`（及 `OnGameTurnStarted` 兜底）延迟销毁，避免在 `Events.UnitAddedToMap` 内同步 `Destroy` 引起旗帜残留或崩溃。
   - 蛮族科技按存活主要文明平均已研究科技数与平均最高时代动态加减；仅当全图尚无主要文明拥有科技（`avgTechCount == 0`）时临时保留 `TECH_BRONZE_WORKING` 以保证开局营地长矛兵防守。
2. **军事工程师（`Scripts/CGT_MilitaryEngineer.lua` + `UI/CGT_*.xml/.lua`）**：
   - `UnitPanel` 注入两枚原生风格按钮：`ICON_UNITOPERATION_MAKE_TRADE_ROUTE`（自动修建铁路）与 `ICON_UNITOPERATION_TELEPORT_TO_CITY`（转移至其他己方城市）。
   - `CGT_RailroadChooser` 复用 `TradeManager:GetTradeRoutePath`、`TradeRoutes` 地图滤镜及隧道分段渲染，排除经停外邦市中心与当前缺乏 `TECH_SHIPBUILDING`/`TECH_CARTOGRAPHY` 的涉水路线；支持“全部/己方/外邦”筛选及原位选中高亮（不重置滚动条位置）。
   - 自动修路每修一格新铁路消耗 1 移动力与当前 DB 规定的战略资源（修复已被掠夺的既有铁路不重复消耗资源）；移动到外邦目标城市前一格即视作单向完工；若单位被手动移动或传送偏离 `pathPlots[CGT_RR_Index]` 则自动取消任务。
3. **时代分（`Scripts/CGT_EraScore.lua`）**：
   - 监听 `Events.ResearchCompleted` / `Events.CivicCompleted`，若科技/市政所属时代的 `ChronologyIndex`（回退 `Index`）严格大于当前世界时代，立刻 `Game.GetEras():ChangePlayerEraScore(playerID, 1)`。
   - 每 10 回合（`currentTurn > startTurn` 且 `currentTurn % 10 == 0`）对比净回合金币（`GetGoldYield() - GetTotalMaintenance()`）与回合信仰（`GetFaithYield()`），最高者（收入 > 0，并列第一同获奖励）各 `+1` 时代分。
4. **AI 伟人倾向（`Data/CGT_GameplayTweaks.sql`）**：
   - 对 `PseudoYields` 中所有 `PSEUDOYIELD_GPP_*` 执行 `DefaultValue = DefaultValue * 0.5`，只降低 AI 基础估值，不改变实际伟人点数产出。
5. **城邦宣战（`Data/CGT_GameplayTweaks.sql` + `Scripts/CGT_CityStateWarRules.lua`）**：
   - 该模块仅限单人游戏；`GameConfiguration.IsAnyMultiplayer()` 为真时脚本在任何状态修改前退出。多人局不写首都地块属性，因此数据库中的动态宣战修饰器保持不激活。
   - 脚本遍历存活主要文明、存活城邦及其宗主，使用 `CanDeclareWarOn(suzerainID)` 与 `IsAtWarWith(suzerainID)` 计算攻击方能否对宗主开战。
   - 结果显示在攻击方首都地块属性上；数据库为每种城邦动态生成 `MODIFIER_PLAYER_ADJUST_BANNED_DIPLOMATIC_ACTION_SPECIFIC_CIVILIZATION`，在属性为 1 时仅禁止攻击方团队宣战该城邦。
   - 禁令覆盖 `DIPLOACTION_DECLARE_WAR_MINOR_CIV` 与 `DIPLOACTION_DECLARE_SURPRISE_WAR`，不修改城邦或宗主之间的战争状态，也不会在宣战后自动向宗主宣战。

## 4. 打包与 Windows 安装步骤

### 4.1 已生成的 Mod 压缩包

- 打包产物：`dist/Civ6GameplayTweaks-v2.zip`
- 解压安装到 Windows 默认 Mod 目录：
  ```text
  Documents\My Games\Sid Meier's Civilization VI\Mods\
  ```
- 解压后目录结构应为 `...\Mods\Civ6GameplayTweaks\Civ6GameplayTweaks.modinfo`（注意不要多套一层目录），随后在游戏主菜单“额外内容 -> 模组”中启用 `Civ6 Gameplay Tweaks`。

### 4.2 后续修改后重新打包命令（macOS 仓库根目录执行）

```bash
/Users/bytedance/.local/share/uv/python/cpython-3.11-macos-aarch64-none/bin/python3 - <<'EOF'
import os, zipfile, xml.etree.ElementTree as ET

root = "/Users/bytedance/code/civ6-gameplay-tweaks"
out_zip = os.path.join(root, "dist", "Civ6GameplayTweaks-v2.zip")
os.makedirs(os.path.dirname(out_zip), exist_ok=True)

modinfo = ET.parse(os.path.join(root, "Civ6GameplayTweaks.modinfo")).getroot()
include_files = ["Civ6GameplayTweaks.modinfo", "README.md"] + [
    el.text.strip() for el in modinfo.findall("./Files/File") if el.text
]

with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for rel in include_files:
        zf.write(os.path.join(root, rel), arcname=f"Civ6GameplayTweaks/{rel}")
print("Packaged:", out_zip, len(include_files), "files")
EOF
```

## 5. Windows 实机联调清单与重点关注项

1. **基础加载与日志检查（原版风云变幻 + 开启 BBG 各测一次）**：
   - 打开 `Documents\My Games\Sid Meier's Civilization VI\Logs\Database.log`，确认无 SQL 错误及 `BARBARIAN_TECH_PERCENT` 被正确覆写为 `100`。
   - 打开 `Lua.log`，确认无 `nil value`、`attempt to call` 或缺失 `LOC_CGT_*` 标签报错。
   - 通过 FireTuner 或数据库浏览器确认九类 `PSEUDOYIELD_GPP_*` 的 `DefaultValue` 均为 `0.25`，并确认所有城邦均生成 `CGT_CS_WAR_BLOCK_*` 修饰器。
2. **城邦宣战矩阵（单人）**：
   - 宗主宣友：攻击方不能宣战其城邦；单位攻击与 AI 宣战同样被拦截。
   - 宗主同盟：攻击方不能宣战其城邦。
   - 宗主刚停战：攻击方在停战保护期内不能宣战其城邦；保护期结束后回合刷新即解除。
   - 宗主可被宣战：攻击方可以宣战其城邦，但不会因此与宗主开战。
   - 已与宗主交战：攻击方可以宣战其城邦。
   - 宗主易主：城邦限制应在下一次影响力、外交或回合事件后同步。
   - 多人模式：确认脚本完全跳过，并连续完成至少 20 个回合，检查 `net_message_debug.log` 中所有 `NetSyncSnapshot` 均为零差异。
3. **重点运行时 API 实测点**（静态检查无法验证 C++ 引擎绑定返回值）：
   - `CGT_EraScore.lua` 中 Gameplay 上下文的 `pReligion:GetFaithYield()` 是否正常返回数值；若某补丁版 Gameplay 上下文未暴露该方法，需改用 UI 侧读取并通过 `EXECUTE_SCRIPT` 上报或改为城市/回合计算。
   - `CGT_Barbarians.lua` 中 `pBarbTechs:SetTech(idx, false)` 撤销蛮族科技后，与 `BARBARIAN_TECH_PERCENT = 100` 配合是否能稳定压住蛮族不提前产高级兵；同时检查单营地累计出兵至第 6 个单位时是否被清除且地图旗帜无残留。
   - `CGT_MilitaryEngineer.lua` 中：
     - BBG 下是否按“科学理论 + 1 铁”正确启用并扣减资源；原版是否按“蒸汽动力 + 1 铁 1 煤”扣减资源。
     - `UnitPanel` 注入两按钮后，在 BBG 替换版 `UnitPanel` 上面板宽度与图标排布是否正常对齐、无遮挡。
     - `RouteBuilder.SetRoutePillaged(curPlot, false)` 修复被掠夺道路/铁路时是否生效。
     - 跨山脉隧道（`PlaceUnit`）、渡河、涉水（有/无造船术、制图学）、途中遇友方/盟友支援单位占位暂停、资源耗尽暂停补给后恢复、手动拖动取消、保存读档后继续修路。
     - 城市间转移按钮在己方市中心内外、城市无空位（已有支援单位）时的禁用提示与成功传送后移动力清零表现。
   - `CGT_EraScore.lua` 中：当前时代完成高一时代科技/市政时立刻 `+1` 时代分；回合 `10, 20, 30...` 净金币与信仰第一名各 `+1` 时代分（并在首都上方显示浮动提示）。
