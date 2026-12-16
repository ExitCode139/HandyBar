import Foundation
import Carbon
import os

/// Carbon 全局热键薄封装（Task 5）：⌥⇧C（kVK_ANSI_C = 8 + optionKey|shiftKey）触发取色。
///
/// ## SDK 核实记录（Step 1，头文件为准）
/// - `RegisterEventHotKey(UInt32 keyCode, UInt32 modifiers, EventHotKeyID, EventTargetRef?,
///   OptionBits, EventHotKeyRef*) -> OSStatus`——CarbonEvents.h:15484（10.0+）。
///   头文件注：「Not thread safe」+ 同一 app 内同一组合只能注册一次。
/// - `UnregisterEventHotKey(EventHotKeyRef?)`——CarbonEvents.h:15521。
///   头文件注：app 终止时无需注销（OS 回收）；本封装仍提供显式 `uninstall()`（幂等）。
/// - `InstallEventHandler(EventTargetRef?, EventHandlerUPP?, Int, UnsafePointer<EventTypeSpec>?,
///   UnsafeMutableRawPointer?, EventHandlerRef*?) -> OSStatus`——CarbonEvents.h（InstallApplicationEventHandler
///   宏 = GetApplicationEventTarget 版本，CarbonEvents.h:15098）。
/// - `GetApplicationEventTarget() -> EventTargetRef?`——CarbonEvents.h:14969。
/// - 事件常量：`kEventClassKeyboard = 'keyb'`（CarbonEvents.h:1339）、`kEventHotKeyPressed = 5`
///   （CarbonEvents.h:4498）；hotkey id 经 `kEventParamDirectObject` 携带
///   （`typeEventHotKeyID = 'hkid'`，CarbonEvents.h:376/4685）。
/// - `kVK_ANSI_C = 0x08`（Events.h:205）；`optionKey`/`shiftKey` 修饰常量（Events.h:126/124）。
/// - `GetEventParameter` 的 name/type 参数 Swift 导入为 `EventParamName`/`EventParamType`
///   （= UInt32）——常量需显式 `UInt32(...)` 桥接（swiftc probe 2026-12-16 证实）。
///
/// ## 线程模型
/// application event target 的事件在主 runloop 派发 → handler 回调在主线程，T6 可直接
/// 调 @MainActor controller（无需 hop）。install/uninstall 亦须主线程（头文件 "Not thread safe"；
/// T6 从 app 主线程接线）。
final class HotKeyRegistrar {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ColorPicker")

    /// 热键 ID：signature "HBPK"（HandyBar Picker）+ id 1。头文件：同 app 内同组合唯一。
    private static let hotKeyID = EventHotKeyID(signature: 0x4842504b, id: 1)

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    /// passRetained 的 HandlerBox 裸指针（C handler 经 userData 取回）；uninstall/失败回滚时 release。
    private var handlerUserData: UnsafeMutableRawPointer?

    /// 安装热键（主线程）。已安装 → 告警 + no-op（不替换——防 T6 重复接线静默换 handler）。
    /// 注册失败 → Logger.error 带 OSStatus，返回 false，**绝不 crash**（Review Focus 3：诚实日志）。
    @discardableResult
    func install(handler: @escaping () -> Void) -> Bool {
        guard hotKeyRef == nil else {
            Self.logger.warning("install: hotkey already installed — ignoring duplicate install()")
            return false
        }

        let box = HandlerBox(handler: handler)
        let userData = Unmanaged.passRetained(box).toOpaque()
        handlerUserData = userData

        // C 约定 handler：校验 hotkey id（防误投递）→ 取 box → 调闭包。主线程派发。
        let upp: EventHandlerUPP = { _, eventRef, rawUserData -> OSStatus in
            guard let eventRef, let rawUserData else { return noErr }
            var hkID = EventHotKeyID()
            let paramStatus = GetEventParameter(
                eventRef,
                UInt32(kEventParamDirectObject),
                UInt32(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID)
            guard paramStatus == noErr,
                  hkID.signature == HotKeyRegistrar.hotKeyID.signature,
                  hkID.id == HotKeyRegistrar.hotKeyID.id else { return noErr }
            let box = Unmanaged<HandlerBox>.fromOpaque(rawUserData).takeUnretainedValue()
            box.handler()
            return noErr
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), upp, 1,
                                                &eventType, userData, &eventHandlerRef)
        guard installStatus == noErr else {
            Self.logger.error("InstallEventHandler failed: OSStatus \(installStatus)")
            releaseBox()
            return false
        }

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_C),
                                         UInt32(optionKey | shiftKey),
                                         Self.hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        guard status == noErr, let ref else {
            // 失败回滚：先摘事件 handler（停投递），再 release box——不留半套、不泄漏。
            Self.logger.error("RegisterEventHotKey(⌥⇧C) failed: OSStatus \(status) — hotkey NOT active")
            if eventHandlerRef != nil {
                RemoveEventHandler(eventHandlerRef)
                eventHandlerRef = nil
            }
            releaseBox()
            return false
        }
        hotKeyRef = ref
        return true
    }

    /// 卸载（主线程，**幂等**）：顺序关键——先摘事件 handler（停投递），再注销热键，
    /// 最后 release box（防 release 后 handler 再触发）。未安装时调用 = no-op。
    func uninstall() {
        if eventHandlerRef != nil {
            RemoveEventHandler(eventHandlerRef)
            eventHandlerRef = nil
        }
        if let hotKeyRef {
            let status = UnregisterEventHotKey(hotKeyRef)
            if status != noErr {
                Self.logger.error("UnregisterEventHotKey failed: OSStatus \(status)")
            }
            self.hotKeyRef = nil
        }
        releaseBox()
    }

    /// 释放 passRetained 的 box（幂等：nil 安全）。
    private func releaseBox() {
        if let handlerUserData {
            Unmanaged<HandlerBox>.fromOpaque(handlerUserData).release()
            self.handlerUserData = nil
        }
    }

    /// 闭包持有盒（C handler 无捕获 → 经 userData 指针取回）。
    private final class HandlerBox {
        let handler: () -> Void
        init(handler: @escaping () -> Void) { self.handler = handler }
    }
}