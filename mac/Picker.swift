import AppKit
import ScreenCaptureKit

/// Points at a window or a screen itself instead of choosing it from the list. macOS draws all of it, the same way as for
/// Zoom and Teams: the window under the pointer lights up and gets a Share button.
@MainActor
final class Picker: NSObject, SCContentSharingPickerObserver {
    private let picker = SCContentSharingPicker.shared
    private let done: (Source?) -> Void

    /// Before macOS 15.2 an app was not told which window was picked.
    static var works: Bool { if #available(macOS 15.2, *) { true } else { false } }

    /// `done` gets nothing when the presenter cancels.
    init(done: @escaping (Source?) -> Void) {
        self.done = done
        super.init()
        picker.add(self)
    }

    func open(_ style: SCShareableContentStyle, without hidden: [CGWindowID]) {
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = style == .display ? .singleDisplay : .singleWindow
        configuration.excludedWindowIDs = hidden.map(Int.init)
        configuration.excludedBundleIDs = [Bundle.main.bundleIdentifier ?? ""]
        picker.defaultConfiguration = configuration
        picker.isActive = true
        picker.present(using: style)
    }

    private func finish(_ source: Source?) {
        picker.isActive = false
        done(source)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        var source: Source?
        if #available(macOS 15.2, *) {
            source = filter.includedWindows.first.map { .window($0.windowID) } ?? filter.includedDisplays.first.map { .screen($0.displayID) }
        }
        Task { @MainActor [source] in self.finish(source) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.finish(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            NSSound.beep()
            self.finish(nil)
        }
    }
}
