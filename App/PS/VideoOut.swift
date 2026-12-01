import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Metal
import SwiftUI
import UIKit

/**
 * The console's video on the phone's screen as it plays, as the Android app's VideoOut / GlFrames.show:
 * every decoded frame (PS5, Xbox stream, capture card) is copied on the GPU (Core Image on Metal, with
 * the same studio-levels stretch as the reading for the PS5) into a frame of our own and handed to
 * each [VideoSurfaceView] on screen (an AVSampleBufferDisplayLayer, which shows it at once). The
 * reading takes its own frames from the stream, apart from this. A frame that comes while the last is
 * still being copied is skipped, so the decoder never waits.
 *
 * (The decoder's and the capture card's buffers are never kept by the layer: they come from small
 * pools, and a buffer held on screen would make the decoder or the card drop frames.)
 */
final class VideoOut: @unchecked Sendable {
    static let shared = VideoOut()

    /** told on the main thread when the video starts showing (true) and when it stops (false) */
    var onLive: ((Bool) -> Void)?

    private let queue = DispatchQueue(label: "video-out", qos: .userInteractive)
    private let lock = NSLock()
    private var busy = false
    private var busySince: TimeInterval = 0
    private var live = false
    /** the surfaces on screen now (weak; under the lock) */
    private let surfaces = NSHashTable<AVSampleBufferDisplayLayer>.weakObjects()
    /** the stream line's meter while a console's stream has it: told of each frame shown */
    var meter: StreamMeter? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return meterNow
        }
        set {
            lock.lock()
            meterNow = newValue
            lock.unlock()
        }
    }
    private var meterNow: StreamMeter?
    private let context: CIContext = {
        let opts: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false]
        if let d = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: d, options: opts) }
        return CIContext(options: opts)
    }()
    /** our frames (on [queue]): BGRA, the size of the last */
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)

    /** the widest frame shown (a 1440p or 4K Xbox stream is shown at 1080p) */
    static let maxWidth: CGFloat = 1920

    /** our frames at most at once */
    private static let frames = 4

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        lock.lock()
        surfaces.add(layer)
        lock.unlock()
    }

    func detach(_ layer: AVSampleBufferDisplayLayer) {
        lock.lock()
        surfaces.remove(layer)
        lock.unlock()
    }

    /** A decoded frame (on the decoder's thread). [stretch]: the PS5's studio levels (not a capture card's HDMI picture). */
    func show(_ buffer: CVPixelBuffer, stretch: Bool = true) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        // (a copy that never finished, in the background: given up after 2 s)
        if busy && now - busySince > 2 { busy = false }
        guard Gpu.allowed, !busy else {
            lock.unlock()
            return
        }
        let first = !live
        live = true
        busy = true
        busySince = now
        lock.unlock()
        if first { DispatchQueue.main.async { [weak self] in self?.onLive?(true) } }
        queue.async { [self] in
            defer {
                lock.lock()
                busy = false
                lock.unlock()
            }
            lock.lock()
            let layers = surfaces.allObjects
            lock.unlock()
            // (only to layers that take it now: a layer that doesn't show what it's given — off screen, the app
            // leaving — keeps every frame queued, 8 MB each at 1080p, until the phone runs out of memory)
            let ready = layers.filter { l in
                // (iOS stops the layer while the app is in the background: started again here)
                if l.status == .failed { l.flush() }
                if l.isReadyForMoreMediaData { return true }
                l.flush()
                return false
            }
            guard !ready.isEmpty, let frame = copy(buffer, stretch: stretch), let sample = Self.sample(frame) else { return }
            for l in ready { l.enqueue(sample) }
            meter?.shown()
        }
    }

    /** The stream ended: the surfaces are cleared. */
    func stop() {
        lock.lock()
        live = false
        let layers = surfaces.allObjects
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            for l in layers { l.flushAndRemoveImage() }
            self?.onLive?(false)
        }
    }

    /** [buffer] drawn into one of our frames (on [queue]) */
    private func copy(_ buffer: CVPixelBuffer, stretch: Bool) -> CVPixelBuffer? {
        if CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) == nil {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        var image = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        let s = min(1, Self.maxWidth / image.extent.width)
        if s < 1 { image = image.transformed(by: CGAffineTransform(scaleX: s, y: s)) }
        let w = Int(image.extent.width.rounded(.down)), h = Int(image.extent.height.rounded(.down))
        guard w > 0, h > 0 else { return nil }
        if stretch {
            let g = CGFloat(FrameConverter.gain), b = CGFloat(FrameConverter.bias)
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: b, y: b, z: b, w: 0),
            ]).applyingFilter("CIColorClamp")
        }
        if pool == nil || poolSize != (w, h) {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            pool = nil
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: 3] as CFDictionary, attrs as CFDictionary, &pool)
            poolSize = (w, h)
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        // (a few frames at most: one shown, one being drawn, one waiting; a frame held longer is skipped, never another
        // made — the pool would otherwise grow with every frame a layer holds on to)
        let aux = [kCVPixelBufferPoolAllocationThresholdKey as String: Self.frames] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux, &out) == kCVReturnSuccess, let out else { return nil }
        context.render(image, to: out, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: nil)
        return out
    }

    /** [frame] as a sample the layer shows at once */
    private static func sample(_ frame: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame, formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

/** Where [VideoOut] shows the console's video: under the preview's areas and the core's TV page. */
final class VideoSurfaceView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        display.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { VideoOut.shared.attach(display) } else { VideoOut.shared.detach(display) }
    }
}

/** [VideoSurfaceView] in SwiftUI */
struct VideoSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> VideoSurfaceView { VideoSurfaceView() }
    func updateUIView(_ v: VideoSurfaceView, context: Context) {}
}
