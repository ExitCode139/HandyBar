import Combine
import Foundation

/// ColorPicker 模块控制器：把 `ColorCaptureEngine` 包装成可观察的状态机
/// （@MainActor ObservableObject，先例 AwakeController）。
///
/// 语义边界（设计 D1/D2）：
/// 1. requestPicking() 先跑引擎 isAuthorized preflight：拒绝 → .permissionDenied，
///    isPicking 保持 false、无历史/复制副作用（A1 诚实错误——绝不伪造取色）。
/// 2. 授权 → .entering、isPicking = true；重入（picking 中再调）→ no-op
///    返回 .entering（不复检 preflight）。
/// 3. commit(_:) 仅 isPicking 时生效：copy(ColorHex.string) + history.add +
///    isPicking = false；非 picking 调用安全 no-op。
/// 4. cancel()：isPicking = false、无副作用；非 picking 调用安全。
/// 5. copy 闭包 init 注入（T6 app 侧接 NSPasteboard）。Kit 侧无 live() 工厂
///    ——真实引擎 SCScreenCaptureEngine 依赖 ScreenCaptureKit，属 app target。
@MainActor
public final class ColorPickerController: ObservableObject {
    /// 进入取色的结果：.entering = 进入覆盖层；.permissionDenied = preflight
    /// 拒绝、未进入（D1）。
    public enum PickResult: Equatable { case entering, permissionDenied }

    /// 当前是否处于取色（覆盖层可见）态；非取色时 false。
    @Published public private(set) var isPicking = false

    /// 历史调色板存储（init 注入；公开只读——T6 面板直接消费）。
    public let history: ColorHistoryStore

    private let engine: ColorCaptureEngine
    private let copy: (String) -> Void

    public init(engine: ColorCaptureEngine, history: ColorHistoryStore,
                copy: @escaping (String) -> Void) {
        self.engine = engine
        self.history = history
        self.copy = copy
    }

    // MARK: - Public API

    /// 请求进入取色：先 preflight 屏幕录制权限（D1）。拒绝 → .permissionDenied
    /// （无副作用，A1）；授权且未在取色 → isPicking = true，返回 .entering；
    /// picking 中重入 → no-op 返回 .entering。
    public func requestPicking() -> PickResult {
        guard !isPicking else { return .entering }
        guard engine.isAuthorized else { return .permissionDenied }
        isPicking = true
        return .entering
    }

    /// 提交取到的色值：仅 isPicking 时生效——复制 hex（ColorHex 契约：
    /// `#RRGGBB` 大写、alpha 不参与）+ 历史入册 + 退出取色；非 picking
    /// 调用安全 no-op。
    public func commit(_ rgba: RGBA) {
        guard isPicking else { return }
        copy(ColorHex.string(from: rgba))
        history.add(rgba)
        isPicking = false
    }

    /// 取消取色：isPicking = false、无副作用（不入册、不复制）；
    /// 非 picking 调用安全。
    public func cancel() {
        isPicking = false
    }
}