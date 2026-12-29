import AppKit
import ScreenCaptureKit

/// Streams one window or one screen into one or more layers.
@MainActor
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let layers: [CALayer]
    var frozen = false
    /// Tells whether the presenter ended it from macOS itself: its picker or the menu bar.
    var onStop: ((_ byPresenter: Bool) -> Void)?
    private var stream: SCStream?
    private var size = CGSize.zero

    init(layers: [CALayer]) { self.layers = layers }

    func start(window: SCWindow, cursor: Bool) async throws {
        try await start(SCContentFilter(desktopIndependentWindow: window), framesPerSecond: 60, cursor: cursor)
    }

    func start(screen: SCDisplay, without apps: [SCRunningApplication], framesPerSecond: Int32) async throws {
        try await start(SCContentFilter(display: screen, excludingApplications: apps, exceptingWindows: []), framesPerSecond: framesPerSecond, cursor: true)
    }

    /// Only these windows, at their places on the screen.
    func start(screen: SCDisplay, only windows: [SCWindow]) async throws {
        configuration.queueDepth = 7 // three frames are kept for `held`
        remembers = true
        try await start(SCContentFilter(display: screen, including: windows), framesPerSecond: 60, cursor: true)
    }

    func change(screen: SCDisplay, only windows: [SCWindow]) async {
        try? await stream?.updateContentFilter(SCContentFilter(display: screen, including: windows))
    }

    /// Goes back to the picture from before the desktop started to slide away, which macOS reports about 0.6 s late.
    var held = false {
        didSet {
            guard held != oldValue, let frame = held ? older ?? latest : latest else { return }
            draw(frame)
        }
    }
    private var remembers = false
    private var latest: CMSampleBuffer?, newer: CMSampleBuffer?, older: CMSampleBuffer?
    private var latestTime = 0.0, newerTime = 0.0

    private func remember(_ buffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        if now - latestTime >= 1 {
            (older, newer, newerTime) = (latest, latest, now)
        } else if now - newerTime >= 1 {
            (older, newer, newerTime) = (newer, latest, now)
        }
        (latest, latestTime) = (buffer, now)
    }

    func stop() {
        onStop = nil
        let old = stream
        stream = nil
        Task { try? await old?.stopCapture() }
    }

    private func start(_ filter: SCContentFilter, framesPerSecond: Int32, cursor: Bool) async throws {
        size = filter.contentRect.size
        scale = CGFloat(filter.pointPixelScale)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        configuration.showsCursor = cursor
        configuration.ignoreShadowsSingleWindow = true
        configuration.colorSpaceName = CGColorSpace.sRGB
        fit()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        self.stream = stream
        try await stream.startCapture()
    }

    private let configuration = SCStreamConfiguration()
    private var scale: CGFloat = 1
    /// Not whether the layers show anything: that may still be the previous window.
    private var hasDrawn = false

    private func fit() {
        configuration.width = max(2, Int(size.width * scale))
        configuration.height = max(2, Int(size.height * scale))
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        MainActor.assumeIsolated { show(buffer, from: stream) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard stream === self.stream else { return }
            self.stream = nil
            self.onStop?((error as? SCStreamError)?.code == .userStopped)
        }
    }

    private func show(_ buffer: CMSampleBuffer, from stream: SCStream) {
        guard stream === self.stream, !frozen,
              buffer.imageBuffer != nil,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let content = rect(info[.contentRect]), let zoom = info[.contentScale] as? CGFloat, zoom > 0,
              let density = info[.scaleFactor] as? CGFloat
        else { return }
        let real = CGSize(width: content.width / zoom, height: content.height / zoom)
        // Mission Control and minimizing hand over the window shrunken and shifted. Keep the last whole picture meanwhile.
        // Only the width tells: Chrome in full screen is always handed over 32 points taller than the screen shows it.
        if let drawn = rect(info[.screenRect]), drawn.width < real.width - 2, hasDrawn { return }
        // The window changed size, or moved between a Retina screen and an ordinary one.
        if !near(real, size) || density != scale {
            size = real
            scale = density
            fit()
            stream.updateConfiguration(configuration) { _ in }
        }
        if remembers {
            remember(buffer)
            if held { return }
        }
        draw(buffer)
    }

    private func draw(_ buffer: CMSampleBuffer) {
        guard let surface = buffer.imageBuffer.flatMap({ CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }),
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let content = rect(info[.contentRect]), let density = info[.scaleFactor] as? CGFloat else { return }
        hasDrawn = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The picture fills only a part of the frame until the new size takes effect.
        let used = CGRect(x: 0, y: 0, width: min(1, content.maxX * density / CGFloat(IOSurfaceGetWidth(surface))),
                          height: min(1, content.maxY * density / CGFloat(IOSurfaceGetHeight(surface))))
        for layer in layers {
            layer.contents = surface
            layer.contentsRect = used
        }
        CATransaction.commit()
    }

    private func rect(_ value: Any?) -> CGRect? {
        value.flatMap { CGRect(dictionaryRepresentation: $0 as! CFDictionary) }
    }

    private func near(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2 }
}
