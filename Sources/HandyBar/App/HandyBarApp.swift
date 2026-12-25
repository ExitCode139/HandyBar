import SwiftUI
import AppKit
// 热键常量 kVK_ANSI_C / optionKey|shiftKey（ColorPickerSession 构造参数）——
// AppKit 导入不传递这些 Carbon 常量（swiftc probe 2026-12-17 证实），须显式导入。
import Carbon
import Combine
import HandyBarKit
import os

@main
struct HandyBarApp: App {
    @StateObject private var settings: SettingsStore
    @StateObject private var updates = UpdateController(checker: SparkleUpdater())
    @StateObject private var upscaler: UpscalerController
    @StateObject private var awake: AwakeController
    @StateObject private var colorPicker: ColorPickerController
    @StateObject private var colorPickerSession: ColorPickerSession
    @StateObject private var ocrController: OCRPickerController
    @StateObject private var ocrSession: PowerOCRSession
    // PowerRename 控制器（地基⑦）：app 生命周期——文件列表/撤销槽为内存态，
    // 关窗不清空（无持久化；语义沿 awake「关窗不断言/不影响状态」边界）。
    @StateObject private var powerRename = PowerRenameController()
    // ImageResizer 控制器（地基⑧）：app 生命周期——文件列表/撤销槽为内存态，
    // 关窗不清空（语义沿 PowerRename 先例；默认 planner = P24 默认规格）。
    @StateObject private var imageResizer = ImageResizerController()
    // LightSwitch 控制器（地基⑨）：app 生命周期——外观切换写入系统，关窗不
    // 影响（沿 Awake「关窗不断言」边界）；真实引擎 SystemAppearanceEngine
    // （N3 读键 / N4 写路径；J1 两态 UI，auto 仅状态行显示）。
    @StateObject private var lightSwitch = LightSwitchController(engine: SystemAppearanceEngine())
    // Hosts 控制器（地基⑩）：app 生命周期——文档为内存态（无持久化；app 退出丢弃）；
    // 关窗不销毁控制器，但窗口重开 onAppear refresh → 未保存编辑丢弃（设计 §8 L7）。
    // 真实引擎 SystemHostsEngine（读写 /etc/hosts，保存/恢复经授权框）+
    // SystemHostsEngine（读写 /etc/hosts，保存/恢复经授权框）+
    // HostsBackupStore（备份目录默认）。
    @StateObject private var hosts = HostsController(engine: SystemHostsEngine(),
                                                     backupStore: HostsBackupStore())
    // MouseUtils 会话（Phase 3 ⑪，P10/P11）：app 生命周期持有者——⌥⇧M 全局
    // 热键 + 涟漪 presenter；关窗不断言/不清状态（热键与窗内按钮同一动作）。
    @StateObject private var mouseUtils = MouseUtilsSession()
    // ZoomIt 会话（Phase 3 ⑬，P14）：app 生命周期持有者——⌥⇧Z 全局热键 +
    // 冻结覆盖窗；关窗不断言（热键与窗内按钮同一动作）。
    @StateObject private var zoomIt = ZoomItSession()
    // Launcher 会话（Phase 3 ⑭）：app 生命周期持有者——⌥⇧L 全局热键 +
    // 浮动搜索面板；关窗概念不适用（面板 only，无 Window scene）。
    @StateObject private var launcher = LauncherSession()
    // KeyboardManager 会话（Phase 3 ⑮）：app 生命周期持有者——CGEventTap
    // 键位重映射；关窗不停映射（tap 随会话存活；无全局热键，设置窗 only）。
    @StateObject private var keyboardManager = KeyboardManagerSession()
    // WindowManager 会话（Phase 4 ⑯）：app 生命周期持有者——AX 窗口贴靠；
    // 关窗不终止会话（scene 重开复用同一 session 状态）。
    @StateObject private var windowManager = WindowManagerSession()
    // See AppDelegate below: without it, dismissing the MenuBarExtra panel
    // (the app's only window) makes AppKit quit the whole app.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // One SettingsStore instance shared by the Settings window and the
        // upscaler controller (it seeds the window's pickers and is consulted
        // for output format/directory at enqueue time).
        let settingsStore = SettingsStore()
        _settings = StateObject(wrappedValue: settingsStore)
        _upscaler = StateObject(wrappedValue: UpscalerController.live(settings: settingsStore))
        // awake 控制器（真实 IOPM 引擎）：app 生命周期——窗口关闭不影响
        // 激活态（语义边界 §5）；退出由 OS 回收断言，无 deinit 清理（D7）。
        _awake = StateObject(wrappedValue: AwakeController.live())
        // ColorPicker live 依赖（Task 6）：真 SCScreenCaptureEngine + 标准
        // UserDefaults 历史 + 通用粘贴板 copy（与调色板重复制共用单一写入
        // 路径 ColorPickerSession.copyToPasteboard）。引擎一份实例共享给
        // 控制器（preflight）与覆盖窗（捕获）。
        let colorEngine = SCScreenCaptureEngine()
        let colorHistory = ColorHistoryStore()
        let colorController = ColorPickerController(
            engine: colorEngine,
            history: colorHistory,
            copy: { ColorPickerSession.copyToPasteboard($0) }
        )
        _colorPicker = StateObject(wrappedValue: colorController)
        // 会话接线（热键 + 覆盖窗生命周期 + isPicking 观察）——T5 契约。
        _colorPickerSession = StateObject(
            wrappedValue: ColorPickerSession(engine: colorEngine, controller: colorController))
        // PowerOCR live 依赖（Task 6）：真 Vision 识别 + 标准 UserDefaults
        // 文本历史 + 通用粘贴板 copy（与历史窗口重复制共用单一写入路径
        // PowerOCRSession.copyToPasteboard）。捕获引擎复用 ColorPicker 的
        // 同一 SCScreenCaptureEngine 实例（无状态捕获引擎，先例裁决）——
        // 不新建实例。
        let ocrVision = VisionOCREngine()
        let ocrHistory = TextHistoryStore()
        let ocrController = OCRPickerController(
            captureEngine: colorEngine,
            ocrEngine: ocrVision,
            history: ocrHistory,
            copy: { PowerOCRSession.copyToPasteboard($0) }
        )
        _ocrController = StateObject(wrappedValue: ocrController)
        // 会话接线（热键 ⌥⇧O + 框选覆盖窗生命周期 + isPicking 观察）——
        // 沿 ColorPickerSession 先例。
        _ocrSession = StateObject(wrappedValue: PowerOCRSession(controller: ocrController))
    }

    var body: some Scene {
        // NOTE: `isInserted` must stay a `.constant` binding. A writable
        // binding to `@Published` state triggers a SwiftUI bug (MenuBarExtra
        // publishes write-backs during view updates → endless "Publishing
        // changes from within view updates is not allowed" loop; see
        // sindresorhus/Defaults#144, reproduced on macOS 15.8 + Xcode 26.3).
        // The Settings toggle still hides/shows the icon via the read path.
        //
        // Custom label (instead of the title+systemImage initializer): the
        // launch hook below needs `openWindow`, which only exists inside
        // views — the menu bar label is the one view built at launch.
        MenuBarExtra(isInserted: .constant(settings.showMenuBarIcon)) {
            HandyBarPanelView()
                .environmentObject(updates)
                .environmentObject(awake)
                .environmentObject(launcher)
        } label: {
            // D4：label 与面板内容各注入一次 awake（面板路由本身只读
            // 模块 id，注入供面板/label 的 awake 状态消费）。
            MenuBarLabelView()
                .environmentObject(awake)
                .environmentObject(launcher)
        }
        .menuBarExtraStyle(.window)

        // The standalone upscaler window (Task 8 approved interaction spec).
        // SettingsStore is injected too: the output-directory row reads it.
        Window(LocalizedStringKey("window.upscaler.title"), id: "upscaler") {
            UpscalerWindowView()
                .environmentObject(upscaler)
                .environmentObject(settings)
        }
        .defaultSize(width: 720, height: 520)

        // The standalone awake window（地基④ 设计 §3）：upscaler 同模式的
        // 独立小窗口；控制器是 app 生命周期 @StateObject，关窗不断言。
        Window(LocalizedStringKey("window.awake.title"), id: "awake") {
            AwakeWindowView()
                .environmentObject(awake)
        }
        .defaultSize(width: 360, height: 260)

        // The standalone color-picker palette window（地基⑤ 设计 D3/G2）：
        // 只承担历史回看/重复制/清空——取色本身走全局热键 + 覆盖窗
        // （ColorPickerSession 接线）。注入 history（独立 ObservableObject，
        // 网格观察其 entries）；重复制与控制器 copy 闭包共用
        // ColorPickerSession.copyToPasteboard 单一写入路径。
        Window(LocalizedStringKey("window.color-picker.title"), id: "color-picker") {
            ColorPaletteWindow()
                .environmentObject(colorPicker.history)
        }
        .defaultSize(width: 360, height: 420)

        // The standalone PowerOCR text-history window（地基⑥ 设计 G2/D3）：
        // 只承担历史回看/重复制/清空——识别本身走全局热键 ⌥⇧O + 拖拽框选
        // 覆盖窗（PowerOCRSession 接线）。注入 history（独立 ObservableObject，
        // 列表观察其 entries）；重复制与控制器 copy 闭包共用
        // PowerOCRSession.copyToPasteboard 单一写入路径。
        Window(LocalizedStringKey("window.power-ocr.title"), id: "power-ocr") {
            TextHistoryWindow()
                .environmentObject(ocrController.history)
        }
        .defaultSize(width: 360, height: 480)

        // The standalone PowerRename window（地基⑦ 设计 D1）：批量重命名主
        // 窗口——规则区/文件入口/预览表/应用确认/汇总/撤销全在窗口内
        // （P12/P13）。控制器经 environmentObject 注入（视图消费）；720×540
        // 为设计 D1 提议定稿（P16）。
        Window(LocalizedStringKey("window.power-rename.title"), id: "power-rename") {
            PowerRenameWindow()
                .environmentObject(powerRename)
        }
        .defaultSize(width: 720, height: 540)

        // The standalone ImageResizer window（地基⑧ 设计 D1）：批量缩放主
        // 窗口——规格区/文件入口/预览表/应用确认/汇总/撤销全在窗口内
        // （P13/P14）。控制器经 environmentObject 注入（视图消费）；720×540
        // 为 P17 定稿（与 PowerRename 同尺寸）。
        Window(LocalizedStringKey("window.image-resizer.title"), id: "image-resizer") {
            ImageResizerWindow()
                .environmentObject(imageResizer)
        }
        .defaultSize(width: 720, height: 540)

        // The standalone LightSwitch window（地基⑨ 设计 §6，J1 两态）：深/浅
        // segmented + 状态行 + 错误区；控制器经 environmentObject 注入（视图
        // 消费）。320×200 小窗（N8，沿 awake 量级）；关窗不影响已切换的系统
        // 外观（切换已写入系统）。
        Window(LocalizedStringKey("window.light-switch.title"), id: "light-switch") {
            LightSwitchWindowView()
                .environmentObject(lightSwitch)
        }
        .defaultSize(width: 320, height: 200)

        // The standalone Hosts window（地基⑩ 设计 §6）：hosts 条目编辑主窗口
        // ——共享表单 / dirty 徽标 + 保存 / 条目列表 / 状态行 / 备份区全在窗口
        // 内。控制器经 environmentObject 注入（视图消费）；420×520（N9 钉值）。
        // 关窗不销毁控制器（内存文档随 app 存活）；窗口重开 refresh → 未保存编辑
        // 丢弃（设计 §8 L7）。
        Window(LocalizedStringKey("window.hosts.title"), id: "hosts") {
            HostsWindowView()
                .environmentObject(hosts)
        }
        .defaultSize(width: 420, height: 520)

        // The standalone Mouse Utils window（Phase 3 ⑪）：查找鼠标主窗口——
        // 描述 / 查找按钮 / 热键提示三行（P13）。session 经 environmentObject
        // 注入（P12，LightSwitch scene 先例形态）；360×220（P12 钉值）。
        Window(LocalizedStringKey("window.mouse-utils.title"), id: "mouse-utils") {
            MouseUtilsWindowView()
                .environmentObject(mouseUtils)
        }
        .defaultSize(width: 360, height: 220)

        // The standalone ZoomIt window（Phase 3 ⑬）：启动放大主窗口——描述 /
        // 放大按钮 / 热键提示三行（P13）。session 经 environmentObject 注入
        // （P13，LightSwitch scene 先例形态）；360×220（与 mouse-utils 同量级）。
        Window(LocalizedStringKey("window.zoomit.title"), id: "zoomit") {
            ZoomItWindowView()
                .environmentObject(zoomIt)
        }
        .defaultSize(width: 360, height: 220)

        // The standalone Keyboard Manager window（Phase 3 ⑮）：键位重映射
        // 设置窗。session 经 environmentObject 注入（LightSwitch scene 先例）。
        Window(LocalizedStringKey("window.keyboard-manager.title"), id: "keyboard-manager") {
            KeyboardManagerWindowView()
                .environmentObject(keyboardManager)
        }
        .defaultSize(width: 460, height: 560)

        // The standalone Window Manager window（Phase 4 ⑯）：目标 app 窗口列表
        // + 每窗贴靠按钮组 + 权限状态行（设计 D1 面板形态）。session 经
        // environmentObject 注入（LightSwitch scene 先例形态）。
        Window(LocalizedStringKey("window.window-manager.title"), id: "window-manager") {
            WindowManagerWindowView()
                .environmentObject(windowManager)
        }
        .defaultSize(width: 480, height: 640)

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(updates)
        }
    }
}

/// Keeps the LSUIElement menu-bar app alive when its windows close.
///
/// Root cause (confirmed 2026-12-13 via an lldb breakpoint on
/// `-[NSApplication terminate:]`): the MenuBarExtra panel is the app's only
/// `NSWindow`. Dismissing it (clicking outside) makes AppKit run
/// `_scheduleCheckForTerminateAfterLastWindowClosed`, which — with no delegate
/// opting out — terminates the app. The backtrace was
/// `terminate:` ← `_terminateFromSender:` ← `_scheduleCheckForTerminateAfterLastWindowClosed`
/// ← runloop timer, reached through SwiftUI's `runApp`.
///
/// Returning `false` here means "last window closed" no longer quits the app;
/// the menu-bar icon stays and the user quits explicitly via the panel's Quit
/// button (`NSApp.terminate(nil)`, which goes through `applicationShouldTerminate:`
/// — left unimplemented so its default allows termination).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Menu bar label + launch hooks: with `HANDBAR_OPEN_UPSCALER=1` the upscaler
/// window opens (and activates) at launch, `HANDBAR_OPEN_AWAKE=1` does the
/// same for the awake window, `HANDBAR_OPEN_COLORPICKER=1` for the
/// color-picker palette window, `HANDBAR_OPEN_POWEROCR=1` for the PowerOCR
/// text-history window, `HANDBAR_OPEN_POWERRENAME=1` for the PowerRename
/// window, `HANDBAR_OPEN_IMAGERESIZER=1` for the ImageResizer window,
/// `HANDBAR_OPEN_LIGHTSWITCH=1` for the LightSwitch window,
/// `HANDBAR_OPEN_HOSTS=1` for the Hosts window,
/// `HANDBAR_OPEN_MOUSE_UTILS=1` for the Mouse Utils window,
/// `HANDBAR_OPEN_ZOOMIT=1` for the ZoomIt window,
/// `HANDBAR_OPEN_KEYBOARD_MANAGER=1` for the Keyboard Manager window,
/// `HANDBAR_OPEN_WINDOW_MANAGER=1` for the Window Manager window, and
/// `HANDBAR_OPEN_LAUNCHER=1` shows the launcher panel at launch —
/// for UI tests and direct dev access, bypassing the "XCUITest can't click
/// the menu bar icon" limitation. The hooks are
/// independent (each checks its own env). Note: the hooks only fire while the
/// menu bar icon is shown (the label is what hosts it); that's the default
/// setting.
struct MenuBarLabelView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var awake: AwakeController
    @EnvironmentObject private var launcher: LauncherSession

    var body: some View {
        Label {
            Text(LocalizedStringKey("app.name"))
        } icon: {
            // 图标整切（设计 §2.4 A 案）：唤醒中 → 咖啡杯；空闲 → sparkles。
            Image(systemName: awake.isActive ? "cup.and.saucer.fill" : "sparkles")
        }
        // The custom-label initializer doesn't guarantee the status item's
        // accessibility label; the panel UI tests locate the item by
        // `label == 'HandyBar'`, so pin it explicitly.
        .accessibilityLabel(Text(LocalizedStringKey("app.name")))
        .onAppear {
            let environment = ProcessInfo.processInfo.environment
            if environment["HANDBAR_OPEN_UPSCALER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_UPSCALER=1 — opening the upscaler window at launch")
                ModuleWindow.open(id: "upscaler", via: openWindow)
            }
            if environment["HANDBAR_OPEN_AWAKE"] == "1" {
                Self.logger.info("HANDBAR_OPEN_AWAKE=1 — opening the awake window at launch")
                ModuleWindow.open(id: "awake", via: openWindow)
            }
            if environment["HANDBAR_OPEN_COLORPICKER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_COLORPICKER=1 — opening the color-picker window at launch")
                ModuleWindow.open(id: "color-picker", via: openWindow)
            }
            if environment["HANDBAR_OPEN_POWEROCR"] == "1" {
                Self.logger.info("HANDBAR_OPEN_POWEROCR=1 — opening the power-ocr window at launch")
                ModuleWindow.open(id: "power-ocr", via: openWindow)
            }
            if environment["HANDBAR_OPEN_POWERRENAME"] == "1" {
                Self.logger.info("HANDBAR_OPEN_POWERRENAME=1 — opening the power-rename window at launch")
                ModuleWindow.open(id: "power-rename", via: openWindow)
            }
            if environment["HANDBAR_OPEN_IMAGERESIZER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_IMAGERESIZER=1 — opening the image-resizer window at launch")
                ModuleWindow.open(id: "image-resizer", via: openWindow)
            }
            if environment["HANDBAR_OPEN_LIGHTSWITCH"] == "1" {
                Self.logger.info("HANDBAR_OPEN_LIGHTSWITCH=1 — opening the light-switch window at launch")
                ModuleWindow.open(id: "light-switch", via: openWindow)
            }
            if environment["HANDBAR_OPEN_HOSTS"] == "1" {
                Self.logger.info("HANDBAR_OPEN_HOSTS=1 — opening the hosts window at launch")
                ModuleWindow.open(id: "hosts", via: openWindow)
            }
            if environment["HANDBAR_OPEN_MOUSE_UTILS"] == "1" {
                Self.logger.info("HANDBAR_OPEN_MOUSE_UTILS=1 — opening the mouse-utils window at launch")
                ModuleWindow.open(id: "mouse-utils", via: openWindow)
            }
            if environment["HANDBAR_OPEN_ZOOMIT"] == "1" {
                Self.logger.info("HANDBAR_OPEN_ZOOMIT=1 — opening the zoomit window at launch")
                ModuleWindow.open(id: "zoomit", via: openWindow)
            }
            if environment["HANDBAR_OPEN_KEYBOARD_MANAGER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_KEYBOARD_MANAGER=1 — opening the keyboard-manager window at launch")
                ModuleWindow.open(id: "keyboard-manager", via: openWindow)
            }
            if environment["HANDBAR_OPEN_WINDOW_MANAGER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_WINDOW_MANAGER=1 — opening the window-manager window at launch")
                ModuleWindow.open(id: "window-manager", via: openWindow)
            }
            if environment["HANDBAR_OPEN_LAUNCHER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_LAUNCHER=1 — showing the launcher panel at launch")
                launcher.show()
            }
        }
    }

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "App")
}

/// App 侧 ColorPicker 会话接线（Task 6）：全局热键 ⌥⇧C + 覆盖窗生命周期 +
/// isPicking 观察——按 T5 `PickerOverlayController` 契约（类注释）把三件 glue
/// 起来：`.entering` → show()；onPick → commit（isPicking=false → 此处观察
/// → dismiss，左键提交路径的销毁由观察驱动）；onCancel → cancel（覆盖窗自行
/// dismiss，dismiss 幂等，双触安全）。
///
/// 无 @Published：纯接线/生命周期持有者——ObservableObject conformance 仅为
/// 满足 @StateObject（App struct 可被 SwiftUI 重建，会话对象需单实例所有权）。
@MainActor
final class ColorPickerSession: ObservableObject {
    private let controller: ColorPickerController
    private let overlay: PickerOverlayController
    // 热键泛化（PowerOCR Task 1，D6）：显式实例配置——⌥⇧C/"HBPK"/id 1 = 原硬编码
    // 行为字节级不变（ColorPicker 侧唯一触碰）。
    private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_C, modifiers: optionKey | shiftKey,
                                         signature: 0x4842504b /* "HBPK" */, id: 1)
    private var cancellables: Set<AnyCancellable> = []

    init(engine: ColorCaptureEngine, controller: ColorPickerController) {
        self.controller = controller
        // T5 契约：注入闭包不得强捕获覆盖层 controller（成环）——这里捕获的是
        // ColorPickerController（weak，本就 app 生命周期 @StateObject）。
        // onPick/onCancel 由 AppKit 事件处理（mouseDown/keyDown）调用——恒在
        // 主线程（T5 线程模型记录），assumeIsolated 桥接 actor 隔离（诚实，
        // 非 Task hop——热键→覆盖层须同步）。
        let overlay = PickerOverlayController(
            engine: engine,
            onPick: { [weak controller] rgba in
                MainActor.assumeIsolated { controller?.commit(rgba) }
            },
            onCancel: { [weak controller] in
                MainActor.assumeIsolated { controller?.cancel() }
            }
        )
        self.overlay = overlay

        // 左键提交路径销毁（T5 契约）：commit → isPicking=false → dismiss。
        // 闭包强捕获局部 overlay 引用（不经 self——防 session↔订阅环）。
        controller.$isPicking
            .removeDuplicates()
            .sink { isPicking in
                if !isPicking { overlay.dismiss() }
            }
            .store(in: &cancellables)

        // 热键 ⌥⇧C 注册于 app 启动（App.init 创建本会话时）。handler 经 Carbon
        // application event target 主 runloop 派发（T5 线程模型记录：主线程回调，
        // 无需 hop）。weak self 防 session↔registrar 环（registrar 持 handler box
        // 至 app 生命周期）。注册失败 → registrar 内部已如实日志（OSStatus），
        // 此处不重复——热键不可用但面板/钩子路径仍诚实可用（降级不伪装）。
        hotKey.install { [weak self] in
            MainActor.assumeIsolated {
                self?.handleHotKey()
            }
        }
    }

    /// ⌥⇧C 处理：preflight 拦截（设计 D1）——授权 → 覆盖层展示；被拒 → 诚实
    /// NSAlert（G3/A1：不进覆盖层、不伪造）。取色模式期间重入由 controller
    /// requestPicking no-op 防护（T4），热键无需摘挂。
    private func handleHotKey() {
        switch controller.requestPicking() {
        case .entering:
            overlay.show()
        case .permissionDenied:
            Self.showPermissionAlert()
        }
    }

    /// 权限被拒引导（G3）：LSUIElement 不自动前置——先 activate 再弹 alert，
    /// 否则 alert 可能不可见/不可聚焦。「去系统设置」→ 屏幕录制隐私面板
    /// （授权后系统要求重启 app——message 文案如实写明）。
    private static func showPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        // 系统登记（owner 验收发现）：preflight（CGPreflightScreenCaptureAccess）
        // 只检查不注册——不调 request，app 永远不会出现在「录屏与系统录音」
        // 列表（该列表只显示请求过权限的 app），真实用户会同样卡死。request
        // 触发系统登记/提示；系统自带去重（未做决定前不反复弹窗），重复调用
        // 安全。返回值不分支：首次请求后恒为 false（授权须重启生效），引导
        // 路径不变。
        _ = CGRequestScreenCaptureAccess()
        let alert = NSAlert()
        alert.messageText = NSLocalizedString(
            "colorpicker.error.permission.message",
            comment: "Alert body shown when the color-picker hotkey is pressed without Screen Recording permission."
        )
        alert.addButton(withTitle: NSLocalizedString(
            "colorpicker.error.permission.openSettings",
            comment: "Button on the permission alert that opens the Screen Recording pane of System Settings."
        ))
        alert.addButton(withTitle: NSLocalizedString(
            "colorpicker.error.permission.cancel",
            comment: "Button that dismisses the screen-recording permission alert without opening System Settings."
        ))
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 粘贴板写入单一出处（Task 6）：控制器注入的 copy 闭包（commit 路径）与
    /// 调色板窗口重复制共用本函数；hex 格式化单一出处 = `ColorHex.string`。
    /// nonisolated：调用方（commit / 调色板点击）恒在主线程。
    nonisolated static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// App 侧 PowerOCR 会话接线（Task 6）：全局热键 ⌥⇧O + 框选覆盖窗生命周期 +
/// isPicking 观察——按 T5 `RegionSelectOverlayController` 契约（类注释）把三件
/// glue 起来：`.entering` → show()；onSubmit → controller.submit（同步捕获 +
/// 异步识别——识别中 isPicking 保持 true → 覆盖窗维持识别中态）；识别结束/
/// 取消/捕获失败 → isPicking=false → 此处观察 → dismiss（dismiss 幂等，
/// 右键/ESC 路径覆盖窗已自行 dismiss，双触安全）。
///
/// 无 @Published：纯接线/生命周期持有者——ObservableObject conformance 仅为
/// 满足 @StateObject（App struct 可被 SwiftUI 重建，会话对象需单实例所有权）。
@MainActor
final class PowerOCRSession: ObservableObject {
    private let controller: OCRPickerController
    private let overlay: RegionSelectOverlayController
    // 热键泛化（PowerOCR Task 1，D6）：显式实例配置——⌥⇧O/"HBOC"/id 2
    // （kVK_ANSI_O = 0x1F，Events.h:227；与 ColorPicker 的 ⌥⇧C/"HBPK"/id 1
    // 并存，同 app 内组合不同）。
    private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_O, modifiers: optionKey | shiftKey,
                                         signature: 0x48424F43 /* "HBOC" */, id: 2)
    private var cancellables: Set<AnyCancellable> = []

    init(controller: OCRPickerController) {
        self.controller = controller
        // T5 契约：注入闭包不得强捕获 RegionSelectOverlayController（成环）——
        // 这里捕获的是 OCRPickerController（weak，本就 app 生命周期 @StateObject）。
        // onSubmit/onCancel 由 AppKit 事件处理（mouseUp/keyDown）调用——恒在主
        // 线程（T5 线程模型记录），assumeIsolated 桥接 actor 隔离（诚实，非
        // Task hop——热键→覆盖层须同步）。
        let overlay = RegionSelectOverlayController(
            onSubmit: { [weak controller] x, y, width, height, screen in
                MainActor.assumeIsolated {
                    controller?.submit(x: x, y: y, width: width, height: height, screen: screen)
                }
            },
            onCancel: { [weak controller] in
                MainActor.assumeIsolated { controller?.cancel() }
            }
        )
        self.overlay = overlay

        // 覆盖窗销毁（T5/T6 契约）：isPicking=false → dismiss。三个收敛点共用
        // 此路径——① 识别结束（apply 双 false）；② 取消（右键/ESC 已自行
        // dismiss，幂等 no-op）；③ 捕获失败（submit 内 isPicking=false）。
        // 识别中 isPicking 保持 true → 窗口维持识别中态（选区矩形保持绘制）。
        // 闭包强捕获局部 overlay 引用（不经 self——防 session↔订阅环）。
        controller.$isPicking
            .removeDuplicates()
            .sink { isPicking in
                if !isPicking { overlay.dismiss() }
            }
            .store(in: &cancellables)

        // 热键 ⌥⇧O 注册于 app 启动（App.init 创建本会话时）。handler 经 Carbon
        // application event target 主 runloop 派发（T5 线程模型记录：主线程回调，
        // 无需 hop）。weak self 防 session↔registrar 环（registrar 持 handler box
        // 至 app 生命周期）。注册失败 → registrar 内部已如实日志（OSStatus），
        // 此处不重复——热键不可用但面板/钩子路径仍诚实可用（降级不伪装）。
        hotKey.install { [weak self] in
            MainActor.assumeIsolated {
                self?.handleHotKey()
            }
        }
    }

    /// ⌥⇧O 处理：preflight 拦截（设计 D1）——授权 → 覆盖层展示；被拒 → 诚实
    /// NSAlert（G3/A1：不进覆盖层、不伪造）。框选/识别中重入由 controller
    /// requestPicking no-op 防护（T4），热键无需摘挂。
    private func handleHotKey() {
        switch controller.requestPicking() {
        case .entering:
            overlay.show()
        case .permissionDenied:
            Self.showPermissionAlert()
        }
    }

    /// 权限被拒引导（G3）：LSUIElement 不自动前置——先 activate 再弹 alert，
    /// 否则 alert 可能不可见/不可聚焦。「去系统设置」→ 屏幕录制隐私面板
    /// （授权后系统要求重启 app——message 文案如实写明）。
    ///
    /// **键复用注记（命名债务）**：复用 `colorpicker.error.permission.*` 三键
    /// ——文案语义逐字适用（同一录屏权限 + 重启提示），设计定稿收窄裁决 =
    /// 键数最省；若 ColorPicker 未来更名，此三键须一并更名（递延，与设计
    /// §7.6 命名债务同批）。
    private static func showPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        // 系统登记（owner 验收发现，沿 ColorPickerSession 先例）：preflight
        // （CGPreflightScreenCaptureAccess）只检查不注册——不调 request，app
        // 永远不会出现在「录屏与系统录音」列表，真实用户会同样卡死。request
        // 触发系统登记/提示；系统自带去重，重复调用安全。返回值不分支：首次
        // 请求后恒为 false（授权须重启生效），引导路径不变。
        _ = CGRequestScreenCaptureAccess()
        let alert = NSAlert()
        alert.messageText = NSLocalizedString(
            "colorpicker.error.permission.message",
            comment: "Alert body shown when the color-picker hotkey is pressed without Screen Recording permission."
        )
        alert.addButton(withTitle: NSLocalizedString(
            "colorpicker.error.permission.openSettings",
            comment: "Button on the permission alert that opens the Screen Recording pane of System Settings."
        ))
        alert.addButton(withTitle: NSLocalizedString(
            "colorpicker.error.permission.cancel",
            comment: "Button that dismisses the screen-recording permission alert without opening System Settings."
        ))
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 粘贴板写入单一出处（Task 6）：控制器注入的 copy 闭包（识别成功路径）
    /// 与历史窗口行重复制共用本函数——**完整原文**（未 trim，§7.5）。
    /// nonisolated：调用方（apply / 历史行点击）恒在主线程。
    nonisolated static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
