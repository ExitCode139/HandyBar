# HandyBar Phase 2 地基①：流式/带混合 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 `TileProcessor.process` 的全画布累积器（384 B/输入像素）重构为水平带内累积器（~78–90 B/输入像素），输出逐位一致；软警告阈值 50MP → 30MP。

**Architecture:** `process` API 签名不变，内部改为水平带处理：带高 bandH 输入行；每带处理核心行与本带相交的 tile（spec 行主序、tile 只渲染一次、小容量缓存避免跨带重复渲染）；带内局部 weightSum/channelSum，带完成即归一化写入输出画布并释放带缓冲。旧全画布算法快照为 test-only 参考实现，新实现与之逐位比对。

**Tech Stack:** Swift 5 / Foundation / ImageIO / XCTest / xcodegen（`project.yml` 单一真源）/ xcodebuild。

**Spec:** `docs/superpowers/specs/2026-12-14-handybar-phase2-streaming-blend-design.md`（owner 已批准，含 §5.3 阈值决策）。

## Global Constraints

- 输出与现实现**逐位一致**（Float 累加顺序 = spec 行主序；parity/golden 门禁零漂移）。
- 模型调用次数不得增加（tile 渲染一次；跨带复用走有界缓存）。
- `TileProcessor.process` / `TileSpec` / `TileProcessor.plan` 公共 API 零改动；`CoreMLEngine` 与 UI 零改动（Task 4 文档同步除外）。
- 现有测试零改动全绿，**唯一例外**：Task 1 的软警告边界断言（50MP → 30MP，owner 已批准的行为变更）。
- parity 门槛（≥45 dB / fp32 裁决）永不变动。
- 不重录 perf 基线（whole-image 计时会因本重构漂移 → 归 Phase 2 地基② perf 方法学之后一次性重录）。
- 模型（`Sources/HandyBar/Resources/Models/`）已就位（parity/golden 真跑前提）；CI 行为不在本计划内改动。
- 提交信息风格：`feat:` / `test:` / `docs:` 前缀，中文正文（沿仓库惯例）。

---

### Task 1: 软警告阈值 50MP → 30MP（代码 + 测试 + 本地化）

**Files:**
- Modify: `Sources/HandyBarKit/Upscale/UpscaleLimits.swift:7-9`（常量 + 注释）
- Modify: `Tests/HandyBarKitTests/BatchQueueTests.swift:159-179`（测试改名 + 边界断言）
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（`upscaler.warning.large` 两条本地化 + `upscaler.warning.megapixels` 的 comment）

**Interfaces:**
- Consumes: 无（叶子改动）。
- Produces: `UpscaleLimits.softWarningPixelCount == 30_000_000`；本地化文案与阈值一致。

- [ ] **Step 1: 改阈值常量与注释**

`Sources/HandyBarKit/Upscale/UpscaleLimits.swift` 第 7-9 行替换为：

```swift
    /// Images above this pixel count get a soft warning in the UI; processing
    /// still proceeds (spec's "large image" guidance). Calibrated for scale-4
    /// upscales: post-Phase-2 streaming blend peaks ~80–90 B/input pixel, so
    /// 30 MP ≈ 2.4–2.7 GB stays within an 8 GB machine's budget while 50 MP
    /// (~4–4.5 GB) is already tight there. Revisit if an x8 model lands
    /// (per-pixel cost ×4).
    public static let softWarningPixelCount = 30_000_000
```

- [ ] **Step 2: 更新测试（边界 + 改名）**

`Tests/HandyBarKitTests/BatchQueueTests.swift`：

1. 第 159 行测试改名：`test_enqueue_soft_warning_over_50mp` → `test_enqueue_soft_warning_over_30mp`（体内 56MP/12MP 两个断言不变，仍然一真一假）。
2. 第 176-179 行边界断言替换为：

```swift
    func test_soft_warning_predicate_boundary() {
        XCTAssertFalse(UpscaleLimits.exceedsSoftWarning(width: 3000, height: 10_000)) // exactly 30 MP
        XCTAssertTrue(UpscaleLimits.exceedsSoftWarning(width: 3001, height: 10_000))
    }
```

- [ ] **Step 3: 更新本地化文案**

`Sources/HandyBar/Resources/Localizable.xcstrings`：

1. `upscaler.warning.large` → `en`：`"Over 30 MP"` 替换原 `"over 50 MP"`，即整串改为
   `"One or more images are very large (over 30 MP). Processing will be noticeably slower, but you can still continue."`
2. `upscaler.warning.large` → `zh-Hans`：`超过 5000 万像素` → `超过 3000 万像素`（整串：
   `"有一张或多张图片超过 3000 万像素，处理会明显变慢。你仍然可以继续。"`）
3. `upscaler.warning.megapixels` 的 `comment` 里 `>50 MP` → `>30 MP`（仅注释，不改文案值——该串显示实际像素数，无硬编码阈值）。
4. **不改 key 总数**（仍 68）。直接编辑 JSON 文件；若构建过程触发 xcstrings 重抽取，用 `git checkout --` 恢复后只保留上述手工改动。

- [ ] **Step 4: 验证**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/BatchQueueTests`
Expected: 全部 PASS（含改名后的 `test_enqueue_soft_warning_over_30mp` 与新边界断言）。

Run: `python3 Scripts/check_localization.py`
Expected: OK（68 keys，中英对齐）。

- [ ] **Step 5: Commit**

```bash
git add Sources/HandyBarKit/Upscale/UpscaleLimits.swift Tests/HandyBarKitTests/BatchQueueTests.swift Sources/HandyBar/Resources/Localizable.xcstrings
git commit -m "feat: 软警告阈值 50MP→30MP（流式混合落地后的 8GB 机器余量校准）"
```

---

### Task 2: 参考实现快照 + 带混合重构

**Files:**
- Create: `Tests/HandyBarKitTests/ReferenceFullCanvasTileProcessor.swift`（test-only 参考实现）
- Modify: `Tests/HandyBarKitTests/TileProcessorTests.swift`（注册新文件无需手动操作——xcodegen 按目录收编；如 project 配置排除则检查 `project.yml`）
- Modify: `Sources/HandyBarKit/Upscale/TileProcessor.swift`（`process` 内部重构 + 头注/内存注释更新）
- Test: `Tests/HandyBarKitTests/TileProcessorBandTests.swift`（新增，Task 3 写）

**Interfaces:**
- Consumes: `TileProcessor.plan(inputSize:tileSize:overlap:) -> [TileSpec]`（不变）、`TileSpec`（不变）。
- Produces: `TileProcessor.process(source:sourceSize:scale:tileSize:overlap:render:)` 行为不变（逐位一致），内部带处理。`render` 闭包契约不变：`(inputRect: CGRect, padAmount: Int) -> CGImage?`，返回含 pad 环的渲染结果（尺寸 `(inputRect.size + 2*pad)` × scale）。

- [ ] **Step 1: 快照参考实现（必须在改 `process` 之前）**

新建 `Tests/HandyBarKitTests/ReferenceFullCanvasTileProcessor.swift`：把**当前** `TileProcessor.process` 的完整实现（`Sources/HandyBarKit/Upscale/TileProcessor.swift` 的 `process` 方法体 + 其依赖的 `blendWeight` 私有函数）逐行复制进来，重命名为：

```swift
import CoreGraphics
import Foundation

/// Test-only reference: verbatim snapshot of the pre-band (full-canvas
/// accumulator) `TileProcessor.process` algorithm, captured before the
/// Phase 2 streaming-blend refactor. Used by TileProcessorBandTests for
/// bitwise-equivalence comparison. Do NOT "fix" or optimize this file.
enum ReferenceFullCanvasTileProcessor {
    static func process(
        source: CGImage,
        sourceSize: CGSize,
        scale: Int,
        tileSize: Int,
        overlap: Int,
        render: (CGRect, Int) -> CGImage?
    ) -> CGImage? {
        // ... 当前实现逐行复制（保持 private 帮助函数 blendWeight 一并复制）...
    }
}
```

要求：逐行 verbatim（含原注释可留可删，代码逻辑零改动）；`blendWeight` 一并复制为文件内私有函数。

- [ ] **Step 2: 重构 `TileProcessor.process` 为带处理**

`Sources/HandyBarKit/Upscale/TileProcessor.swift`：`plan` 与 `TileSpec` 不动；`process` 替换为带处理骨架（bandH / 缓存容量为 builder 调优值，建议 bandH=128–256、cache 4–8 个 tile 渲染结果）：

```swift
    public static func process(
        source: CGImage,
        sourceSize: CGSize,
        scale: Int,
        tileSize: Int,
        overlap: Int,
        render: (CGRect, Int) -> CGImage?
    ) -> CGImage? {
        let tiles = plan(inputSize: sourceSize, tileSize: tileSize, overlap: overlap)
        guard !tiles.isEmpty else { return nil }
        let canvasW = Int(sourceSize.width) * scale
        let canvasH = Int(sourceSize.height) * scale
        guard let output = CGContext(
            data: nil, width: canvasW, height: canvasH,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Band-local accumulators: bandH input rows × canvas width × (4 + 16) B.
        let bandH = /* builder: 128–256, tune for memory vs per-band overhead */
        var weightSum = [Float](repeating: 0, count: bandH * canvasW)
        var channelSum = [Float](repeating: 0, count: bandH * canvasW * 4)

        // Bounded tile-render cache (FIFO or dictionary-with-eviction), so a
        // tile whose core spans bands is rendered once, not per band.
        var renderCache = /* builder: cap 4–8 entries; each entry = CGImage of
            one tile's padded render */

        var bandStart = 0
        while bandStart < Int(sourceSize.height) {
            let bandEnd = min(bandStart + bandH, Int(sourceSize.height)) // [bandStart, bandEnd)
            weightSum.reset(0, weightSum.count)      // or re-alloc per band
            channelSum.reset(0, channelSum.count)

            // Spec row-major order — accumulation order per pixel must match
            // the reference implementation exactly (bitwise equivalence).
            for tile in tiles where tileOverlapsBand(tile, bandStart: bandStart, bandEnd: bandEnd) {
                let rendered = renderCache[tile] ?? render(tile.inputRect, tile.padAmount).flatMap { cache(tile, $0) }
                guard let rendered else { return nil }
                // Accumulate rendered core rows clipped to [bandStart, bandEnd):
                // per row y, per col: w = blendWeight(col, x, coreW, distY);
                // weightSum[bandRow, canvasX] += w; channelSum[..] += w * pixel.
                // (distY = distance from y to the core's top/bottom edge,
                //  identical formula to the reference.)
            }

            // Normalize + write band rows to canvas: round(channelSum/weightSum), clamp 0–255.
            writeBand(bandStart, bandEnd, weightSum, channelSum, output)
            bandStart = bandEnd
        }
        return output.makeCGImage()
    }
```

实现要点（约束，不可违反）：
1. **tile→带归属**：`tileOverlapsBand` = tile 的 padded 区域（`inputRect` 扩 `padAmount`）与 `[bandStart, bandEnd)` 有交集；只有核心行落入带内的部分参与累积（裁剪到核心矩形）。
2. **累加顺序**：带内按 `tiles` 数组顺序（= spec 行主序）逐 tile 累积；每 tile 内按行主序。与参考实现相同 → 每像素 Float 加法顺序不变 → 逐位一致。
3. **blendWeight 公式不变**：`min(col, coreW-1-col, distY)+1`（distY = 行到核心上/下边距离），逐字保留。
4. **归一化**：带完成后 `round(channelSum/weightSum)` + clamp 0–255，与现实现同公式。
5. **失败语义不变**：任一 render 返回 nil → 整体返回 nil（与现实现一致）。
6. **内存注释更新**：文件头注与累积器注释改为带剖面描述（~78–90 B/输入像素 @ scale 4；旧值 384 已废弃）。`CoreMLEngine.swift` 头注的 384 B/输入像素引用**本任务不改**（Task 4 文档同步处理）。
7. 带缓冲每带重置或重分配均可（builder 选型）；`renderCache` 必须有硬上限（防超宽图像条目膨胀）。

- [ ] **Step 3: 跑现有 TileProcessor 测试（守护零漂移）**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/TileProcessorTests`
Expected: 全部 PASS（identity render、单 tile、多 tile、pad 边界等——这些测试本身就是逐位/语义守护）。

- [ ] **Step 4: Commit**

```bash
git add Tests/HandyBarKitTests/ReferenceFullCanvasTileProcessor.swift Sources/HandyBarKit/Upscale/TileProcessor.swift
git commit -m "feat: TileProcessor 带内累积器重构——内存 384→~90 B/输入像素，输出逐位一致"
```

---

### Task 3: 逐位一致比对测试

**Files:**
- Create: `Tests/HandyBarKitTests/TileProcessorBandTests.swift`

**Interfaces:**
- Consumes: `TileProcessor.process`（新）、`ReferenceFullCanvasTileProcessor.process`（Task 2 Step 1）、`TileProcessorTests` 的 `syntheticSource`/`solidSource` 帮助函数模式（复制进新文件，标注 helper 复用）。
- Produces: 多形状逐位比对覆盖（spec §6 测试策略）。

- [ ] **Step 1: 写比对测试**

新建 `Tests/HandyBarKitTests/TileProcessorBandTests.swift`。模式：同一合成源 + 同一确定性 identity render（`render` 返回按 `inputRect`+pad 裁剪/平移的确定性内容，或复用 `TileProcessorTests` 的 render 帮助函数写法），分别跑参考实现与新实现，逐像素比对 `CGImage` 字节（`dataProvider.data` 逐字节 `XCTAssertEqual`）。

形状覆盖（每个形状一个测试方法或参数化循环；tileSize/overlap 用 `TileProcessorTests` 同款值）：
1. 图小于 tileSize（单 tile + pad 边界）
2. 单带（图高 ≤ bandH——若 bandH 未暴露，用默认值即可，形状选小图）
3. 多带整除（图高 = 2×bandH 量级）
4. 多带非整除（尾带不足 bandH）
5. 超宽短图（如 4000×200——带缓冲 O(bandH×宽) 的极端形状）
6. 高度恰好 = tileSize / overlap 边界情形
7. 纯色源 + 梯度源各一轮（`solidSource` / `syntheticSource` 两种纹理）

- [ ] **Step 2: 跑测试确认全绿**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/TileProcessorBandTests`
Expected: 全部 PASS（逐位一致）。若 FAIL：修新实现（不得改参考实现、不得放宽断言——逐位一致是底线）。

- [ ] **Step 3: Commit**

```bash
git add Tests/HandyBarKitTests/TileProcessorBandTests.swift
git commit -m "test: 带混合 vs 全画布参考实现逐位一致比对（多形状覆盖）"
```

---

### Task 4: 内存有界测试

**Files:**
- Create: `Tests/HandyBarKitTests/TileProcessorMemoryTests.swift`

**Interfaces:**
- Consumes: `TileProcessor.process`、mock identity render（无模型成本）。
- Produces: 24MP 合成图下峰值内存有界的断言。

- [ ] **Step 1: 写内存有界测试**

新建 `Tests/HandyBarKitTests/TileProcessorMemoryTests.swift`：

```swift
    func test_24mp_process_memory_bounded() throws {
        // 6000×4000 = 24 MP（ticket 案例）。合成源 ~96MB；identity render。
        // 旧全画布算法峰值 ~9.2GB（weightSum 4 + channelSum 16 + 画布 4 B/画布像素）。
        // 新带混合峰值预期 ~2.1GB（bandH=128）。断言上限留 ~2× 余量防抖。
        let before = residentMemoryBytes()   // task_vm_info: task_vm_info_data_t.resident_size
        let out = TileProcessor.process(source: synthetic24MP(), sourceSize: CGSize(width: 6000, height: 4000),
                                        scale: 4, tileSize: 512, overlap: 64, render: identityRender)
        let peak = residentMemoryBytes() - before
        XCTAssertNotNil(out)
        XCTAssertLessThan(peak, 4_500_000_000)  // ~4.5GB 上限（旧算法 2 倍以上即失败）
    }
```

- `synthetic24MP()`：大尺寸合成源（可复用 `TileProcessorTests.syntheticSource` 的公式，注意 24MP×4 通道 = 96MB Data，构造时间可接受）。
- `identityRender`：mock——返回与 `inputRect` 内容一致的 CGImage（含 pad 环；可用确定性图案，不必真放大）。
- `residentMemoryBytes()`：`task_vm_info`（`TASK_VM_INFO_REV`）读 `resident_size`。注意：测量含合成源构造的分配；断言上限留足余量（旧算法 ~9.2GB 与新预期 ~2.1GB 之间差距巨大，4.5GB 阈值足够判别且抗抖）。
- 该测试 CPU/内存重（预期 ~10–30s）。若实测出现环境性抖动（同 perf 门禁的教训），可加环境变量门控（如 `HANDBAR_MEMORY_TEST=1` 才跑，默认 skip 并打印说明）——**先裸跑，抖了再门控**，不预支复杂度。

- [ ] **Step 2: 跑测试**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/TileProcessorMemoryTests`
Expected: PASS（peak < 4.5GB）。记录实测峰值到 commit message 或测试注释（证据价值）。

- [ ] **Step 3: Commit**

```bash
git add Tests/HandyBarKitTests/TileProcessorMemoryTests.swift
git commit -m "test: 24MP 内存有界断言——带混合峰值 < 4.5GB（旧全画布 ~9.2GB）"
```

---

### Task 5: 文档同步（384 B 引用清理）

**Files:**
- Modify: `docs/superpowers/specs/2026-12-13-handybar-phase1-upscaler-design.md`（§6 已知限制）
- Modify: `docs/superpowers/specs/2026-12-12-handybar-design.md`（如引用 384 B/内存剖面——先 grep 确认）
- Modify: `Sources/HandyBarKit/Upscale/CoreMLEngine.swift`（头注中 384 B/输入像素与 >50MP 软警告引用）
- Modify: `.planning/` 不动（非仓库文件）；SDD ledger 由执行流程维护，不在本计划。

- [ ] **Step 1: grep 全部 384 / 50 MP 引用**

Run: `grep -rn "384 B\|384B\|50 MP\|50MP\|50_000_000" docs/ Sources/ --include="*.md" --include="*.swift"`
Expected: 列出所有残留引用（预期：Phase 1 spec §6、CoreMLEngine 头注、可能的主设计文档）。

- [ ] **Step 2: 逐处更新**

- Phase 1 spec §6「已知限制」：384 B 条目改为「已解决（Phase 2 地基①，带混合 ~90 B/输入像素）」并指向新 spec；阈值描述 50MP → 30MP。
- `CoreMLEngine.swift` 头注：内存剖面数字更新为带混合值（~78–90 B/输入像素）；>50MP 软警告引用改 30MP。
- 主设计文档如有引用，同步。
- 不改任何行为代码，只改注释/文档。

- [ ] **Step 3: 验证 + Commit**

Run: `python3 Scripts/check_localization.py`（确认无意外触碰）+ `xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS'`（编译通过）。

```bash
git add -A docs/ Sources/HandyBarKit/Upscale/CoreMLEngine.swift
git commit -m "docs: 同步流式混合落地后的内存剖面与阈值引用（384→~90 B/px，50→30MP）"
```

---

### Task 6: 全量验证收口

- [ ] **Step 1: 全量测试**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS'`
Expected: 全绿。注意：`CoreMLPerfTests` 的 whole-image 计时**可能偏移**（混合循环重构，模型调用不变）——已知且接受（spec §6：基线重录归地基②）；per-tile 门禁不受影响（tile 路径渲染次数不变）。若 whole-image FAIL 且原因是计时漂移而非正确性，记录数值、不修门禁、不重录基线。

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/CoreMLEngineParityTests -only-testing:HandyBarKitTests/GoldenE2ETests`（若模型不在位则按 CI 同款方式先 `python3 Scripts/fetch_models.py`）
Expected: parity PSNR ≥ 45 dB 全 PASS、golden E2E 全 PASS（**零漂移是硬门槛**——若漂移，回 Task 2 修实现）。

- [ ] **Step 2: 本地化 + 脚本守护**

Run: `python3 Scripts/check_localization.py` → OK（68 keys）。
Run: `python3 -m pytest Scripts/ -q`（或仓库等价命令，沿 Phase 1 惯例：scripts 单测全绿）。

- [ ] **Step 3: xcstrings 清洁检查**

Run: `git status --short` → `Localizable.xcstrings` 不得有构建触发的重抽取漂移（有则 `git checkout --` 恢复，只保留 Task 1 的手工改动）。

- [ ] **Step 4: 收尾**

全部提交就位、工作区清洁（除 `.planning/` 等惯例未跟踪项）。向 owner 报告：实测内存峰值、whole-image 计时偏移数值（如触发）、待办（地基② perf 方法学）。

---

## Self-Review 记录

- **Spec 覆盖**：§5.1 机制 → Task 2；§5.2 内存账目 → Task 4 断言；§5.3 阈值 → Task 1；§6 测试策略（逐位比对/内存有界/守护/基线不动）→ Task 3/4/6；§7 builder 决定 → Task 2 要点 7 + 约束清单。
- **类型一致性**：`render` 闭包签名 `(CGRect, Int) -> CGImage?` 全程一致；`TileSpec` 字段（inputRect/outputRect/padAmount）与 Task 2 骨架使用一致。
- **占位扫描**：Task 2 骨架中 `bandH`/`renderCache` 为注释指引的 builder 选型值（spec §7 明确留给 builder），非计划缺口；其余代码均为完整可粘贴片段。
- **已知风险**：whole-image 计时漂移（Task 6 已声明处置）；内存测试环境抖动（Task 4 已声明门控预案）。