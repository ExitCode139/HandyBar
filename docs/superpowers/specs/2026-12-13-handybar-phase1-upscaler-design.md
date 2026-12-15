# HandyBar Phase 1 · 图片放大器（Upscaler）设计文档

- **日期**：2026-12-13
- **状态**：✅ 已批准（owner 2026-12-13；builder check 完成，开放问题均由 owner 拍板）
- **上游文档**：`docs/superpowers/specs/2026-12-12-handybar-design.md`（下称「主规格」，§5.3/5.4/5.5/6/9 为本文档的依据，本文档不重复其已决事项，只补充 Phase 1 落地细节）

## 1. 意图与背景（Why）

Phase 0（菜单栏壳 + 模块系统 + 设置 + Sparkle 骨架 + CI/测试骨架）已合并到 `main` 并通过 owner 人工验收。Phase 1 是主规格 §5.5 的「锚点」阶段：把面板里的「图片放大」从占位变成**真实可用的 AI 放大能力**，并借此把整条「模型转换 → Core ML 推理 → 分 tile → 批量队列 → UI」链路和 parity/golden 测试体系一次立起来。此后 Phase 2+ 的模块复制的是这套已验证的骨架。

## 2. 目标 / 非目标 / 反目标

### 目标（收口标准，全部机器判定）

1. **模型转换管线**：`Scripts/convert_models.py`（torch MPS + coremltools）把官方 RealESRGAN `.pth` 转为 fp16 ML Program（固定 tile 输入）；产物发布到 HandyBar 仓库自有 GitHub Releases。
2. **Parity oracle**：转换后立即与 PyTorch 参考输出比对（PSNR/SSIM），不达标即失败；脚本入库、可重复运行。
3. **TileProcessor**：大图分 tile（512 + overlap 混合），接缝检查测试钉死行为（TDD）。
4. **CoreMLEngine**：真实 `UpscaleEngine` 实现；`.cpuAndNeuralEngine` 计算单元 + CPU 回退；协作式取消；进度上报 seam；autoreleasepool/缓冲复用（主规格 §5.3）。〔更新 2026-12-14：实际捆绑三模型均为 fp32（fp16 未达 SSIM ≥ 0.98 parity 门槛，owner 裁决）；fp32 无法用 ANE，`.cpuAndNeuralEngine` 退化为纯 CPU（慢 ~13×），出厂配置改 `.cpuAndGPU`，parity 重验通过（阈值不变）〕
5. **BatchQueue**：持久化队列（Application Support JSON），重启可恢复；并发度可控；单任务失败不阻塞队列；可取消（TDD）。〔更新 2026-12-14（owner 裁决）：「重启可恢复」收窄为仅 `queued` 行——队列只承载 active work（queued/running），终态行（completed/failed/cancelled/interrupted）离开 active 态即出队，重启不复活任何历史〕
6. **ModelManager**：捆绑模型（x4plus fp16 ~33MB、anime_6B ~9MB）+ 按需下载（realesr-general-x4v3 ~2.4MB，首次使用时从自有 Releases 下载，SHA-256 校验）。
7. **Upscaler 独立窗口 UI**（形态 A，见 §4）；按主规格 §5.6「交互稿先行」：先出可评审交互稿，owner 批准后才写 UI 代码。
8. **输出**：png/jpg；命名 `<原名>_handybar_<倍率>x_<模型ID>.<扩展名>`（主规格 §5.3）。
9. **CI**：新增 parity job 与 golden E2E job（**不装 torch**，Core ML 输出 vs 已提交 golden 比对）；性能基线 job（仅警告不阻塞）。
10. **倍率**：4x 原生推理；2x = 4x 推理 + 高质量下采样（见 §4 裁决）。

### 非目标（本阶段不做）

- 其他模块（awake/ColorPicker/OCR 等，Phase 2+）。
- Developer ID 签名 + 公证（独立里程碑，owner 账号未就绪，主规格 §9.4）。
- 原生 x2 模型转换（2x 走下采样路径；原生 x2 权重留作未来增量）。
- WebP **输出**编码（WebP 仅作为输入解码格式，主规格 §9.5）。
- Windows/Linux；社区微调模型；模型微调。

### 反目标（做到即失败）

- 任何 AGPL 污染（不复制 Upscayl 仓库的代码/资源/示例图；fixture 与 golden 全部自生成或 CC0，主规格 §6.2）。
- 大文件进 git 仓库（模型与完整尺寸 golden 只放 Releases；仓库只存脚本、小型 golden、哈希清单）。
- CI 安装或运行 torch。
- 破坏 Phase 0 既有 `UpscaleEngine` 协议、Mock 实现与测试的兼容性。

## 3. 约束

- macOS 14+、Apple Silicon（arm64）、Swift 5 语言模式、无签名本地开发。
- 许可：RealESRGAN 官方权重 BSD-3、自行转换；NOTICE/第三方许可清单随包更新。
- 交互稿先行（owner 规矩，主规格 §5.6）：UI 代码前必须有 owner 批准的可评审稿。
- TDD 顺序（主规格 §6.2 提案，owner 未行使否决权）：TileProcessor、BatchQueue、parity/golden 测试**测试先行**；UI 绑定层后行。
- CI：GitHub Actions macos arm64 真实硬件做 Core ML 推理；parity/E2E 用 ≤512×512 小 fixture；完整尺寸图放 nightly。
- 验收边界：owner 在 Xcode 人工验证 UI（agent shell 无法模拟菜单栏点击/窗口交互）；数值正确性全部机器判定。
- 转换环境：仓库内 venv（不动系统 Python），torch + coremltools 安装量 GB 级，一次性执行；转换在 owner 本机（torch MPS）完成。

## 4. 方案选择（Approaches）

### 4.1 UI 形态：A 独立窗口（owner 拍板 2026-12-13）

- **A. 独立窗口（选定）**：点面板「图片放大」行打开专门窗口；拖拽区、模型选择、倍率、队列进度、取消、输出目录设置在窗口内展开。理由：PowerToys 式成熟形态；队列/进度/拖拽在窗口里宽敞自然；菜单栏面板保持模块列表不变，Phase 2+ 模块各自有去处。
- **B. 面板内切换（否决）**：点「图片放大」后面板内容替换为放大界面（主规格 §5.3 原始草图形态）。否决理由：300pt 宽面板放队列+进度条局促；MenuBarExtra 面板拖入文件不顺手；与已验收的 Phase 0 面板形态冲突。

### 4.2 其余实现裁决（builder 决定，owner 可否决）

以下为主规格 §8「留给 builder 的决定」在 Phase 1 的具体化：

1. **进度上报 seam**：现有 `UpscaleEngine` 最小协议（`id` + `upscale(input:scale:modelID:output:)`）**保持不变**（Mock 与既有测试零改动）。新增内部协议（如 `ProgressReportingUpscaleEngine: UpscaleEngine`，带 Sendable 进度回调）供 BatchQueue/CoreMLEngine 使用。避免协议破坏性变更与 Swift 协议默认参数派发陷阱。
2. **2x 实现**：4x 推理 + Lanczos 下采样到 2x。理由：v1 三模型官方权重全部是 4x；引入 x2 权重增加 ~33MB 体积与转换/parity 成本；下采样质量损失可接受。未来若实测不满意可增补原生 x2 模型（接口已支持任意 `scale: Int`）。
3. **WebP 输出**：v1 UI 只提供 png/jpg 输出选项；WebP 仅输入解码。理由：macOS ImageIO 的 WebP **编码**支持在 macOS 14 部署目标上不确定（解码可用，主规格 §9.5 已确认）；`MockUpscaleEngine` 已预留 `org.webmproject.webp` typeIdentifier 路径，未来实测编码可用后可作为增量开启。
4. **输出冲突**：`OutputNaming.outputURL` 当前对已存在的目标文件**直接覆盖**。硬化为：目标存在时追加 `-1`、`-2`… 数字后缀（扩展名之前），并补测试。批量队列场景下覆盖用户文件是不可接受的。
5. **取消**：无需改协议——`async` 天然支持 Task 取消；CoreMLEngine 在 tile 边界检查 `Task.isCancelled` 并抛 `CancellationError`；BatchQueue 持有每任务 Task handle 实现取消。
6. **计算单元**：`.cpuAndNeuralEngine`，ANE 不可用时引擎自动回退 GPU/CPU（主规格 §6.2）；parity 判定在 CPU 对照下进行数值正确性，性能仅警告。〔更新 2026-12-14（owner 裁决）：fp32 模型下 `.cpuAndNeuralEngine` 实测退化为纯 CPU，出厂配置改 `.cpuAndGPU`（parity 重验 ≥ 45 dB 门槛不变）〕
7. **转换与发布分工**（owner 拍板 2026-12-13）：agent 在 owner 本机端到端执行转换管线（仓库内 venv + torch MPS + coremltools 安装、转换、parity 验证）；**GitHub Release 发布一步交接给 owner**（网页上传，或安装 gh CLI 后授权 agent 操作；agent 不擅自使用 owner 的 GitHub 凭据）。计划中此为显式 owner 交接点。
8. **fp16 精度回退**（owner 拍板 2026-12-13）：每个模型先试 fp16；parity 不达标（fp16 SSIM < 0.98）则该模型转 fp32 捆绑（x4plus ~66MB + anime_6B ~18MB，体积可接受）；若 fp32 仍不达标则视为真实 bug，停下排查，**不调阈值**。
9. **捆绑模型进构建**（builder 裁决）：`Scripts/fetch_models.py` 从 Releases 下载 + SHA-256 校验，作为显式构建前置步骤；模型缺失时构建报可操作错误；CI 在构建前先跑 fetch。时序约束：首个模型 Release 必须先于任何含捆绑模型的构建发布（任务排序解决鸡生蛋问题）。
10. **输出目录语义**（builder 裁决）：未设置默认输出目录 → 写在输入文件旁边（保持 Phase 0 行为）；设置 → 写入该目录。交互稿中体现输出目录设置入口（主规格 §5.3 草图的 ⚙）。
11. **重启恢复行为**（builder 裁决）：重启后中断的任务标记为「已中断」、**不自动续跑**，等用户点开始（避免 app 一打开就意外跑起批量任务）；该行为进交互稿，owner 可在稿上否决。〔更新 2026-12-14（owner 裁决）：「已中断」行不再保留——load 只留 `queued` 行，旧会话遗留的 running/终态行直接丢弃；「不自动续跑」的精神不变（queued 行也需用户点开始）〕

## 5. 架构与部件（What changes）

### 转换管线（仓库内脚本，一次性 + 可重复）

- `Scripts/convert_models.py`：官方 `.pth` → fp16 ML Program（固定 tile 输入，`coremltools` 转换，torch MPS 参考推理）。
- `Scripts/parity_check.py`（新建）：Core ML 输出 vs PyTorch 参考输出 PSNR/SSIM 比对（主规格 §6.1 阈值：PSNR ≥ 45dB fp32 对照 / fp16 SSIM ≥ 0.98）；也供 CI 对已提交 golden 使用。
- Golden 生产：合成输入图（复用/扩展 `Scripts/make-fixtures.py` 的许可干净来源）+ 代表性输出；小型 golden 提交进仓库，完整尺寸 golden 放 Releases；哈希清单（SHA-256）入库。
- 模型 Releases：HandyBar 仓库 Releases 发布 `.mlmodel`/`.mlmodelc` 产物 + 许可元数据（主规格 §5.4 代理裁决：不单独建库）。
- `Scripts/fetch_models.py`：构建前置——从 Releases 拉取捆绑模型到本地缓存/资源目录 + SHA-256 校验（§4.2.9）。

### HandyBarKit（`Sources/HandyBarKit/Upscale/`）

- `CoreMLEngine.swift`：真实引擎（编译后的 ML Program 加载、`predict` 封装、autoreleasepool、fp16 输出缓冲复用、tile 边界取消检查、进度回调）。
- `TileProcessor.swift`：tile 切分 + 反射 pad + overlap 线性混合（参数见 §6）。
- `BatchQueue.swift`：持久化队列状态机（入队/执行/完成/失败/取消/重启恢复），并发度可控。
- `ModelManager.swift`：捆绑模型定位 + 按需下载（Releases URL、SHA-256 校验、下载状态）。
- `OutputNaming.swift`：冲突后缀硬化（§4.2.4）。
- 既有 `UpscaleEngine.swift`/`MockUpscaleEngine.swift`：不动。

### App（`Sources/HandyBar/`）

- `Upscaler/`：放大窗口（拖入区、文件列表、模型/倍率选择、开始/取消、队列进度、输出目录设置）——**交互稿批准后才实现**。
- 面板「图片放大」行加点击处理 → 打开窗口（打开方式 builder 定：`openWindow` 或 NSWindow 管理）。
- 设置窗口增补：默认输出目录、默认模型/倍率（扩展现有 `SettingsStore`）。
- 本地化：新增 key 全部 day-1 中英双语（String Catalog，`check_localization.py` 守门）。

### 测试（Swift Testing / XCTest，TDD 先行）

- `TileProcessorTests`：切分/overlap/pad/混合权重/seam 检查。
- `BatchQueueTests`：状态机、持久化/恢复、并发、失败隔离、取消。
- `ModelManagerTests`：清单解析、哈希校验、下载失败路径（mock URLProtocol）。
- `OutputNamingTests`：冲突后缀（新增用例）。
- Parity 测试：Core ML vs 参考/golden（PSNR/SSIM 阈值）；单 tile vs 整图 seam。
- Golden E2E：fixture → 完整管线 → 输出比对；批量/取消/重启恢复场景。
- 既有 11 个 KitTests + 脚本单测保持全绿。

### CI（`.github/workflows/ci.yml` 扩展）

- 顺序：lint/build → 单元测试 → parity（对已提交 golden）→ E2E golden →（nightly）完整尺寸性能基准（警告）。
- 模型完整性：捆绑模型哈希校验 + Releases 下载校验。

## 6. 阈值与参数（builder 实测调优，测试钉死行为）

- Tiling：tile 512，overlap/pad 16–32px，反射填充，线性混合权重（主规格 §5.3 明示参数留给 builder）。
- 内存剖面（final whole-branch review 注 2026-12-14，修正；**2026-12-15 已解决——Phase 2 地基① band blend**）：Phase 1 的 `TileProcessor.process` 全画布线性混合曾占用 **~384 B/输入像素**（weightSum 4 + channelSum 16 + 输出画布 4 B/canvas px × 16，含源图 ≈388）：12 MP ≈ 4.7 GB、24 MP ≈ 9.3 GB、50 MP ≈ 19.4 GB——当时 >50MP 软警告（`UpscaleLimits`）只覆盖超大图，阈值以下的典型输入（如 24 MP 手机照片 ≈ 9.3 GB）在低内存机器上可能无警告地 swap 耗尽或被内存击杀。**已解决**：Phase 2 地基① 把混合改为带内累积（~90 B/输入像素，实测 resident 峰值 ~2.6–2.7 GB @ 24MP），输出逐位一致；软警告阈值同步 50MP → 30MP（`UpscaleLimits`）。详见 `docs/superpowers/specs/2026-12-14-handybar-phase2-streaming-blend-design.md`。
- Parity：PSNR ≥ 45dB（fp32 对照）或 SSIM ≥ 0.98（fp16）——主规格 §6.1 已定，精确判定方式（逐 tile/整图/seam）builder 定。
- 性能基线：Phase 1 收口时记录每 tile/整图耗时基准；后续 CI 对比，超基线 X% 警告（X 在实施计划中定）。
- 队列并发度：默认值 builder 定（建议 1–2，ANE 单实例场景）。

## 7. 留给 builder 的决定（计划阶段落实）

Tiling 精确参数、parity 精确判定口径、进度回调签名细节、下载断点续传/重试策略、CI 缓存策略、窗口 chrome 细节（交互稿定）、模型下载触发时机（首次使用 vs 设置预下载）、2x 下采样滤波器选择。

## 8. Owner 决策记录

- **2026-12-13**：UI 形态 = **A 独立窗口**（brainstorming 会话拍板；B 面板内切换否决）。
- 承接主规格 §9：三模型集（x4plus/anime_6B 捆绑 + x4v3 按需）、五输入格式（PNG/JPEG/HEIC/TIFF/WebP，>30MP 软警告）、MIT、day-1 中英双语、无签名起步、官方权重自行转换、模型放自有 GitHub Releases。
- 仓库已确认为**公开**（github.com/ExitCode139/HandyBar），Releases 下载与未来 Sparkle feed 可用公开 URL。
- **2026-12-13**（builder check 后拍板）：转换与发布分工 = **agent 转换 + parity 验证，Release 发布交接 owner**（§4.2.7）。
- **2026-12-13**（builder check 后拍板）：fp16 精度回退 = **fp16 先行、按模型 fp32 回退；fp32 仍不达标视为 bug 停下排查，不调阈值**（§4.2.8）。

## 9. 阶段内收口清单（对齐主规格 §5.5）

- [ ] parity + golden E2E 测试全绿（CI 无 torch）
- [ ] 性能基线建立并入库
- [ ] 全部既有测试保持绿（KitTests 11+、脚本单测、本地化 parity）
- [ ] CI 全绿（含新 parity/E2E job）
- [ ] owner 人工验收：真实图片放大效果 + 窗口交互（视觉审美抽查，主规格 §6.3 边界内）