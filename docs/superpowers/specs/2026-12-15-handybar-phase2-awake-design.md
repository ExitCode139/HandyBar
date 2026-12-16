# HandyBar Phase 2 · 地基④ 设计：awake 模块（A 级 PowerToys 模块第一个）

> 2026-12-15 · 状态：**已批准（fe7d9bd）+ 计划已产出（db122c2/589e3b7）+ 实施完成** · 前置：地基①②③ 已合并（main @ 4e5cb6d）
> 上游决策：路线图「④ A 级模块自 awake 起逐个上线」（流式设计文档 §106、主设计文档 §5.2/Phase 2 表）；
> 可行性评估：awake = 防睡眠，`IOPMAssertionCreate` 公开 API，预估 <1 周，无 TCC 权限摩擦。

## 1. 意图与 why

地基包（①流式混合 / ②perf 方法学 / ③基线重录）全部落地后，Phase 2 进入功能模块阶段。
awake 是路线图指定的第一个 A 级模块：纯用户态公开 API、零权限摩擦、<1 周体量，
适合作为「模块逐个上线」模式的首个验证——跑通「planned → available」的完整上线流程，
为后续 color-picker / power-rename 等模块铺路。

差异化定位（可行性评估 §3.3）：把 A 级模块 + 放大器等整合进统一菜单栏工具箱，
而不是复刻 PowerToys 全量。awake 的 macOS 等价物是 Amphetamine/Caffeine——
本模块对齐其核心价值（时长化防忘关），不追求全功能。

## 2. 范围（owner 拍板：B 档「标准」）

**做**：

1. **保持唤醒开关**：开 = 防系统睡眠；关 = 释放全部断言。
2. **时长**：无限期 / 30 分钟 / 1 小时 / 2 小时 / 自定义（1–1440 分钟）。
   定时模式到点自动失效（倒计时归零 → 自动 deactivate）。
3. **显示器睡眠开关**：默认**关**（= 屏幕常亮，下载/演示场景）；打开则屏幕可休眠、系统仍醒。
   激活期间可实时切换（重建断言集）。
4. **菜单栏图标状态**（owner 拍板 A 案）：激活时整图标切换
   `sparkles` → `cup.and.saucer.fill`（咖啡杯，Caffeine 式「保持清醒」语义）。
   倒计时只在窗口内显示，菜单栏不加文字。理由：无限期模式的最大风险是
   「忘了机器正被保持唤醒」，图标是 24/7 可见的安全网。
5. **模块上线**：`AwakeModule` `.planned` → `.available`；面板 tap 路由到专属窗口；
   注册表测试同步更新。

**不做（non-goals）**：

- 「直到指定时刻」与计划任务（C 档，owner 已排除）。
- 登录自启 / 状态持久化（C 档，owner 已排除；断言为进程生命周期，app 退出由 OS 自动回收）。
- 磁盘 idle 断言、独立菜单栏入口（Caffeine 式右键菜单）、调色板/历史取色。
- 防锁屏语义：断言不阻止锁屏/屏保（见 §8 已知限制，文档如实记录，不假装能防）。

## 3. 交互形态（owner 拍板：A 案「独立小窗口」，upscaler 同模式）

点面板 awake 行 → 打开专属小窗口（`Window` scene，id `awake`，defaultSize ~360×260）；
`NSApp.activate(ignoringOtherApps:)` 前置（LSUIElement 已知处理，同 upscaler）。
面板保持纯模块列表，不引入内嵌展开（该模式不随模块数扩展）。

```
┌ 保持唤醒 ──────────────────────────┐
│  保持系统唤醒              [● 开]  │
│                                    │
│  时长   (无限期) (30 分钟)         │
│         (1 小时) (2 小时) (自定义) │
│                                    │
│  剩余 47:12 · 到点自动失效          │
│  □ 允许显示器睡眠                  │
│                                    │
│  未激活——系统按电源设置睡眠         │
└────────────────────────────────────┘
```

- 自定义时长 = 分钟数输入（TextField，1–1440，越界即提示不生效）。
- 底部状态行如实反映当前状态（未激活 / 激活中·无限期 / 激活中·剩余 mm:ss）。
- 测试钩子：`HANDBAR_OPEN_AWAKE=1` 启动即开 awake 窗口（与 `HANDBAR_OPEN_UPSCALER` 对称，
  XCUITest 无法点菜单栏图标的既知限制）。

## 4. 技术方案

### 4.1 断言（IOPM，公开 API，无 TCC）

- 系统睡眠：`kIOPMAssertionTypePreventUserIdleSystemSleep`——防**闲置**系统睡眠；
  用户显式睡眠（苹果菜单）仍然允许（PowerToys Awake 同语义，有意为之）。
- 显示器睡眠（「不允许显示器睡眠」时叠加）：`kIOPMAssertionTypeNoDisplaySleep`。
- 释放：`IOPMAssertionRelease`；进程退出时 OS 自动回收全部断言（无泄漏路径）。
- 激活期间切换显示器睡眠开关 → 释放旧断言集 → 按新开关重建。
- 创建失败（非 `kIOReturnSuccess`）→ **保持未激活 + UI 如实报错**（A1：不伪造成功）。

### 4.2 代码分层（镜像 upscaler 先例，控制器进 Kit 保可测）

| 位置 | 内容 | 先例 |
|---|---|---|
| `HandyBarKit/Awake/AwakeEngine.swift` | 引擎协议：`isHeld` / `acquire(blockDisplaySleep:) -> Bool` / `release()` | `UpscaleEngine.swift` |
| `HandyBarKit/Awake/IOPMAwakeEngine.swift` | 真实实现（薄层 IOPM 封装，持系统/显示两个 assertion ID） | `CoreMLEngine.swift` |
| `HandyBarKit/Awake/MockAwakeEngine.swift` | 测试 mock（记录 acquire/release 调用序列） | `MockUpscaleEngine.swift` |
| `HandyBarKit/Awake/AwakeController.swift` | `ObservableObject` 状态机 + 倒计时（**进 Kit**：零 app 依赖，HandyBarKitTests 可直接单测） | `BatchQueue.swift`（ObservableObject 在 Kit 的先例） |
| `Sources/HandyBar/Awake/AwakeWindowView.swift` | 窗口 UI（开关/时长/倒计时/显示器睡眠/状态行） | `UpscalerWindow.swift` |
| app 侧接线 | `Window(id: "awake")` scene、面板 tap 路由、图标切换、env 钩子 | upscaler 同点位 |

> 与 `UpscalerController`（app 侧）不同：awake 控制器不触碰 Settings/输出目录等 app 关注点，
> 是纯状态机 + 引擎调用——放 Kit 可被现有单测 target 覆盖（HandyBarKitTests 仅依赖 Kit）。

### 4.3 状态机与倒计时

```
AwakeState: .inactive
          | .active(duration: AwakeDuration, startedAt: Date, expiresAt: Date?)
AwakeDuration: .indefinite | .minutes(Int)   // 1...1440，preset = .minutes(30/60/120)
```

- `activate(duration)`：acquire 断言（blockDisplaySleep = !allowDisplaySleep）→ 进 `.active`；
  定时模式 `expiresAt = startedAt + duration`。
- 激活期间 1s Timer（墙钟 `Date` 基准——系统睡眠不暂停倒计时，时间照走）发布剩余时间；
  归零 → 自动 `deactivate()`。
- `deactivate()`：release 全部断言、停 Timer、回 `.inactive`。
- 窗口关闭不影响激活态（控制器是 app 生命周期 `@StateObject`，窗口只是视图）。
- 断言与时长解耦：切换时长选项不触碰断言（断言是二值的），只改控制器簿记与 expiresAt。

### 4.4 图标与面板

- `MenuBarLabelView`：`awake.isActive ? "cup.and.saucer.fill" : "sparkles"`；
  `AwakeController` 经 `environmentObject` 注入（面板 + label 同注入，scene 内容层）。
- 面板：`AwakeModule.availability = .available`；tap 路由从 upscaler 单点扩为
  「模块 id → 窗口 id」映射（image-upscaler → upscaler、awake → awake），
  后续模块上线按此模式扩展。面板行高/分组不变（行数不变，仅 planned→pinned 移动），
  `.frame(height: 360)` 维持。

## 5. 测试策略

| 层 | 内容 |
|---|---|
| `AwakeControllerTests`（Kit 单测，MockAwakeEngine） | 无限期激活/取消；定时激活 expiresAt 计算；tick → 剩余更新；到期自动 deactivate + release；激活中切实显示器睡眠 → 按新参数重建；未激活切开关 → 仅记录；acquire 失败 → 保持 inactive + 报错；时长边界（1/1440 钳制） |
| `IOPMAwakeEngineTests`（真 API 冒烟） | acquire（两种 blockDisplaySleep）→ isHeld → release → 未持有；round-trip 返回成功（任何 Mac 可跑，无权限要求） |
| `ModuleRegistryTests` 更新 | awake 从 planned 钉列表移出，新增「awake available / phase 2」钉 |
| 本地化 | 新增 15 键 en + zh-Hans（§6），`check_localization.py` 全绿（68 → 83）；验收修复再加 `awake.duration.custom.hint` → 84（docs pass 回填，2026-12-16） |
| UI | `SmokeUITests` 增 awake 窗口用例（经 `HANDBAR_OPEN_AWAKE` 钩子）；执行环境同既有 UI 套件（owner GUI 会话人工验收，既知模式） |
| 既有回归 | KitTests 全量 + scripts 单测全绿；perf 门禁不受影响（纯 CPU/系统 API，不涉 CoreML） |

## 6. 本地化键（en + zh-Hans，`module.awake.title` 已存在）

`window.awake.title` · `awake.toggle.label` · `awake.duration.label` ·
`awake.duration.indefinite` · `awake.duration.30m` · `awake.duration.60m` ·
`awake.duration.120m` · `awake.duration.custom` ·
`awake.duration.custom.placeholder` · `awake.duration.custom.error` ·
`awake.remaining.format`（剩余 %1$@ · 到点自动失效） · `awake.allowDisplaySleep` ·
`awake.status.inactive` · `awake.status.active.indefinite` · `awake.status.active.timed` ·
`awake.error.acquire`

> 验收修复追加（2026-12-16，见 `2026-12-16-handybar-awake-custom-input-fix-design.md`）：
> `awake.duration.custom.hint`（输入框下常驻提示「按回车生效」）。awake 家族共 16 键，全库 84 键。

## 7. 约束

- macOS 15.x / M2 Max 目标机；IOPM 断言 API 多年稳定，无版本风险。
- 无第三方依赖、无 TCC 权限、无沙箱特殊处理（app 非 MAS 分发，可行性 §3.4 既定）。
- 本地化双语硬门（`check_localization.py`）；零 AGPL 污染（全自写代码）。
- 提交/合并节奏照旧：owner 停止点（设计批准 → 计划批准 → 合并/push 批准）。

## 8. 已知限制（如实记录进文档与 UI 文案，不假装）

1. **翻盖睡眠不防**：合盖（无外显/电源）时系统仍睡——macOS 行为，断言不覆盖。
2. **不防锁屏/屏保**：断言只防显示器**睡眠**与系统**闲置睡眠**；锁屏策略照旧生效。
3. **显式睡眠仍允许**：苹果菜单「睡眠」不被断言阻止（PreventUserIdleSystemSleep 语义，有意）。
4. **倒计时为墙钟**：系统睡眠期间时间照走，唤醒后剩余时间按真实流逝计算（不暂停）。

## 9. 留给 builder 的（计划阶段定）

> **回填（2026-12-16）**：以下各项已在实施计划定稿，见
> `docs/superpowers/plans/2026-12-15-handybar-phase2-awake.md` §「Builder 决策」D1–D7。

- 自定义时长输入的具体交互（TextField 即时校验 vs 确认按钮）与越界提示文案。
- Timer 实现选型（`Timer.scheduledTimer` vs `DispatchSourceTimer`，MainActor 归属）。
- 面板 tap 路由映射的具体形态（字典 vs switch）。
- 图标切换的 SwiftUI 细节（`MenuBarExtra` label 的 environmentObject 注入点位验证）。
- 任务切分与 TDD 顺序（writing-plans 产出）。

## 10. Approaches 记录（对话中已定）

- **功能范围**：A 极简（仅无限期开关）/ **B 标准（时长 + 显示器睡眠开关 + 图标状态，选定）** /
  C 完整（+直到指定时刻 + 自启持久化，混入分发话题，排除）。选 B：「忘关」是这类工具的
  经典痛点，时长是 awake 核心价值（PowerToys Awake 主力形态）；A 缺时长只剩半个模块。
- **交互形态**：**A 独立小窗口（选定，upscaler 同模式）** / B 面板内嵌展开（新交互形态，
  不随模块数扩展）/ C 菜单栏图标直出菜单（MenuBarExtra .window 不原生支持右键菜单，
  与工具箱定位冲突）。
- **图标状态**：**A 整图标切换（选定）** / B sparkles 叠徽标（小尺寸渲染糊、醒目度低）/
  C 不变（窗口一关零外显，忘关风险回来，等于放弃 B 档承诺）。