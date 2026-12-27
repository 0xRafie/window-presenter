import AppKit
import ScreenCaptureKit

/// macOS's own way to point at a window or a screen, the same one that Zoom, Teams and Presenter Mode open.
@MainActor
final class Picker: NSObject, SCContentSharingPickerObserver {
    /// Older versions do not tell which window was picked.
    static var works: Bool { if #available(macOS 15.2, *) { true } else { false } }

    private let done: (Source?) -> Void
    private(set) var isOpen = false
    /// When it closed, in the time of `NSEvent.timestamp`.
    private(set) var closed = 0.0

    /// `done` gets nothing when the presenter cancels.
    init(done: @escaping (Source?) -> Void) { self.done = done }

    /// Never for the running stream: that way the picker adds windows to it and stays open.
    func open(without windows: [CGWindowID]) {
        guard !isOpen else { return }
        isOpen = true
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
        configuration.excludedWindowIDs = windows.map(Int.init)
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 9 // this app always captures something, and with the usual limit of one the picker does not open
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    func finish(_ source: Source?) {
        guard isOpen else { return }
        isOpen = false
        closed = ProcessInfo.processInfo.systemUptime
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
        done(source)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        var source: Source?
        if #available(macOS 15.2, *) {
            source = filter.includedWindows.first.map { .window($0.windowID) } ?? filter.includedDisplays.first.map { .screen($0.displayID) }
        }
        Task { @MainActor [source] in finish(source) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in finish(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in finish(nil) }
    }
}
