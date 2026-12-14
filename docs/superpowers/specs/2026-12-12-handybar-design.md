# HandyBar 设计文档

> 日期：2026-12-12 · 状态：待 builder 审查 + owner 批准
> 前置研究：`默认项目/docs/HandyBar-可行性评估.md`（含 PowerToys 32 模块分级、许可核实记录）

## 1. 意图与背景（Why）

做一个**常驻 macOS 菜单栏的原生工具箱**：

1. 选择性吸收 PowerToys 的功能理念（不做全量移植——PowerToys 约 100 万行 Windows 代码，且多数模块与 Windows Shell 深度绑定），用 Swift 原生重写适合 macOS 的模块。
2. 第一个落地模块：**AI 图片放大**（对标 Upscayl 的核心能力），但**完全不接触 Upscayl 的 AGPL-3.0 代码与二进制**，改用 BSD-3 的 Real-ESRGAN 架构 + 官方权重，走 Apple 原生 Core ML/神经引擎路线。
3. **自动化测试与功能代码同步开发**，最大限度减少人工验证（owner 明确要求）。

许可合规是硬约束：Upscayl 主仓库与引擎仓库 `upscayl-ncnn` 均为 AGPL-3.0（已核实）；Real-ESRGAN 架构与官方权重为 BSD-3，上游 `Real-ESRGAN-ncnn-vulkan` 为 MIT。本设计只使用后两者生态内的原料。

## 2. 目标 / 非目标 / 反目标

**目标**
- 菜单栏常驻 app（MenuBarExtra），随点随用，低打扰
- Upscayl 等效核心能力：选图、多模型、2x/4x、批量队列、进度、输出管理
- 许可干净：仓库内零 AGPL 代码/二进制/模型
- 测试金字塔 + GitHub Actions CI 从第一个 commit 就存在；功能开发以自动化验证收口，人工只做最终抽查
- 模块化架构：后续 PowerToys 风格模块（取色、OCR、批量重命名等）可增量加入

**非目标（v1 不做）**
- Intel Mac 支持（仅 Apple Silicon，macOS 14+；需要 Intel 时再评估 MPS 回退）
- Mac App Store 分发（沙箱与私有 API 限制；走 Developer ID + 公证）
- PowerToys 全量功能对齐；Windows/Linux 支持
- Upscayl 的社区微调模型（remacri、ultramix-balanced、digital-art、ultrasharp、high-fidelity——许可未逐一核实，v1 不捆绑；将来核实后可作为"用户自备模型"导入功能）
- 视频放大（架构上预留，v1 只做图片）

**反目标（做了就算失败）**
- 任何形态地捆绑/链接/复制 upscayl 或 upscayl-ncnn 的代码、二进制、模型文件
- 复制 Upscayl 的 UI 代码（UX 可以重新实现，代码必须原创）
- 产品名/宣传暗示与 Microsoft 或 Apple 的关联（"PowerToys" 是微软商标；"Mac" 前缀受 Apple 商标指南约束——**产品最终命名 owner 尚未拍板，工程暂用 HandyBar 占位**）
- 依赖私有 API 的核心功能

## 3. 约束

- macOS 14 (Sonoma)+，Apple Silicon（M1–M5），Swift 6
- 分发：Developer ID + notarization + Sparkle 自动更新；公开 GitHub 仓库
- **HandyBar 自身许可：MIT**（提案，owner 未明确反对；引擎零 AGPL 接触后/MIT 是合法且社区友好的选择）
- Core ML 推理：fp16 ML Program，固定 tile 输入；计算单元 `.cpuAndNeuralEngine`，不可用时自动回退 `.cpuAndGPU`/`.cpuOnly`（CI 环境无 ANE 时也能跑）〔更新 2026-12-14：Phase 1 实际落地为 fp32 模型（fp16 未达 parity 门槛，owner 裁决）+ `.cpuAndGPU` 出厂配置——fp32 无法用 ANE，见 Phase 1 规格后注〕
- 模型来源：仅 xinntao/Real-ESRGAN 官方发布权重（BSD-3），由本仓库转换脚本自行转换 Core ML；**不使用 upscayl-ncnn 的任何发布产物**

## 4. 方案选择（Approaches）

引擎路线三选一（详见可行性评估报告 §4.2）：

| 方案 | 说明 | 结论 |
|------|------|------|
| **A. Core ML 原生**（已选） | BSD 权重自转 Core ML，Swift 推理，ANE 加速 | ✅ 许可干净 + Apple Silicon 最快 + 包体小 |
| B. 自编译 MIT 上游 ncnn-vulkan | 合法但走 Vulkan/MoltenVK，慢、不用 ANE、依赖重 | 仅当需要 Intel Mac 时重启评估 |
| C. 接受 AGPL | 捆绑 upscayl-bin，整体开源 AGPL | ❌ owner 明确要规避传染 |

UI 形态已定：**菜单栏常驻**（owner 指定）。备选的主窗口/Dock 形态不采用：工具箱场景下菜单栏随点随用、不占 Dock、与后续多模块扩展最契合。

## 5. 架构

### 5.1 应用骨架

- SwiftUI `MenuBarExtra`（menu bar 图标 + popover 面板）+ 必要时 AppKit 桥接
- 设置/关于用独立 Settings 窗口
- LaunchAgent 或 login item 自启（设置项，默认关）
- SPM 多 package 结构，为模块化做准备：
  - `HandyBarCore`：模块协议、设置存储、队列、通用 UI 组件（无第三方依赖）
  - `UpscalerKit`：Core ML 引擎、tiling、模型管理（可独立测试的 library）
  - `HandyBarApp`：菜单栏壳 + 各模块视图（薄）
  - `HandyBarTests` / `UpscalerKitTests` / 集成测试 target

### 5.2 模块系统（PowerToys 式，增量扩展）

```swift
protocol ToolModule {
    var id: String { get }
    var displayName: String { get }
    var icon: Image { get }
    @MainActor func makePanelView() -> AnyView   // 菜单栏 popover 内容
    @MainActor func makeSettingsView() -> AnyView? // 可选专属设置
}
```

- v1 只装 `UpscalerModule` + 骨架（设置、关于、更新）
- 后续 A 级模块（PowerRename、ImageResizer、awake、ColorPicker、PowerOCR…）按可行性评估报告 §3.2 的顺序逐个加入
- 模块间不互相依赖，统一经 `HandyBarCore`

### 5.3 Upscaler 模块

**菜单面板（主界面）**

```
┌ 菜单栏图标 ─────────────────────────────┐
│  [拖入图片区域 / 点击选择]               │
│  模型: [General 4x ▾]   倍率: (2x)(4x)  │
│  [开始放大]                              │
│  ─ 队列 ─                               │
│  photo.png  4x  ██████░░ 62%  [取消]    │
│  scan.jpg   2x  排队中                  │
│  输出: ~/Pictures/HandyBar-Upscaled  ⚙   │
└─────────────────────────────────────────┘
```

**引擎（UpscalerKit）**
- `UpscaleEngine`：加载编译后的 ML Program，`predict` 封装（autoreleasepool、Float16 输出缓冲复用）
- `TileProcessor`：大图分 tile（512 + 边缘 pad/反射填充，参考公开实践：固定 tile 输入 + overlap 混合；具体参数留给 builder 实测调优）
- `ModelManager`：内置默认模型 + 按需下载其余模型（从**自有** GitHub Releases 下载，带 SHA-256 校验）；模型清单与许可元数据随包
- `BatchQueue`：持久化队列（Application Support JSON），重启可恢复；并发度可控；单任务失败不阻塞队列〔更新 2026-12-14：重启仅恢复 `queued` 行——队列只承载 active work，终态行即时出队（owner 裁决，见 Phase 1 规格后注）〕
- 输出命名：`<原名>_handybar_<倍率>x_<模型>.<格式>`（避免与 Upscayl 命名混淆；前缀为占位，随最终产品名统一），格式默认 png，可选 jpg/webp

**v1 模型集（全部 BSD-3 官方权重，自行转换）**

| 模型 | 用途 | 分发 |
|------|------|------|
| RealESRGAN_x4plus (fp16, ~33MB) | 通用照片 4x，默认 | 随 app 捆绑 |
| RealESRGAN_x4plus_anime_6B (~9MB) | 动漫/插画 | 随 app 捆绑 |
| realesr-general-x4v3 (~2.4MB) | 通用/降噪，轻量 | 首次使用时下载 |

### 5.4 模型转换管线（一次性，脚本化 + 自动化验证）

1. `scripts/convert_models.py`：torch (MPS) + coremltools，官方 `.pth` → fp16 ML Program（固定 tile 输入）
2. **Parity oracle**：转换后立即与 PyTorch 参考输出比对 PSNR（阈值见 §6），不达标即构建失败
3. 转换产物发布到自有 GitHub Releases（**代理裁决**：v1 直接用 HandyBar 仓库的 Releases，模型总量 ~45MB 无需单独建库）；仓库内只存脚本、小型 golden 参考输出与哈希清单，不存大文件
4. 模型许可元数据文件（BSD-3 出处、SHA-256）随 Releases 发布
5. **Golden 生产与 CI 边界（代理裁决）**：PyTorch 参考输出由转换脚本在本机（torch MPS）**一次性**生成——合成输入图 + 代表性输出作为小型 golden 提交进仓库，完整尺寸 golden 放 Releases；**CI 不安装/运行 torch**，只做 Core ML 输出 vs 已提交 golden 的 PSNR/SSIM 比对。因此模型转换不在 Phase 0 关键路径上：Phase 0 用 MockUpscaleEngine + 合成 fixture 把骨架与全部非 ML 测试跑绿，Phase 1 转换完成后 parity 测试即刻接管

### 5.5 分阶段实施计划（从易到难，0→1 优先）

| 阶段 | 内容 | 收口标准 |
|------|------|----------|
| **Phase 0 · 地基** | 菜单栏壳 + 模块系统 + 设置 + Sparkle 骨架 + CI/测试骨架（MockUpscaleEngine + 合成 fixture） | 骨架可运行；全部非 ML 测试绿；CI 全绿 |
| **Phase 1 · 锚点** | 模型转换管线 + Core ML 引擎 + tiling + 批量队列（真实放大能力） | parity + golden E2E 绿；性能基线建立 |
| **Phase 2 · A 级易模块** | awake、ColorPicker、PowerOCR（Vision）、PowerRename、ImageResizer、LightSwitch、Hosts 等，逐个上线 | 每模块独立测试绿 |
| **Phase 3 · B 级** | ZoomIt、MouseUtils、launcher、Quick Look 扩展、KeyboardManager 等 | 每模块独立测试绿 |
| **Phase 4 · C 级（有条件）** | 窗口管理类（私有 API 逐个评估，可能放弃部分） | 单独评估报告 |

每阶段以"可运行 + 测试全绿的增量"收口，调试完成再进下一阶段（owner 要求：从易到难，便于 0→1 调试）。

### 5.6 UI 设计标准（Apple HIG）

- **标准依据**：Apple 官方 *Human Interface Guidelines*（macOS 篇）——menu bar app / MenuBarExtra 行为约定、SF Symbols 图标、原生控件（Picker/ProgressView/Form）样式、popover 与窗口层级、键盘快捷键、VoiceOver 可访问性。
- **交互稿先行**：开发前先出可评审的 UI 交互稿（mockup），owner 确认后再写 UI 代码，减少返工（owner 要求）。交互稿随本设计文档维护。
- **视觉语言**：跟随系统默认（light/dark mode、系统强调色），不自定义视觉语言；HandyBar 图标基于 SF Symbols（如 `wand.and.stars` / `sparkles`），保证与系统一致。
- **本地化**：✅ day 1 中英双语（String Catalog），第一个 commit 引入基建（2026-12-12 owner 拍板，见 §9）。
- **交互稿状态**：✅ v1 已获 owner 批准（2026-12-12，visual companion 会话 11130-1797075347）；UI 代码按稿实现，后续调整走增量评审。

## 6. 测试与 CI（一等公民，owner 要求）

原则：**每个功能合并前，"放大结果是否正确/性能是否达标/行为是否一致"全部由机器判定，人工零参与或仅抽查。**

### 6.1 测试金字塔

| 层 | 内容 | 工具 | 判定 |
|----|------|------|------|
| 单元测试 | tiling 切分/重叠/混合权重、队列状态机、输出命名/路径、设置持久化、模型清单解析 | Swift Testing | 断言 |
| 引擎 parity 测试 | Core ML 输出 vs PyTorch 参考输出：PSNR ≥ 45dB（fp32 对照）或视觉一致（fp16，SSIM ≥ 0.98）；单 tile vs 整图 seam 检查 | XCTest + 自写指标 | 阈值 |
| Golden E2E | fixture 图片 → 完整管线 → 输出与 golden 比对（PSNR/SSIM 阈值）；批量、取消、重启恢复场景 | XCTest + 脚本 | 阈值 |
| 性能回归 | 每 tile 耗时、整图耗时基准；超过基线 X% 即警告 | benchmark job | 阈值 |
| UI 测试 | app 启动常驻、菜单栏菜单项、设置窗口可达、popover 可打开（XCUITest 对 MenuBarExtra 支持有限——**架构上以薄 UI 规避**：逻辑全在可测类型里，UI 只做绑定；popover 内部交互以 Core 层测试覆盖为主） | XCUITest | 存在性/可达性 |
| 模型完整性 | 捆绑模型哈希校验、Releases 下载校验 | 单测 + CI | 哈希 |

### 6.2 关键约束与对策

- **fixture 与 golden 图片来源必须许可干净**：不用 Upscayl 仓库内的示例图（受 AGPL 仓库约束）；用自生成图（合成纹理/渐变/噪声）+ 公有领域/CC0 照片，仓库内记录来源清单
- **CI 真实性**：GitHub Actions `macos-14`/`macos-15` arm64 runner 是真实 Apple Silicon 硬件，Core ML 真实推理；ANE 不可用时引擎自动回退 GPU/CPU，parity 测试在 CPU 对照下判定数值正确性，性能测试仅警告不阻塞
- **推理耗时控制**：parity/E2E 用 ≤512×512 小 fixture；完整尺寸图放 nightly benchmark
- **TDD 顺序**（我的提案，owner 可否决）：`TileProcessor`、`BatchQueue`、parity/golden 测试**测试先行**（先写失败的测试与 golden 基线，再写实现）；UI 绑定层后行
- CI job 顺序：lint/build → 单元测试 → parity → E2E golden →（nightly）性能基准；PR 必须全绿才建议合并

### 6.3 人工参与的边界（诚实声明）

自动化能覆盖：数值正确性、行为一致性、性能回归、打包完整性。
自动化覆盖不了、仍需人工的只有两件事：**最终视觉审美抽查**（放大效果"好不好看"）与**首次真机权限/ notarization 流程**。设计目标是在这两项之外零人工。

## 7. 分发与更新

- Developer ID 签名 + notarization（notarytool）；`xcodebuild archive` + fastlane 或纯脚本均可，builder 定
- Sparkle 2 自动更新（feed 指向自有 GitHub Releases）
- 公开仓库 + MIT LICENSE + 第三方组件许可清单（NOTICE：Real-ESRGAN BSD-3、ncnn 如未来使用 ISC、Sparkle MIT/LGPL 注意、coremltools 等）

## 8. 留给 builder 的决定

以下不改变"做什么"，实现者可自行定夺：tiling 具体参数（tile 大小/overlap/pad 策略）、PSNR/SSIM 阈值精确值、CI runner label 与缓存策略、Sparkle feed 细节、Settings 窗口信息架构、错误提示文案。

## 9. Owner 决策记录（2026-12-12 拍板）

1. **产品命名**：✅ 内部代号定稿 **HandyBar**（2026-12-12 owner 拍板）。一次性替换已完成：本地目录/仓库名、设计文档文件名、输出前缀（`_handybar_`）；bundle ID 定为 `com.exitcode139.handybar`。**对外发布名留到发布前做商标核查**（避开 Apple「Mac」前缀与 Microsoft「PowerToys」同类联想），不阻塞开发。
2. **MIT 许可**：✅ 已确认。
3. **v1 模型集**：✅ 已确认三模型（§5.3 表格）：x4plus fp16 + anime_6B 随包捆绑，x4v3 按需下载；全部 BSD-3 官方权重、自行转换，不用社区微调模型。
4. **Apple Developer 账号**：✅ 未就绪 → Phase 0 走**无签名本地开发**；Developer ID 签名 + 公证 + Sparkle 作为独立里程碑后补；模型 Releases 仓库可先建（公开下载不依赖签名）。
5. **输入格式与尺寸上限**：✅ 按提案：PNG/JPEG/HEIC/TIFF/WebP（ImageIO 可解码即可），无硬分辨率上限，>50MP 软警告。
6. **本地化**：✅ day 1 中英双语（String Catalog），第一个 commit 引入本地化基建。
