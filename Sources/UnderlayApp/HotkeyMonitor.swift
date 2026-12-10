import Carbon.HIToolbox
import Foundation
import UnderlayRuntime

/// Zero-TCC global hotkey monitor backed by Carbon `RegisterEventHotKey`.
/// Delivers both `onKeyDown` and `onKeyUp` callbacks on the main run loop so
/// HUD Peek supports instant hold-to-glance and tap-to-latch without Accessibility
/// or Input Monitoring permissions.
final class HotkeyMonitor {
    enum RegistrationStatus: Equatable {
        case disabled
        case registered(PeekHotkeySpec)
        case conflict(PeekHotkeySpec, OSStatus)
    }

    private static let signature: OSType = 0x554E444C // 'UNDL'
    private static let hotKeyNumericID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private(set) var status: RegistrationStatus = .disabled

    var onKeyDown: (() -> Void)?
    var onKeyUp: (() -> Void)?

    init() {
        installHandler()
    }

    deinit {
        unregister()
        if let eh = eventHandlerRef {
            RemoveEventHandler(eh)
            eventHandlerRef = nil
        }
    }

    private func installHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let result = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hkID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard paramStatus == noErr,
                      hkID.signature == HotkeyMonitor.signature,
                      hkID.id == HotkeyMonitor.hotKeyNumericID else {
                    return OSStatus(eventNotHandledErr)
                }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(event)
                if kind == UInt32(kEventHotKeyPressed) {
                    monitor.onKeyDown?()
                } else if kind == UInt32(kEventHotKeyReleased) {
                    monitor.onKeyUp?()
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            selfPtr,
            &eventHandlerRef
        )
        if result != noErr {
            NSLog("Underlay HotkeyMonitor: InstallEventHandler failed (%d)", result)
        }
    }

    @discardableResult
    func register(_ spec: PeekHotkeySpec?) -> RegistrationStatus {
        unregister()
        guard let spec else {
            status = .disabled
            return status
        }
        guard eventHandlerRef != nil else {
            status = .conflict(spec, OSStatus(eventInternalErr))
            return status
        }
        let carbonMods = Self.carbonModifiers(spec.modifiers)
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyNumericID)
        var ref: EventHotKeyRef?
        let regStatus = RegisterEventHotKey(
            spec.keyCode,
            carbonMods,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if regStatus == noErr, let ref {
            hotKeyRef = ref
            status = .registered(spec)
        } else {
            hotKeyRef = nil
            status = .conflict(spec, regStatus)
            NSLog("Underlay HotkeyMonitor: RegisterEventHotKey(%@) failed (%d)", spec.serialized, regStatus)
        }
        return status
    }

    func unregister() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        status = .disabled
    }

    private static func carbonModifiers(_ mods: PeekHotkeyModifiers) -> UInt32 {
        var mask: UInt32 = 0
        if mods.contains(.command) { mask |= UInt32(cmdKey) }
        if mods.contains(.option) { mask |= UInt32(optionKey) }
        if mods.contains(.control) { mask |= UInt32(controlKey) }
        if mods.contains(.shift) { mask |= UInt32(shiftKey) }
        return mask
    }
}
