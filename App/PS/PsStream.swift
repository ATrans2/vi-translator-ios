import CoreVideo
import Foundation
import VitChiaki

/**
 * PS Remote Play from the PS5, for reading only, as the Android app's PsStream: chiaki-ng's session
 * gives the H.264 frames, VideoToolbox decodes them into GPU buffers (H264Decoder). Every frame is
 * decoded at once (so the stream never waits); about 4 a second are drawn into RGBA and read
 * (Reader, FrameConverter).
 *
 * With "Keep translating with the screen off", the game's sound is played on the phone (GameAudio:
 * iOS keeps a playing app running), and while the app is in the background, where iOS keeps the
 * GPU and the hardware decoder from apps, the frames are decoded on the CPU (FFmpeg, in the shim).
 */
final class PsStream {
    enum State { case connecting, streaming, ended, failed }

    /** told on the main thread */
    var onState: ((State, String?) -> Void)?
    /** the PS5 asks for the account's login passcode (main thread) */
    var onLoginPin: ((Bool) -> Void)?
    /** the PS5 can't stream what it shows (true), or can again (false) (main thread) */
    var onCantDisplay: ((Bool) -> Void)?

    private let console: PsConsole
    private let reader: Reader
    private var handle: OpaquePointer?
    private let box: Box
    private let converter = FrameConverter(stretchLevels: true)
    /** the Streaming settings it started with */
    let opts: StreamOpts
    /** the stream line's numbers (nil without Streaming › stream line) */
    let stats: StreamMeter?
    /** (threaded) the decoded frames' way to the preview and the reading */
    private let slot: LatestFrame?

    /** frames decoded (all of them, read or not) */
    var frames: Int { box.decoder.frames }

    /** It ended because the connection to the PS5 was lost (not stopped, refused or ended by the PS5 on purpose). */
    private(set) var lostConnection = false
    /** It ended because the PS5 says Remote Play is in use (by another device, or the session it just lost). */
    private(set) var stillInUse = false
    /** Why the PS5 didn't start Remote Play, when that is how it ended (nil: it started, or it ended otherwise). */
    private(set) var requestFailure: PsRequestFailure?

    /**
     * Chiaki's quit reasons that mean the network lost the PS5 (a Wi-Fi hiccup: no answer in time),
     * as opposed to the PS5 refusing, being in use elsewhere, shutting down, or the user stopping.
     */
    static func lostConnection(_ reason: Int32, _ failure: PsRequestFailure? = nil) -> Bool {
        // (a session request the PS5 refused isn't a lost connection: trying again gets the same answer)
        if reason == 2, let f = failure, f != .noAnswer, f != .noReply { return false }
        // (ChiakiQuitReason's values, chiaki-ng's session.h, in its order: the shim passes only plain
        // ints. 2 SESSION_REQUEST_UNKNOWN, 7 CTRL_UNKNOWN, 8 CTRL_CONNECT_FAILED, 10 STREAM_CONNECTION_UNKNOWN;
        // not 1 STOPPED, 3 refused, 4 in use elsewhere, 5 crashed, 6 version, 9 refused, 11 the PS5
        // disconnected, 12 it shut down, 13 PSN)
        return [2, 7, 8, 10].contains(reason)
    }

    /** Chiaki's words for a quit reason (for the tests: they check the numbers above are chiaki's). */
    static func quitReasonWords(_ reason: Int32) -> String {
        String(cString: vit_ps_quit_reason_string(reason))
    }

    /** What chiaki's threads reach, through its user pointer. */
    private final class Box {
        let decoder: H264Decoder
        weak var stream: PsStream?
        weak var reader: Reader?
        /** the session, for asking for a key frame from chiaki's thread */
        var handle: OpaquePointer?
        var lastIdr: TimeInterval = 0
        /** decode on the CPU (the app is in the background) */
        var cpu = false
        var cpuDecoder: OpaquePointer?
        var audio: GameAudio?
        let opts: StreamOpts
        let stats: StreamMeter?
        /** (lastIdr: from chiaki's thread, and VideoToolbox's with the threaded setting) */
        private let idrLock = NSLock()
        init(_ d: H264Decoder, opts: StreamOpts, stats: StreamMeter?) {
            decoder = d
            self.opts = opts
            self.stats = stats
        }

        /**
         * A frame couldn't be decoded: ask the PS5 for a key frame (at most once a second; a quarter
         * of a second with Streaming › fast recovery).
         */
        func needKeyFrame() {
            let now = ProcessInfo.processInfo.systemUptime
            let gap = opts.fastRecovery ? 0.25 : 1
            idrLock.lock()
            guard now - lastIdr > gap, let h = handle else {
                idrLock.unlock()
                return
            }
            lastIdr = now
            idrLock.unlock()
            vit_ps_session_request_idr(h)
        }

        /** One frame from chiaki (its video thread); [lost]: the frames lost before it. */
        func video(_ buf: UnsafePointer<UInt8>, _ size: Int, _ lost: Int) -> Bool {
            if let stats {
                stats.received(bytes: UInt64(size))
                if lost > 0 { stats.lost(count: UInt64(lost)) }
            }
            // (frames lost: the picture is broken until the next key frame, asked for at once)
            if lost > 0 && opts.fastRecovery { needKeyFrame() }
            if cpu {
                if cpuDecoder == nil {
                    cpuDecoder = vit_sw_decoder_new_codec(opts.h265)
                    // (the CPU decoder starts at a key frame)
                    forgetIdr()
                    needKeyFrame()
                }
                guard let d = cpuDecoder else { return true }
                let t0 = ProcessInfo.processInfo.systemUptime
                if vit_sw_decode(d, buf, size) {
                    if let stats { CpuFrame.count(stats, d, since: t0) }
                    reader?.offer(CpuFrame(decoder: d))
                }
                return true
            }
            let ok = decoder.decode(UnsafeBufferPointer(start: buf, count: size))
            if !ok { needKeyFrame() }
            return ok
        }

        /** the next key frame asked for at once */
        func forgetIdr() {
            idrLock.lock()
            lastIdr = 0
            idrLock.unlock()
        }

        func close() {
            decoder.close()
            if let d = cpuDecoder {
                cpuDecoder = nil
                vit_sw_decoder_free(d)
            }
            audio?.stop()
        }
    }

    init(console: PsConsole, reader: Reader, opts: StreamOpts) {
        self.console = console
        self.reader = reader
        self.opts = opts
        let stats = opts.stats ? StreamMeter.forStream(codec: opts.h265 ? "H.265" : "H.264") : nil
        self.stats = stats
        let converter = self.converter
        // (every frame to the preview, smooth; about 4 a second to the reading)
        let deliver: (CVPixelBuffer) -> Void = { [weak reader] buffer in
            if Prefs.preview { VideoOut.shared.show(buffer) }
            reader?.offer(PixelBufferFrame(buffer: buffer, converter: converter))
        }
        let slot = opts.threaded ? LatestFrame(label: "ps-frames", handle: deliver) : nil
        self.slot = slot
        let decoder: H264Decoder
        if let slot {
            decoder = H264Decoder(hevc: opts.h265) { buffer in slot.put(buffer) }
        } else {
            decoder = H264Decoder(hevc: opts.h265, decoded: deliver)
        }
        decoder.fast = opts.threaded
        decoder.asynchronous = opts.threaded
        decoder.stats = stats
        box = Box(decoder, opts: opts, stats: stats)
        box.stream = self
        box.reader = reader
        let b = box
        decoder.onError = { [weak b] in b?.needKeyFrame() }
    }

    /** Connect: [height] 720 or 1080; [sound]: play the game's sound on the phone (screen off). */
    func start(height: Int, sound: Bool) {
        guard Ps5.available else {
            onState?(.failed, L("PS Remote Play isn't in this build of the app."))
            return
        }
        var h: OpaquePointer?
        let user = Unmanaged.passUnretained(box).toOpaque()
        let err: Int32 = console.registKey.withUnsafeBytes { rk in
            console.rpKey.withUnsafeBytes { mk in
                vit_ps_session_new_ex(&h, console.host, rk.bindMemory(to: UInt8.self).baseAddress, mk.bindMemory(to: UInt8.self).baseAddress,
                                      Int32(height), Int32(opts.fps), opts.h265, Int32(opts.bitrateKbps), { type, value, text, user in
                    guard let user else { return }
                    let box = Unmanaged<PsStream.Box>.fromOpaque(user).takeUnretainedValue()
                    let words = text.map { String(cString: $0) }
                    DispatchQueue.main.async { box.stream?.event(Int(type), Int(value), words) }
                }, { buf, size, lost, _, user in
                    guard let user, let buf else { return false }
                    return Unmanaged<PsStream.Box>.fromOpaque(user).takeUnretainedValue().video(buf, size, Int(lost))
                }, user)
            }
        }
        guard err == 0, let h else {
            onState?(.failed, String(cString: vit_ps_error_string(err)))
            return
        }
        handle = h
        box.handle = h
        if sound {
            let a = GameAudio(volume: Float(Prefs.phoneVolume))
            a.start()
            box.audio = a
            vit_ps_session_set_audio(h) { pcm, frames, channels, rate, user in
                guard let user, let pcm else { return }
                Unmanaged<PsStream.Box>.fromOpaque(user).takeUnretainedValue().audio?.play(pcm, frames: frames, channels: Int(channels), rate: Int(rate))
            }
        }
        onState?(.connecting, nil)
        let r = vit_ps_session_start(h)
        if r != 0 { onState?(.failed, String(cString: vit_ps_error_string(r))) }
    }

    private func event(_ type: Int, _ value: Int, _ text: String?) {
        switch type {
        case Int(VIT_PS_EVENT_CONNECTED):
            onState?(.streaming, nil)
        case Int(VIT_PS_EVENT_LOGIN_PIN):
            onLoginPin?(value != 0)
        case Int(VIT_PS_EVENT_CANT_DISPLAY):
            onCantDisplay?(value != 0)
        case Int(VIT_PS_EVENT_REQUEST_FAILED):
            requestFailure = PsRequestFailure.of(value, code: text)
        case Int(VIT_PS_EVENT_QUIT):
            // (2–6: chiaki's SESSION_REQUEST_* reasons; 3: refused at the port, 4: in use, 5: crashed, 6: version)
            if (2...6).contains(value) {
                requestFailure = requestFailure ?? PsRequestFailure.of(quitReason: value)
            } else {
                requestFailure = nil
            }
            lostConnection = Self.lostConnection(Int32(value), requestFailure)
            stillInUse = value == 4 || requestFailure == .inUse
            let reason = String(cString: vit_ps_quit_reason_string(Int32(value)))
            let detail = requestFailure?.short ?? ((text?.isEmpty == false) ? text! : reason)
            onState?(vit_ps_quit_reason_is_error(Int32(value)) ? .failed : .ended, detail)
        default:
            break
        }
    }

    /** The app left the screen (true) or came back (false): the frames are decoded on the CPU while away. */
    func background(_ away: Bool) {
        box.cpu = away
        refresh()
    }

    /** The game's sound on the phone (screen-off option): whether its player runs, and the sound frames received. Nil without it. */
    var sound: (running: Bool, received: Int)? {
        box.audio.map { ($0.running, $0.received) }
    }

    /** the game's sound's volume, 0 to 1 */
    func setVolume(_ v: Double) {
        box.audio?.volume = Float(v)
    }

    /** Back on screen: a key frame, for the decoder iOS may have dropped while away. */
    func refresh() {
        box.forgetIdr()
        box.needKeyFrame()
    }

    func setLoginPin(_ pin: String) {
        if let h = handle { vit_ps_session_set_login_pin(h, pin) }
    }

    /** Stop (its threads end off the main thread, then it is freed). */
    func stop() {
        guard let h = handle else { return }
        handle = nil
        let box = self.box
        box.stream = nil
        box.handle = nil
        VideoOut.shared.stop()
        DispatchQueue.global(qos: .userInitiated).async {
            vit_ps_session_stop(h)
            vit_ps_session_free(h)
            box.close()
        }
    }

    deinit {
        stop()
    }
}

/**
 * Why the PS5 didn't start Remote Play: chiaki-ng says "Unknown Session Request Error" for most of
 * these; the shim reads which from chiaki's log (VIT_PS_SR_*), with the PS5's code when it gave one.
 */
enum PsRequestFailure: Equatable {
    /** nothing answered (off or in rest mode, another network, a new address), or the port refused */
    case noAnswer
    /** it answered, then didn't reply */
    case noReply
    /** Remote Play is in use on another device (0x80108b10) */
    case inUse
    /** Remote Play crashed on the PS5 (0x80108b15) */
    case crashed
    /** the Remote Play versions don't match (0x80108b11) */
    case version
    /** the PS5 doesn't accept this device's registration any more (0x80108b09) */
    case notRegistered
    /** the PS5 doesn't know the PSN account the device was linked with (0x80108b02) */
    case badAccount
    /** another refusal, with the PS5's code ("" when it gave none) */
    case refused(String)

    static func of(_ value: Int, code: String?) -> PsRequestFailure {
        switch value {
        case Int(VIT_PS_SR_NO_ANSWER): return .noAnswer
        case Int(VIT_PS_SR_NO_REPLY): return .noReply
        case Int(VIT_PS_SR_IN_USE): return .inUse
        case Int(VIT_PS_SR_CRASHED): return .crashed
        case Int(VIT_PS_SR_VERSION): return .version
        case Int(VIT_PS_SR_NOT_REGISTERED): return .notRegistered
        case Int(VIT_PS_SR_BAD_ACCOUNT): return .badAccount
        default: return .refused(code ?? "")
        }
    }

    /** From chiaki's quit reason alone (no log line read): 2 unknown, 3 refused at the port, 4 in use, 5 crashed, 6 version. */
    static func of(quitReason: Int) -> PsRequestFailure {
        switch quitReason {
        case 3: return .noAnswer
        case 4: return .inUse
        case 5: return .crashed
        case 6: return .version
        default: return .refused("")
        }
    }

    /** a short reason, for the status line */
    var short: String {
        switch self {
        case .noAnswer: return L("The PS5 didn't answer")
        case .noReply: return L("The PS5 didn't reply to Remote Play")
        case .inUse: return L("Remote Play is in use on another device")
        case .crashed: return L("Remote Play stopped working on the PS5")
        case .version: return L("The PS5's Remote Play version doesn't match")
        case .notRegistered: return L("The PS5 no longer accepts this device's link")
        case .badAccount: return L("The PS5 doesn't know the PSN account of this link")
        case let .refused(code): return code.isEmpty ? L("The PS5 refused Remote Play") : L("The PS5 refused Remote Play ({code})", ("code", code))
        }
    }

    /** what to do about it */
    func help(name: String, address: String) -> String {
        switch self {
        case .noAnswer:
            return L("{name} didn't answer at {address}. Turn it on or wake it from rest mode, keep it on the same Wi-Fi as this device, then press Start translating again. If its address changed, link it again in Source › PlayStation 5.", ("name", name), ("address", address))
        case .noReply:
            return L("{name} answered but didn't start Remote Play. Wait a few seconds and press Start translating again; if it keeps happening, restart the PS5.", ("name", name))
        case .inUse:
            return L("The PS5 streams to one device at a time. Close PS Remote Play (or another Remote Play app) on your other phones, tablets and PCs, then press Start translating again.")
        case .crashed:
            return L("Restart the PS5 (Power › Restart PS5, not rest mode), then press Start translating again.")
        case .version:
            return L("Update the PS5's system software (Settings › System › System Software) and this app, then press Start translating again.")
        case .notRegistered:
            return L("The link was removed on the PS5, or the PS5 was reset. In Source › PlayStation 5 press Unlink, then link again with a new PIN (PS5: Settings › System › Remote Play › Link Device), using the same PSN account as the user on the PS5.")
        case .badAccount:
            return L("The PSN account this device was linked with has no user on the PS5. Sign in to the PS5 with that account, or Unlink in Source › PlayStation 5 and link again with the PSN account of a user on the PS5.")
        case .refused:
            return L("Check that Remote Play is on (PS5: Settings › System › Remote Play), close Remote Play on your other devices and restart the PS5. If it still fails, Unlink in Source › PlayStation 5 and link again with a new PIN, using the same PSN account as the user on the PS5.")
        }
    }
}
