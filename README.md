# Civ6 Gameplay Tweaks

自用的《文明 6：风云变幻》（Windows 最新版）规则与体验增强 Mod，兼容 **Better Balanced Game (BBG)**。

## 功能列表

### 1. 基础与兼容性
- 依赖资料片：`Expansion: Gathering Storm`（`4873eb62-8ccc-4574-b784-dda455e74e68`）。
- 兼容 **Better Balanced Game (BBG)**（在 `.modinfo` 中声明软引用与高加载优先级）：
  - 不使用 `ReplaceUIScript` 或 `ImportFiles` 覆盖原版或 BBG 的 `UnitPanel`、`TradeOverview`、`WorldRankings` 等 UI 脚本。
  - 自动修路逻辑在运行时动态读取数据库中 `ROUTE_RAILROAD` 的前置科技（原版为蒸汽动力，BBG 为科学理论）及每格资源消耗（原版为 1 铁 + 1 煤，BBG 为 1 铁）。
  - 统计存活主要文明时自动排除 BBG 的 `LEADER_SPECTATOR` 观战者。

### 2. 蛮族营地优化（`Data/CGT_GameplayTweaks.sql`、`Scripts/CGT_Barbarians.lua`）
- **单营地全局产兵上限 5 个**：按营地地块生命周期累计记录由该营地产生的蛮族战斗/侦察单位，达到 5 个后新生成的单位立即移除，且已死亡单位不返还配额（不影响营地俘获的玩家开拓者/建造者等平民单位，也不误杀非营地生成的游击队/叛军）。
- **科技同步存活文明平均水平**：将原生 `BARBARIAN_TECH_PERCENT` 设为 `100`，并在每回合开始及主要文明完成科技研究时，按当前存活主要文明平均已研究科技数及平均最高科技时代同步蛮族科技（保留青铜器以确保营地初期长矛兵防守逻辑正常）。
- **文艺复兴及之后禁止新建营地**：世界时代进入文艺复兴（`ERA_RENAISSANCE`）或更晚时代后，任何新建的蛮族营地会在添加时立即移除，并清理同回合伴随生成的初始营地单位。

### 3. 军事工程师自动化与城市转移（`Scripts/CGT_MilitaryEngineer.lua`、`UI/CGT_EngineerUnitPanel.*`、`UI/CGT_RailroadChooser.*`、`UI/CGT_EngineerTransferChooser.*`）
- 保留军事工程师原有全部能力（建造改良、山脉隧道、手动修路、加速区域等）。
- **自动修建铁路**：
  - 复用商人单位“建立商路”图标与侧滑选城界面。
  - 仅当军事工程师位于己方城市市中心、拥有剩余移动力且已解锁铁路科技时启用。
  - 使用 `TradeManager:GetTradeRoutePath` 进行与商人完全一致的寻路，并在地图上预览商路路线。
  - 按路线单向逐格移动并自动修建铁路，到达终点城市即完成（无需像商人那样往返；若终点为外邦城市，抵达城市外相邻格即视作完成）。
  - 每修一格铁路消耗 1 移动力与对应战略资源；资源不足或前方格被己方支援单位占用时原地暂停等待，路线因战争/失守/失去开放边界受阻或手动移动该单位时自动取消任务。
- **城市间转移**：
  - 复用商人单位“转移到其他城市”图标与侧滑选城界面，位于己方市中心且有剩余移动力时，可立即转移至另一座空闲的己方城市（消耗本回合全部移动力）。

### 4. AI 伟人获取倾向（`Data/CGT_GameplayTweaks.sql`）
- 将九类伟人的 AI 基础价值（`PSEUDOYIELD_GPP_*`）统一降至游戏当前值的一半。
- 该调整影响 AI 对伟人点数来源与伟人本身的估值，不改变玩家或 AI 实际获得的伟人点数；领袖议程与胜利策略的专项加成仍然保留。

### 5. 城邦宣战与宗主外交状态（`Data/CGT_GameplayTweaks.sql`、`Scripts/CGT_CityStateWarRules.lua`、`UI/CGT_CityStateWarSync.*`）
- **单人与多人联机均启用**：核心规则只在同步的 `GameEvents` 中运行，回合内外交/同盟/影响力/迁都/解放等本地 UI 事件通过 `UI/CGT_CityStateWarSync.lua` 发送 `PlayerOperations.EXECUTE_SCRIPT` 复制到联机同步队列中刷新，不在客户端本地事件中直接改写共享状态；动态修饰器挂载于 `BUILDING_PALACE`（仅首都实例化）。
- 城邦存在宗主时，对城邦的宣战资格跟随攻击方可否向该宗主宣战：宗主处于宣友、同盟或停战保护期时，攻击方也不能宣战其下属城邦。
- 如果攻击方已经可以与宗主开战或已处于和宗主的战争中，则可以宣战该宗主下属的城邦，但仍受城邦自身原有的停战等限制。
- 宣战城邦只改变攻击方与城邦之间的战争状态，不会自动向宗主宣战。城邦易主宗主后，限制会在下一次同步外交、影响力或回合事件刷新时生效。
- 实现使用动态数据库修饰器约束引擎判定，不做单位攻击后自动停战的滞后处理，也不会把所有宗主城邦永久锁死。

### 6. 时代分机制调整（`Scripts/CGT_EraScore.lua`）
- **超前研究加分**：主要文明每研究完成 1 项所属时代严格高于当前世界时代的科技或市政，立即获得 `+1` 时代分。
- **每 10 回合经济/信仰领跑加分**：当游戏回合数满足 `currentTurn > startTurn` 且 `currentTurn % 10 == 0` 时，检测所有存活主要文明的当前回合净金币收入（`GetGoldYield() - GetTotalMaintenance()`）与回合信仰产出（`GetFaithYield()`），最高者（收入需大于 0，并列第一均生效）各获得 `+1` 时代分。

## 安装方式（Windows Steam / Epic 版）

将本仓库整个目录复制到：

```text
Documents\My Games\Sid Meier's Civilization VI\Mods\civ6-gameplay-tweaks
```

确保目录内直接包含 `Civ6GameplayTweaks.modinfo` 以及 `Data/`、`Scripts/`、`Text/`、`UI/` 子目录，并在游戏“额外内容 -> 模组”中勾选启用。

## 自测与日志排查

1. **Mod 加载与数据库检查**：启动一局风云变幻对局（可分别测试原版风云变幻与开启 BBG），退出后检查：
   - `Documents\My Games\Sid Meier's Civilization VI\Logs\Database.log`：确认无外键错误或 SQL 报错。
   - `Documents\My Games\Sid Meier's Civilization VI\Logs\Lua.log`：确认无运行时脚本错误或缺失的 `LOC_CGT_*` 文本标签。
2. **蛮族规则**：观察单营地累计产生第 6 个单位时被拦截、蛮族科技随多文明平均进度变化、进入文艺复兴后不再出现新营地。
3. **AI 伟人倾向**：分别在原版风云变幻与 BBG 中开局，确认 `PseudoYields` 中九类 `PSEUDOYIELD_GPP_*` 均为 `0.25`，且 AI 的伟人点数来源估值明显降低。
4. **城邦宣战（单人及多人联机）**：先用宣友、同盟和停战期分别测试宗主，再测试可开战及已开战状态；确认城邦按钮、单位攻击与 AI 宣战三条路径均遵循同一条件，并确认向城邦宣战不会把宗主拖入战争。多人联机下需连续测试多个回合，确认回合内结盟/宣友/送使者后限制实时同步且 `net_message_debug.log` 无非零同步差异。
5. **军事工程师**：检查市中心内外按钮可用状态与悬浮提示，测试跨城（含跨己方/开放边界城邦/含山脉隧道或水域）单向自动修路、资源耗尽暂停与恢复、读档续跑、取消任务、以及城市间转移功能。
6. **时代分**：在当前时代完成下一时代科技/市政时确认立即 `+1` 时代分；在回合数为 10 的倍数时检查回合净金币最高与信仰最高文明各 `+1` 时代分。
