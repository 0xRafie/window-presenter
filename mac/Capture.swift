import AppKit
import ScreenCaptureKit

/// Streams one window or one screen into one or more layers.
@MainActor
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let layers: [CALayer]
    var frozen = false
    var onStop: (() -> Void)?
    private var stream: SCStream?
    private var size = CGSize.zero

    init(layers: [CALayer]) { self.layers = layers }

    func start(window: SCWindow, cursor: Bool) async throws {
        try await start(SCContentFilter(desktopIndependentWindow: window), framesPerSecond: 60, cursor: cursor)
    }

    func start(screen: SCDisplay, without apps: [SCRunningApplication], framesPerSecond: Int32) async throws {
        try await start(SCContentFilter(display: screen, excludingApplications: apps, exceptingWindows: []), framesPerSecond: framesPerSecond, cursor: true)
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
            self.onStop?()
        }
    }

    private func show(_ buffer: CMSampleBuffer, from stream: SCStream) {
        guard stream === self.stream, !frozen,
              let surface = buffer.imageBuffer.flatMap({ CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }),
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let content = rect(info[.contentRect]), let zoom = info[.contentScale] as? CGFloat, zoom > 0,
              let density = info[.scaleFactor] as? CGFloat
        else { return }
        let real = CGSize(width: content.width / zoom, height: content.height / zoom)
        // Mission Control and minimizing hand over the window shrunken and shifted. Keep the last whole picture meanwhile.
        if let drawn = rect(info[.screenRect]), !near(drawn.size, real), layers[0].contents != nil { return }
        // The window changed size, or moved between a Retina screen and an ordinary one.
        if !near(real, size) || density != scale {
            size = real
            scale = density
            fit()
            stream.updateConfiguration(configuration) { _ in }
        }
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
