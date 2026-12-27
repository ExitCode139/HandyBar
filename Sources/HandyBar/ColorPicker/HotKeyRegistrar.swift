import Foundation
import Carbon
import os

/// Carbon 全局热键薄封装（Task 5；PowerOCR Task 1 泛化，D6）：每实例经 init 配置
/// （keyCode/modifiers/signature/id）——ColorPickerSession 挂 ⌥⇧C（kVK_ANSI_C = 0x08
/// + optionKey|shiftKey，signature "HBPK"/id 1）；PowerOCR 挂 ⌥⇧O（kVK_ANSI_O = 0x1F，
/// signature "HBOC"/id 2）；MouseUtils ⌥⇧M/"HBMS"/id 3；ZoomIt ⌥⇧Z/"HBZI"/id 4；
/// Launcher ⌥⇧L/"HBLN"/id 5。
///
/// ## SDK 核实记录（Step 1，头文件为准）
/// - `RegisterEventHotKey(UInt32 keyCode, UInt32 modifiers, EventHotKeyID, EventTargetRef?,
///   OptionBits, EventHotKeyRef*) -> OSStatus`——CarbonEvents.h:15484（10.0+）。
///   头文件注：「Not thread safe」+ 同一 app 内同一组合只能注册一次。
/// - `UnregisterEventHotKey(EventHotKeyRef?)`——CarbonEvents.h:15521。
///   头文件注：app 终止时无需注销（OS 回收）；本封装仍提供显式 `uninstall()`（幂等）。
/// - `InstallEventHandler(EventTargetRef?, EventHandlerUPP?, Int, UnsafePointer<EventTypeSpec>?,
///   UnsafeMutableRawPointer?, EventHandlerRef*?) -> OSStatus`——CarbonEvents.h。
/// - `GetApplicationEventTarget() -> EventTargetRef?`——CarbonEvents.h:14969。
/// - 事件常量：`kEventClassKeyboard = 'keyb'`、`kEventHotKeyPressed = 5`；
///   hotkey id 经 `kEventParamDirectObject` 携带（`typeEventHotKeyID = 'hkid'`）。
/// - `GetEventParameter` 的 name/type 参数 Swift 导入为 `EventParamName`/`EventParamType`
///   （= UInt32）——常量需显式 `UInt32(...)` 桥接。
///
/// ## ⚠️ bug ③ 修复（2026-12-26）：单共享 event handler + id 派发
/// **根因**：原实现每个 HotKeyRegistrar 实例各自 `InstallEventHandler`。但 `upp` 闭包
/// 是无捕获（EventHandlerUPP C 约定）→ Swift 把它们编译成**同一个静态 C 函数指针**。
/// 对同一 target（GetApplicationEventTarget）+ 同一事件（kEventClassKeyboard/
/// kEventHotKeyPressed）用**同一函数指针**装 5 次，最终只有一个 handler 生效——运行时
/// 实证（/tmp/hb-delivery.log）：仅最后安装的 Launcher（id 5）收到全部 5 个热键的事件，
/// 其余 4 个热键（⌥⇧C/O/Z/M）的事件被它收到后因 id 不符被丢弃 → 「只有 ⌥⇧L 有反应」。
///
/// **修复**（Apple 热键标准模式）：只装**一个**共享 event handler + 静态注册表
/// `registry: [id → HandlerBox]` 按 hotkey id 派发。每个 `install()` 把自己的 box 登记进
/// 注册表并 `RegisterEventHotKey`；共享 handler 收到事件 → 读 hotkey id → 查注册表 →
/// 调对应 handler。只有一个 handler，从根上消除多 handler 派发问题。
///
/// ## 线程模型
/// application event target 的事件在主 runloop 派发 → 共享 handler 回调在主线程；
/// install/uninstall 亦须主线程（头文件 "Not thread safe"）。注册表 `registry` 恒主线程
/// 访问（无锁；Swift 5 模式，沿项目 static var 先例）。
final class HotKeyRegistrar {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "HotKey")

    // MARK: - 共享派发状态（bug ③ 修复；恒主线程访问，无锁）

    /// hotkey id → 处理盒。id 唯一（头文件：同 app 内同组合只能注册一次；本 app id 1–5）。
    private static var registry: [UInt32: HandlerBox] = [:]
    /// 共享 event handler 引用（nil = 未装；ensureSharedHandler 幂等装一次）。
    private static var sharedEventHandlerRef: EventHandlerRef?

    /// 热键配置（实例化）。signature+id 用于事件 id 校验与注册表键。
    private let hotKeyID: EventHotKeyID
    private let keyCode: Int
    private let modifiers: Int

    init(keyCode: Int, modifiers: Int, signature: UInt32, id: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.hotKeyID = EventHotKeyID(signature: signature, id: id)
    }

    private var hotKeyRef: EventHotKeyRef?

    /// 安装热键（主线程）。已安装 → 告警 + no-op（不替换）。
    /// 注册失败 → Logger.error 带 OSStatus，返回 false，**绝不 crash**（诚实日志）。
    @discardableResult
    func install(handler: @escaping () -> Void) -> Bool {
        guard hotKeyRef == nil else {
            Self.logger.warning("install: hotkey already installed — ignoring duplicate install()")
            return false
        }

        // 登记进共享注册表（ARC 持有 box；无需 Unmanaged 裸指针——共享 handler 直接查表）。
        let box = HandlerBox(handler: handler, signature: hotKeyID.signature, id: hotKeyID.id)
        Self.registry[hotKeyID.id] = box

        // 确保共享 event handler 已装（恰一次）。
        Self.ensureSharedHandler()

        // 注册本热键（OS 级）。
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode),
                                         UInt32(modifiers),
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        guard status == noErr, let ref else {
            // 失败回滚：摘出注册表——不留半套。共享 handler 无需摘（其它热键仍在用）。
            Self.logger.error("RegisterEventHotKey failed (signature \(self.hotKeyID.signature), id \(self.hotKeyID.id)): OSStatus \(status) — hotkey NOT active")
            Self.registry[hotKeyID.id] = nil
            return false
        }
        hotKeyRef = ref
        return true
    }

    /// 卸载（主线程，**幂等**）：注销热键 + 摘出注册表。共享 event handler 不摘
    /// （其它热键仍在用；注册表空时它收到事件也只 no-op 丢弃，无害）。未安装时 = no-op。
    func uninstall() {
        if let hotKeyRef {
            let status = UnregisterEventHotKey(hotKeyRef)
            if status != noErr {
                Self.logger.error("UnregisterEventHotKey failed: OSStatus \(status)")
            }
            self.hotKeyRef = nil
        }
        Self.registry[hotKeyID.id] = nil
    }

    // MARK: - 共享 event handler（bug ③ 修复核心）

    /// 装共享 event handler（幂等：仅首次实际安装）。C 闭包无捕获（EventHandlerUPP C
    /// 约定）——一切状态经静态注册表 + 事件参数，故可安全转为 C 函数指针。
    private static func ensureSharedHandler() {
        guard sharedEventHandlerRef == nil else { return }

        let upp: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return noErr }
            var hkID = EventHotKeyID()
            let paramStatus = GetEventParameter(
                eventRef,
                UInt32(kEventParamDirectObject),
                UInt32(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID)
            guard paramStatus == noErr else { return noErr }
            guard let box = HotKeyRegistrar.registry[hkID.id],
                  box.signature == hkID.signature else {
                return noErr
            }
            box.handler()
            return noErr
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), upp, 1,
                                                &eventType, nil, &sharedEventHandlerRef)
        guard installStatus == noErr else {
            Self.logger.error("InstallEventHandler (shared) failed: OSStatus \(installStatus)")
            return
        }
    }

    /// 处理盒（ARC 持于静态注册表）。携带 signature/id 供事件 id 校验。
    private final class HandlerBox {
        let handler: () -> Void
        let signature: UInt32
        let id: UInt32
        init(handler: @escaping () -> Void, signature: UInt32, id: UInt32) {
            self.handler = handler
            self.signature = signature
            self.id = id
        }
    }
}