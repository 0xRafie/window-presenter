import AppKit
import Carbon.HIToolbox

/// Control-Option shortcuts that work in every app. They need no Accessibility permission.
@MainActor
enum Shortcuts {
    private static var actions: [UInt32: () -> Void] = [:]

    static func add(_ key: Int, _ action: @escaping () -> Void) {
        if actions.isEmpty {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                MainActor.assumeIsolated { Shortcuts.actions[id.id]?() }
                return noErr
            }, 1, &pressed, nil, nil)
        }
        let id = UInt32(actions.count + 1)
        actions[id] = action
        var keyRef: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5750, id: id), GetApplicationEventTarget(), 0, &keyRef)
    }
}
