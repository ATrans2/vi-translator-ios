import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/**
 * The Streaming settings (the core's "Streaming" section, config.json's stream_* keys) as a console's
 * stream takes them when it starts. Each one's default is how the app streamed before they existed.
 */
struct StreamOpts {
    /** the stream line over the preview: frames received, decoded and shown a second, decode ms, lost and bad frames, bitrate, size, codec */
    var stats = false
    /**
     * Decoding never waits for the preview or the reading: VideoToolbox decodes asynchronously, and
     * each decoded frame goes to a worker through a one-frame slot (a newer frame replaces one not
     * yet taken), with the frame's bytes written straight into the decoder's memory (no copies).
     */
    var threaded = false
    /** frames offered for reading a second (0: every frame, as before) */
    var readFps = 0
    /** VideoToolbox, the phone's hardware decoder (iOS has no other for the picture on screen) */
    var hardware = true
    /** PS5: H.265 (HEVC) instead of H.264 */
    var h265 = false
    /** PS5: the stream's frames a second (30, as before, or 60) */
    var fps = StreamOpts.iosFps
    /** PS5: the stream's bitrate in kb/s (0: chiaki's own for the resolution, as before) */
    var bitrateKbps = 0
    /** after lost frames or a frame the decoder refused, a key frame is asked for at once (not at most once a second) */
    var fastRecovery = false

    /** the PS5's frames a second before the setting existed (the app asked for 30) */
    static let iosFps = 30

    /** (main thread) */
    static func current(_ cfg: Cfg) -> StreamOpts {
        var o = StreamOpts()
        o.stats = cfg.bool("stream_stats")
        o.threaded = cfg.bool("stream_threaded")
        o.readFps = max(0, min(60, Int(cfg.num("stream_read_fps"))))
        o.hardware = cfg.str("stream_decoder", "hardware") != "software"
        o.h265 = cfg.str("stream_codec", "h264") == "h265"
        // (not set: the app's own default, 30)
        if let n = cfg.value("stream_fps") as? NSNumber {
            o.fps = n.intValue >= 60 ? 60 : 30
        }
        o.bitrateKbps = max(0, min(100_000, Int(cfg.num("stream_bitrate_kbps"))))
        o.fastRecovery = cfg.bool("stream_fast_recovery")
        // (an iPhone without HEVC decoding: H.264, as before)
        if o.h265 && !VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            NSLog("Stream: no HEVC decoder on this device: H.264")
            o.h265 = false
        }
        return o
    }
}

/**
 * The stream line's numbers (stream_stats), counted on the stream's threads and read once a second
 * on the main thread.
 */
final class StreamStats: @unchecked Sendable {
    private let lock = NSLock()
    private var received = 0
    private var decoded = 0
    private var lost = 0
    private var bad = 0
    private var bytes = 0
    private var decodeMs = 0.0
    private var timed = 0
    private var width = 0
    private var height = 0
    private var codec: String
    private var last: (t: TimeInterval, received: Int, decoded: Int, shown: Int, bytes: Int)?

    init(codec: String) {
        self.codec = codec
    }

    /** A frame from the console, before decoding. */
    func receivedFrame(bytes n: Int) {
        lock.lock()
        received += 1
        bytes += n
        lock.unlock()
    }

    /** A decoded frame, [ms] after it went to the decoder. */
    func decodedFrame(ms: Double, _ buffer: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        lock.lock()
        decoded += 1
        decodeMs += ms
        timed += 1
        width = w
        height = h
        lock.unlock()
    }

    /** A frame decoded on the CPU (the app in the background): no time, no GPU buffer. */
    func decodedOnCpu() {
        lock.lock()
        decoded += 1
        lock.unlock()
    }

    func lostFrames(_ n: Int) {
        guard n > 0 else { return }
        lock.lock()
        lost += n
        lock.unlock()
    }

    /** a frame the decoder refused */
    func badFrame() {
        lock.lock()
        bad += 1
        lock.unlock()
    }

    /** The line, from the counts since the last one ([shown]: the preview's pictures so far). Main thread, once a second. */
    func line(shown: Int) -> String {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let cur = (t: now, received: received, decoded: decoded, shown: shown, bytes: bytes)
        let ms = timed > 0 ? decodeMs / Double(timed) : 0
        decodeMs = 0
        timed = 0
        let (lostN, badN, w, h, c) = (lost, bad, width, height, codec)
        let prev = last
        last = cur
        lock.unlock()
        guard let prev, cur.t - prev.t > 0.2 else { return "" }
        let dt = cur.t - prev.t
        func rate(_ a: Int, _ b: Int) -> Int { Int((Double(max(0, a - b)) / dt).rounded()) }
        let mbps = Double(max(0, cur.bytes - prev.bytes)) * 8 / dt / 1_000_000
        var s = "\(rate(cur.received, prev.received))/\(rate(cur.decoded, prev.decoded))/\(rate(cur.shown, prev.shown)) fps"
        s += " · " + String(format: "%.1f ms", ms)
        s += " · \(lostN)/\(badN)"
        s += " · " + String(format: "%.1f Mb/s", mbps)
        if w > 0 { s += " · \(w)x\(h)" }
        s += " · " + c
        return s
    }
}

/**
 * The newest decoded frame, handed from the decoder to a worker (stream_threaded): put() never waits;
 * a frame the worker hasn't taken yet is replaced by the next one (dropped).
 */
final class LatestFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private var scheduled = false
    private let queue: DispatchQueue
    private let handle: (CVPixelBuffer) -> Void
    /** frames replaced before the worker took them */
    private(set) var dropped = 0

    init(label: String, handle: @escaping (CVPixelBuffer) -> Void) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        self.handle = handle
    }

    func put(_ buffer: CVPixelBuffer) {
        lock.lock()
        if pending != nil { dropped += 1 }
        pending = buffer
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { queue.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let b = pending else {
                scheduled = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            handle(b)
        }
    }
}
