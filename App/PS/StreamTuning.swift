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

    /** the PS5's frames a second on a phone unless chosen (the core's default; the app asked for 30 before the setting) */
    static let iosFps = 30

    /**
     * The streams' resolutions, config.json's ps5_resolution and xbox_resolution (Setup and Streaming
     * edit them); before the core has them (0), this app's own saved ones: PS5 720p, Xbox 1080p.
     */
    static func ps5Resolution(_ cfg: Cfg) -> Int {
        let v = Int(cfg.num("ps5_resolution"))
        return v == 1080 || v == 720 ? v : Prefs.psResolution
    }

    static func xboxResolution(_ cfg: Cfg) -> Int {
        let v = Int(cfg.num("xbox_resolution"))
        return v == 1080 || v == 720 ? v : Prefs.xboxResolution
    }

    /** (main thread) */
    static func current(_ cfg: Cfg) -> StreamOpts {
        var o = StreamOpts()
        o.stats = cfg.bool("stream_stats")
        o.threaded = cfg.bool("stream_threaded")
        o.readFps = max(0, min(60, Int(cfg.num("stream_read_fps"))))
        o.hardware = cfg.str("stream_decoder", "hardware") != "software"
        o.h265 = cfg.str("stream_codec", "h264") == "h265"
        // (the core's default on a phone is 30, as this app asked for before the setting)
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
 * The stream line (stream_stats): the core's StreamMeter counts on the stream's threads, and its
 * line (streamStatsLine) is the same in every app and language.
 */
extension StreamMeter {
    /** A meter for a stream of [codec] ("H.264", "H.265"), decoded by VideoToolbox. */
    static func forStream(codec: String) -> StreamMeter {
        let m = StreamMeter()
        m.setNames(codec: codec, decoder: "VideoToolbox")
        return m
    }

    /** A picture decoded [seconds] after it went to the decoder. */
    func decoded(seconds: Double, _ buffer: CVPixelBuffer) {
        decoded(micros: UInt64(max(0, seconds * 1_000_000)), width: UInt32(CVPixelBufferGetWidth(buffer)), height: UInt32(CVPixelBufferGetHeight(buffer)))
    }

    /** The line over the preview: the rates since the last one (about once a second). */
    func line() -> String { streamStatsLine(stats: snapshot()) }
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
