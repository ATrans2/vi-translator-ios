import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/**
 * The PS5's H.264 stream decoded by VideoToolbox (the phone's hardware decoder) into CVPixelBuffers
 * on the GPU's memory (IOSurface), in whatever format the decoder writes: the pixels are never read
 * by the CPU from the decoder's own layout (see FrameConverter: the GPU draws them into plain RGBA).
 * With [hevc], the PS5's H.265 stream instead (Streaming › codec): the same, with its VPS, SPS and PPS.
 *
 * chiaki-ng gives each frame as Annex B (start codes; the parameter sets before each key frame);
 * VideoToolbox takes AVCC (each NAL unit after its 4-byte length) with a format made from the SPS
 * and PPS. Not thread-safe: one stream's frames, one at a time (chiaki's video thread).
 */
final class H264Decoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?
    private var decoded: ((CVPixelBuffer) -> Void)
    /** H.265 (HEVC) instead of H.264 */
    let hevc: Bool
    /** Streaming › threaded: the AVCC written straight into the sample's memory (no copies). Off: as before. */
    var fast = false
    /**
     * Streaming › threaded (the PS5): VideoToolbox decodes asynchronously, decode() returns once the
     * frame is handed over. Off: as before (each frame decoded before decode() returns).
     */
    var asynchronous = false
    /** a frame refused after decode() returned (with [asynchronous]): the stream asks for a key frame */
    var onError: (() -> Void)?
    /** the stream line's numbers (Streaming › stream line) */
    var stats: StreamStats?

    /** decoded frames, and frames the decoder refused */
    private(set) var frames = 0
    private(set) var errors = 0

    init(hevc: Bool = false, decoded: @escaping (CVPixelBuffer) -> Void) {
        self.hevc = hevc
        self.decoded = decoded
    }

    deinit {
        close()
    }

    func close() {
        if let s = session {
            VTDecompressionSessionWaitForAsynchronousFrames(s)
            VTDecompressionSessionInvalidate(s)
        }
        session = nil
    }

    private enum Unit { case vps, sps, pps, skip, data }

    /** A NAL unit's kind, from its first byte. */
    private func kind(_ first: UInt8) -> Unit {
        if hevc {
            switch (first >> 1) & 0x3f {
            case 32: return .vps
            case 33: return .sps
            case 34: return .pps
            case 35: return .skip // (access unit delimiter)
            default: return .data
            }
        }
        switch first & 0x1f {
        case 7: return .sps
        case 8: return .pps
        case 9: return .skip // (access unit delimiter)
        default: return .data
        }
    }

    /** New parameter sets: the decoder made again for them. False when it can't be. */
    private func parameterSets(_ newVps: Data?, _ newSps: Data?, _ newPps: Data?) -> Bool {
        guard let s = newSps, let p = newPps, !hevc || newVps != nil else { return true }
        guard s != sps || p != pps || newVps != vps || session == nil else { return true }
        vps = newVps
        sps = s
        pps = p
        return makeSession()
    }

    /** One frame (Annex B). False when it couldn't be decoded (a key frame is then needed). */
    @discardableResult
    func decode(_ annexB: UnsafeBufferPointer<UInt8>) -> Bool {
        if fast { return decodeFast(annexB) }
        let units = H264Decoder.nalUnits(annexB)
        var payload: [Data] = []
        var newVps: Data?, newSps: Data?, newPps: Data?
        for u in units {
            guard let first = u.first else { continue }
            switch kind(first) {
            case .vps: newVps = u
            case .sps: newSps = u
            case .pps: newPps = u
            case .skip: continue
            case .data: payload.append(u)
            }
        }
        guard parameterSets(newVps, newSps, newPps) else { return false }
        guard let session, format != nil, !payload.isEmpty else { return session != nil }

        // AVCC: each unit after its length
        var avcc = Data(capacity: payload.reduce(0) { $0 + $1.count + 4 })
        for u in payload {
            var len = UInt32(u.count).bigEndian
            withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
            avcc.append(u)
        }
        var block: CMBlockBuffer?
        let size = avcc.count
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                    blockBufferOut: &block)
        guard st == noErr, let block else { return false }
        st = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }
        guard st == noErr else { return false }
        return submit(session, block, size)
    }

    /**
     * Streaming › threaded: the units found in place (no copies but the small parameter sets), each
     * written after its length straight into the sample's memory.
     */
    private func decodeFast(_ annexB: UnsafeBufferPointer<UInt8>) -> Bool {
        let ranges = H264Decoder.nalRanges(annexB)
        var payload: [Range<Int>] = []
        var newVps: Data?, newSps: Data?, newPps: Data?
        for r in ranges {
            switch kind(annexB[r.lowerBound]) {
            case .vps: newVps = Data(annexB[r])
            case .sps: newSps = Data(annexB[r])
            case .pps: newPps = Data(annexB[r])
            case .skip: continue
            case .data: payload.append(r)
            }
        }
        guard parameterSets(newVps, newSps, newPps) else { return false }
        guard let session, format != nil, !payload.isEmpty, let src = annexB.baseAddress else { return session != nil }

        let size = payload.reduce(0) { $0 + $1.count + 4 }
        var block: CMBlockBuffer?
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                    blockBufferOut: &block)
        guard st == noErr, let block else { return false }
        var dataOut: UnsafeMutablePointer<CChar>?
        var total = 0
        st = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &dataOut)
        guard st == noErr, let dataOut, total >= size else { return false }
        let dst = UnsafeMutableRawPointer(dataOut)
        var at = 0
        for r in payload {
            var len = UInt32(r.count).bigEndian
            withUnsafeBytes(of: &len) { (b: UnsafeRawBufferPointer) in
                dst.advanced(by: at).copyMemory(from: b.baseAddress!, byteCount: 4)
            }
            at += 4
            dst.advanced(by: at).copyMemory(from: UnsafeRawPointer(src.advanced(by: r.lowerBound)), byteCount: r.count)
            at += r.count
        }
        return submit(session, block, size)
    }

    /** The frame's AVCC to VideoToolbox. */
    private func submit(_ session: VTDecompressionSession, _ block: CMBlockBuffer, _ size: Int) -> Bool {
        guard let format else { return false }
        var sample: CMSampleBuffer?
        var sizes = [size]
        let st = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                           sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                           sampleSizeEntryCount: 1, sampleSizeArray: &sizes, sampleBufferOut: &sample)
        guard st == noErr, let sample else { return false }
        // (synchronous: the frame is decoded before chiaki gives the next one; threaded: asynchronous)
        let later = asynchronous
        let flags: VTDecodeFrameFlags = later ? [._EnableAsynchronousDecompression, ._1xRealTimePlayback] : []
        let stats = self.stats
        let start = ProcessInfo.processInfo.systemUptime
        var flagsOut = VTDecodeInfoFlags()
        var ok = true
        let r = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: flags, infoFlagsOut: &flagsOut) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            if status == noErr, let image {
                self.frames += 1
                stats?.decodedFrame(ms: (ProcessInfo.processInfo.systemUptime - start) * 1000, image)
                self.decoded(image)
            } else {
                ok = false
                self.errors += 1
                stats?.badFrame()
                if later { self.onError?() }
            }
        }
        if r == kVTInvalidSessionErr {
            // (after the app was in the background, the decoder must be made again)
            self.session = nil
            return false
        }
        return r == noErr && ok
    }

    private func makeSession() -> Bool {
        close()
        guard let sps, let pps else { return false }
        var fmt: CMVideoFormatDescription?
        let st: OSStatus
        if hevc {
            guard let vps else { return false }
            st = H264Decoder.withParameterSets([vps, sps, pps]) { sets, sizes in
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 3,
                                                                    parameterSetPointers: sets, parameterSetSizes: sizes,
                                                                    nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
            }
        } else {
            st = sps.withUnsafeBytes { s in
                pps.withUnsafeBytes { p in
                    let sets: [UnsafePointer<UInt8>] = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                    let sizes = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                                                                               parameterSetPointers: sets, parameterSetSizes: sizes,
                                                                               nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
                }
            }
        }
        guard st == noErr, let fmt else {
            NSLog("H264Decoder: bad parameter sets (\(st))")
            return false
        }
        format = fmt
        // the decoder's own YUV, in GPU memory: drawn into RGBA by the GPU (FrameConverter)
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var s: VTDecompressionSession?
        let r = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fmt, decoderSpecification: nil,
                                             imageBufferAttributes: attrs as CFDictionary, outputCallback: nil, decompressionSessionOut: &s)
        guard r == noErr, let s else {
            NSLog("H264Decoder: no decoder (\(r))")
            return false
        }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = s
        let dims = CMVideoFormatDescriptionGetDimensions(fmt)
        NSLog("H264Decoder: \(dims.width)x\(dims.height)\(hevc ? " (HEVC)" : "")")
        return true
    }

    /** The parameter sets, copied where their addresses hold for [body]. */
    private static func withParameterSets<R>(_ sets: [Data], _ body: ([UnsafePointer<UInt8>], [Int]) -> R) -> R {
        let copies: [UnsafeMutablePointer<UInt8>] = sets.map { d in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(d.count, 1))
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { for p in copies { p.deallocate() } }
        return body(copies.map { UnsafePointer($0) }, sets.map { $0.count })
    }

    /** The NAL units of an Annex B buffer (each without its start code). */
    static func nalUnits(_ b: UnsafeBufferPointer<UInt8>) -> [Data] {
        nalRanges(b).map { Data(b[$0]) }
    }

    /** Where the NAL units of an Annex B buffer are (each without its start code). */
    static func nalRanges(_ b: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        let n = b.count
        var i = 0
        var start = -1
        while i + 2 < n {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    // (a 4-byte start code's leading zero belongs to it, not to the unit before)
                    while end > start, b[end - 1] == 0 { end -= 1 }
                    if end > start { out.append(start..<end) }
                }
                i += 3
                start = i
                continue
            }
            i += 1
        }
        if start >= 0, start < n { out.append(start..<n) }
        return out
    }
}
