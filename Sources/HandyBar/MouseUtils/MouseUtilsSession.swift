import Carbon
import Combine

/// MouseUtils 会话（T2，P10/P11）：app 生命周期持有者——⌥⇧M 全局热键（Carbon
/// RegisterEventHotKey 第三实例）+ 涟漪 presenter。
///
/// 无 @Published（先例 12：ColorPickerSession/PowerOCRSession 同形态）——纯接线/
/// 生命周期持有者；ObservableObject conformance 仅为满足 @StateObject（T3 接线）。
///
/// 热键失败降级（L1 / Review Focus 5）：⌥⇧M 被其他 app 占用 → install 返回 false，
/// registrar 已诚实日志（OSStatus）——session 不重复日志、不 alert；按钮/钩子路径
/// 不受影响、不 crash。
@MainActor
final class MouseUtilsSession: ObservableObject {
    private let presenter = PointerRipplePresenter()

    // P10：⌥⇧M——kVK_ANSI_M = 0x2E（MacOSX26.2 SDK Events.h:241）；signature
    // "HBMS" = 0x48424D53（H=0x48 B=0x42 M=0x4D S=0x53，沿 "HBPK"/"HBOC" 构造先例）；
    // id 3（1/2 已占用：ColorPicker ⌥⇧C / PowerOCR ⌥⇧O）。
    private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_M, modifiers: optionKey | shiftKey,
                                         signature: 0x48424D53 /* "HBMS" */, id: 3)

    init() {
        // 先例 4 形态（HandyBarApp :334–338）：weak self 防 session↔registrar 环
        // （registrar 持 handler box 至 app 生命周期）+ assumeIsolated 诚实桥接
        // （Carbon application event target 主 runloop 派发——主线程回调，非 Task hop）。
        // install 返回 false 不处理——registrar 已诚实日志（L1）。
        hotKey.install { [weak self] in
            MainActor.assumeIsolated {
                self?.presenter.show()
            }
        }
    }

    /// 触发光标处涟漪高亮——按钮路径（T3 视图 action）；热键路径经 init 闭包直达
    /// presenter.show()。两路同一动作。
    func showRipple() {
        presenter.show()
    }
}