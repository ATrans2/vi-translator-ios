import CoreVideo
import Foundation
import VitChiaki
import WebRTC

/** A console's stream as the app drives it (the PS5's PsStream, the Xbox's XboxStream). */
protocol GameStream: AnyObject {
    /** The app left the screen (true) or came back (false): the frames are decoded on the CPU while away. */
    func background(_ away: Bool)
    /** Back on screen: a key frame, for the decoder iOS may have dropped while away. */
    func refresh()
    /** The game's sound on the phone (screen-off option): whether its player runs, and the sound received. Nil without it. */
    var sound: (running: Bool, received: Int)? { get }
    func setVolume(_ v: Double)
    func stop()
}

extension PsStream: GameStream {}

/**
 * Xbox Remote Play, for reading only, without Microsoft's web player (as the Android app's
 * XboxStream): the app asks Xbox's servers for a session with the console chosen in Setup, then
 * receives its picture over WebRTC. No controller: the player's own stays on the console.
 *
 * The steps are those of xbox.com's player (see the open-source XStreaming and Greenlight): start
 * the session, wait for the console, swap the WebRTC offer and answer and the network candidates
 * through the servers, then the data channels' greetings (message, control, input) and a keep-alive.
 * All of it but the peer is the shared core's (`XboxSession` and the channels' messages, as the
 * desktop's player and the Android app have them); the peer is the system's libwebrtc.
 *
 * The picture takes the PS5's path: WebRTC hands each H.264 frame to the app's own decoder
 * (XboxDecoder), which is the PS5's (VideoToolbox into GPU buffers, FrameConverter, the Reader), and,
 * while the app is in the background with the screen-off option, FFmpeg on the CPU (iOS keeps the
 * GPU and the hardware decoder from apps in the background). The sound plays only with that option
 * (XboxAudio), which is what keeps iOS from pausing the app.
 */
final class XboxStream: NSObject, GameStream, @unchecked Sendable {
    enum State { case connecting, streaming, ended, failed }

    /** told on the main thread */
    var onState: ((State, String?) -> Void)?

    private let console: XboxConsole
    private let resolution: Int
    private let video: XboxVideo
    private let audio: XboxAudio
    private let q = DispatchQueue(label: "xbox-stream")
    private let lock = NSLock()
    private var stopped = false
    private var task: Task<Void, Never>?
    /** (under lock) */
    private var session: XboxSession?
    private var factory: RTCPeerConnectionFactory?
    private var pc: RTCPeerConnection?
    private var channels: [String: RTCDataChannel] = [:]
    private var timers: [DispatchSourceTimer] = []
    private var localCandidates: [RTCIceCandidate] = []
    private var gathered = false
    private var greeted = false
    private var cv = 0
    private var inputSeq: UInt32 = 0
    private let started = ProcessInfo.processInfo.systemUptime
    private var framesAtCheck = 0

    /** (on q) the last key frame asked for with Streaming › fast recovery */
    private var lastKeyframe: TimeInterval = 0

    /** frames decoded (all of them, read or not) */
    var frames: Int { video.frames }

    /** the stream line's numbers (nil without Streaming › stream line) */
    var stats: StreamMeter? { video.stats }

    /** (under lock) the connection to the Xbox was lost while streaming (not refused or ended on purpose) */
    private var lost = false
    var lostConnection: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lost
    }

    init(console: XboxConsole, resolution: Int, reader: Reader, sound: Bool, opts: StreamOpts) {
        self.console = console
        self.resolution = resolution
        video = XboxVideo(reader: reader, opts: opts)
        audio = XboxAudio(plays: sound, volume: Float(Prefs.phoneVolume))
        super.init()
        video.firstFrame = { [weak self] in
            DispatchQueue.main.async { self?.onState?(.streaming, nil) }
        }
        if opts.fastRecovery {
            // (lost frames or a refused one: a key frame asked for on the control channel at once, besides WebRTC's own request)
            video.needKeyframe = { [weak self] in
                guard let self else { return }
                self.q.async {
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - self.lastKeyframe > 0.25 else { return }
                    self.lastKeyframe = now
                    self.keyframe()
                }
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /** (main thread) */
    func start() {
        onState?(.connecting, nil)
        audio.prime()
        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await self.connect()
            } catch {
                if !(error is CancellationError) {
                    NSLog("XboxStream: \(error)")
                    self.fail(self.describe(error))
                }
            }
        }
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let session = self.session
        lock.unlock()
        task?.cancel()
        // (closed on Microsoft's side, and a session still getting ready gives up at once)
        if let session { DispatchQueue.global().async { session.stop() } }
        VideoOut.shared.stop()
        q.async { [self] in
            for t in timers { t.cancel() }
            timers = []
            let chans = Array(channels.values)
            channels = [:]
            let (pc, factory, audio, video) = (self.pc, self.factory, self.audio, self.video)
            self.pc = nil
            Task.detached {
                for c in chans { c.close() }
                pc?.close()
                _ = factory
                _ = audio.terminateDevice()
                video.close()
            }
        }
    }

    // ---- GameStream

    func background(_ away: Bool) {
        video.cpu = away
        refresh()
    }

    func refresh() {
        q.async { self.keyframe() }
    }

    var sound: (running: Bool, received: Int)? {
        audio.plays ? (audio.running, audio.received) : nil
    }

    func setVolume(_ v: Double) {
        audio.volume = Float(v)
    }

    // ---- the session

    private func connect() async throws {
        let account = try XboxAuth.account()
        let tz = Int32(TimeZone.current.secondsFromGMT() / 60)
        let s = XboxSession(account: account, consoleId: console.serverId, resolution: UInt32(resolution), tzMinutes: tz)
        lock.lock()
        session = s
        let stoppedAlready = stopped
        lock.unlock()
        // (stop() came first: it had no session to end)
        if stoppedAlready {
            DispatchQueue.global().async { s.stop() }
            throw CancellationError()
        }
        // the session, the console woken if it sleeps, and its sign-in: until it's ready for the peer
        let keepAlive = try await offThread { try s.prepare() }
        try Task.checkCancellation()

        let offer = try await makePeer()
        let answer = try await offThread { try s.exchangeSdp(offer: offer) }
        guard let pc = q.sync(execute: { self.pc }) else { throw CancellationError() }
        try await Self.set(pc, remote: RTCSessionDescription(type: .answer, sdp: answer))
        // (this phone's candidates: all of them, gathered within 5 s)
        let until = Date().addingTimeInterval(5)
        while Date() < until, !q.sync(execute: { gathered }) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let mine = q.sync { localCandidates }.map { XboxCandidate(candidate: $0.sdp, mid: $0.sdpMid ?? "0", mline: UInt16(clamping: $0.sdpMLineIndex)) }
        for t in try await offThread({ try s.exchangeIce(mine: mine) }) {
            pc.add(RTCIceCandidate(sdp: t.candidate, sdpMLineIndex: Int32(t.mline), sdpMid: t.mid)) { error in
                if let error { NSLog("XboxStream: candidate refused: \(t.candidate) (\(error))") }
            }
        }
        try Task.checkCancellation()

        q.async { [self] in
            every(Double(keepAlive), first: Double(keepAlive)) {
                DispatchQueue.global().async {
                    do { try s.keepAlive() } catch { NSLog("XboxStream: keep-alive: \(XboxAuth.say(error))") }
                }
            }
            // no picture within 30 s of connecting: tell the user rather than wait for ever
            q.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, !self.isStopped, self.video.frames == 0 else { return }
                self.fail(L("The Xbox sent no picture. Check that Remote Play works on this network, then try again."))
            }
        }
    }

    private func describe(_ e: Error) -> String {
        guard let x = e as? XboxError else { return e.localizedDescription }
        switch x {
        case .SignedOut:
            // (Microsoft no longer takes the saved sign-in: it's forgotten)
            XboxAuth.signOut()
            return L("Signed out of Microsoft. Sign in again in Source.")
        case .SignInRefused: return L("Microsoft refused the sign-in for Remote Play. Sign in again in Source.")
        case .NotListed: return L("This Xbox isn't on your Microsoft account's list any more. Choose it again in Source.")
        case .NotReady: return L("The Xbox didn't get ready to stream. Check that it's on or asleep (not off), then try again.")
        case let .Refused(kind, detail):
            switch kind {
            case .remoteFeaturesOff: return L("Remote features are off on the Xbox: Settings › Devices & connections › Remote features.")
            case .notRegistered: return L("The Xbox isn't connected to Xbox services. Restart the Xbox (hold its power button for 10 s), then try again.")
            case .streamingStopped: return L("The Xbox's streaming stopped working. Restart the Xbox (hold its power button for 10 s), then try again.")
            case .other: return L("The Xbox refused the stream.") + (detail.map { " (\($0))" } ?? "")
            }
        case .Cancelled: return ""
        case let .Failed(reason): return reason
        }
    }

    // ---- WebRTC

    private static let setUp: Void = { RTCInitializeSSL() }()

    private static let stun = ["stun:worldaz.relay.teams.microsoft.com:3478", "stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"]

    /** The peer, its channels and its offer (set as the local description). */
    private func makePeer() async throws -> String {
        _ = Self.setUp
        let f = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: XboxDecoderFactory(video: video), audioDevice: audio)
        let cfg = RTCConfiguration()
        cfg.iceServers = [RTCIceServer(urlStrings: Self.stun)]
        cfg.sdpSemantics = .unifiedPlan
        cfg.continualGatheringPolicy = .gatherOnce
        guard let p = f.peerConnection(with: cfg, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: self) else {
            throw XboxFailure("WebRTC: no peer connection")
        }
        let videoInit = RTCRtpTransceiverInit()
        videoInit.direction = .recvOnly
        p.addTransceiver(of: .video, init: videoInit)
        // (sendrecv as xbox.com's player, whose chat uses this line; nothing is sent: no microphone track)
        let audioInit = RTCRtpTransceiverInit()
        audioInit.direction = .sendRecv
        p.addTransceiver(of: .audio, init: audioInit)

        q.sync {
            factory = f
            pc = p
            channel(p, "input", "1.0", ordered: true)
            channel(p, "chat", "chatV1", ordered: false)
            channel(p, "control", "controlV1", ordered: false)
            channel(p, "message", "messageV1", ordered: false)
        }
        // (stopped meanwhile: stop() may have closed the peer before it was here)
        if isStopped {
            p.close()
            throw CancellationError()
        }

        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { c in
            p.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { sdp, error in
                if let sdp { c.resume(returning: sdp) } else { c.resume(throwing: error ?? XboxFailure("WebRTC: no offer")) }
            }
        }
        // (the console's sound in stereo, as the web player asks)
        let sdp = xboxStereo(sdp: offer.sdp)
        try await Self.set(p, local: RTCSessionDescription(type: .offer, sdp: sdp))
        return sdp
    }

    private static func set(_ p: RTCPeerConnection, local: RTCSessionDescription? = nil, remote: RTCSessionDescription? = nil) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let done: (Error?) -> Void = { error in
                if let error { c.resume(throwing: XboxFailure("WebRTC: \(error.localizedDescription)")) } else { c.resume() }
            }
            if let local { p.setLocalDescription(local, completionHandler: done) } else if let remote { p.setRemoteDescription(remote, completionHandler: done) }
        }
    }

    /** (on q) */
    private func channel(_ p: RTCPeerConnection, _ label: String, _ proto: String, ordered: Bool) {
        let c = RTCDataChannelConfiguration()
        c.isOrdered = ordered
        c.`protocol` = proto
        guard let dc = p.dataChannel(forLabel: label, configuration: c) else { return }
        dc.delegate = self
        channels[label] = dc
    }

    /** (on q) */
    private func opened(_ label: String) {
        guard !isStopped else { return }
        switch label {
        case "message":
            sendText("message", xboxHandshake(cv: nextCv()))
        case "input":
            // (who this client is: no touch screen)
            sendInput(xboxClientMetadata(seq: nextSeq(), ms: elapsedMs()))
        default:
            break
        }
    }

    /** (on q) The console's messages: after its HandshakeAck, the greetings that start the picture. */
    private func message(_ text: String) {
        guard !isStopped, !greeted, xboxIsHandshakeAck(text: text) else { return }
        greeted = true
        // control: allowed in, and a controller slot (as the web player does; the real controller stays on the console)
        sendText("control", xboxAuthorizationRequest())
        sendText("control", xboxGamepadChanged(index: 0, added: false))
        q.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.sendText("control", xboxGamepadChanged(index: 0, added: true))
        }
        let greetings = xboxGreetings(installId: uuid(), firstCv: UInt32(cv + 1))
        cv += greetings.count
        for m in greetings { sendText("message", m) }
        keyframe()
        // every 10 s: the input channel's sign of life, and a whole picture again if none came
        every(10, first: 2) { [weak self] in
            guard let self, !self.isStopped else { return }
            self.sendInput(xboxMetadata(seq: self.nextSeq(), ms: self.elapsedMs(), epochMs: UInt32(truncatingIfNeeded: Int64(Date().timeIntervalSince1970 * 1000))))
            let n = self.video.frames
            if n == self.framesAtCheck { self.keyframe() }
            self.framesAtCheck = n
        }
    }

    /** (on q) */
    private func keyframe() {
        sendText("control", xboxKeyframeRequest())
    }

    /** (on q) a timer on q */
    private func every(_ seconds: Double, first: Double, _ run: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + first, repeating: seconds)
        t.setEventHandler(handler: run)
        t.resume()
        timers.append(t)
    }

    private func sendText(_ label: String, _ text: String) {
        guard let dc = channels[label], dc.readyState == .open else { return }
        dc.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false))
    }

    private func sendInput(_ b: Data) {
        guard let dc = channels["input"], dc.readyState == .open else { return }
        dc.sendData(RTCDataBuffer(data: b, isBinary: true))
    }

    private func nextCv() -> UInt32 {
        cv += 1
        return UInt32(cv)
    }

    private func nextSeq() -> UInt32 {
        defer { inputSeq &+= 1 }
        return inputSeq
    }

    private func elapsedMs() -> Double { (ProcessInfo.processInfo.systemUptime - started) * 1000 }

    private func uuid() -> String { UUID().uuidString.lowercased() }

    // ---- the end

    private func fail(_ detail: String) {
        guard !isStopped else { return }
        DispatchQueue.main.async { self.onState?(.failed, detail) }
        stop()
    }

    private func end(_ detail: String?) {
        guard !isStopped else { return }
        DispatchQueue.main.async { self.onState?(.ended, detail) }
        stop()
    }
}

extension XboxStream: RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete { q.async { self.gathered = true } }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        q.async { self.localCandidates.append(candidate) }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        switch newState {
        case .failed:
            // (after the picture came: the network lost the Xbox for a moment, the app connects again)
            if video.frames > 0 {
                lock.lock()
                lost = true
                lock.unlock()
            }
            fail(L("Couldn't reach the Xbox over the network (Remote Play needs the router to allow it: UPnP, or the Xbox's ports open)."))
        case .closed:
            end(L("The Xbox ended the stream."))
        default:
            break
        }
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        guard dataChannel.readyState == .open else { return }
        let label = dataChannel.label
        q.async { self.opened(label) }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard dataChannel.label == "message", !buffer.isBinary else { return }
        let text = String(decoding: buffer.data, as: UTF8.self)
        q.async { self.message(text) }
    }
}

// ---- the picture

/** What the stream's decoders share: where frames go, CPU or GPU, and the count. */
final class XboxVideo: @unchecked Sendable {
    weak var reader: Reader?
    let converter = FrameConverter(stretchLevels: true)
    /** decode on the CPU (the app is in the background) */
    var cpu = false
    var firstFrame: (() -> Void)?
    /** the Streaming settings it started with */
    let opts: StreamOpts
    let stats: StreamMeter?
    /** (Streaming › fast recovery) a frame was lost or refused: ask the console for a key frame */
    var needKeyframe: (() -> Void)?
    /** (Streaming › threaded) the decoded frames' way to the preview and the reading */
    private(set) var slot: LatestFrame?
    private let lock = NSLock()
    private var count = 0
    private var decoders: [XboxDecoder] = []

    var frames: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    init(reader: Reader, opts: StreamOpts) {
        self.reader = reader
        self.opts = opts
        stats = opts.stats ? StreamMeter.forStream(codec: "H.264") : nil
        if opts.threaded {
            slot = LatestFrame(label: "xbox-frames") { [weak self] buffer in self?.deliver(buffer) }
        }
    }

    /** A decoded frame to the preview and the reading. */
    func deliver(_ buffer: CVPixelBuffer) {
        if Prefs.preview { VideoOut.shared.show(buffer) }
        reader?.offer(PixelBufferFrame(buffer: buffer, converter: converter))
    }

    func decoded() {
        lock.lock()
        count += 1
        let first = count == 1
        lock.unlock()
        if first { firstFrame?() }
    }

    func add(_ d: XboxDecoder) {
        lock.lock()
        decoders.append(d)
        lock.unlock()
    }

    func close() {
        lock.lock()
        let ds = decoders
        decoders = []
        lock.unlock()
        for d in ds { _ = d.release() }
    }
}

/** WebRTC's video decoders for the Xbox: H.264 only (the console sends nothing else), High and Main first. */
final class XboxDecoderFactory: NSObject, RTCVideoDecoderFactory {
    private let video: XboxVideo

    init(video: XboxVideo) {
        self.video = video
    }

    static func h264(_ profile: String) -> RTCVideoCodecInfo {
        RTCVideoCodecInfo(name: "H264", parameters: ["profile-level-id": profile, "level-asymmetry-allowed": "1", "packetization-mode": "1"])
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        // (High, Main, Constrained Baseline: the order xbox.com's player prefers; the app's decoder takes all)
        [Self.h264("640c1f"), Self.h264("4d001f"), Self.h264("42e01f")]
    }

    func createDecoder(_ info: RTCVideoCodecInfo) -> RTCVideoDecoder? {
        guard info.name.caseInsensitiveCompare("H264") == .orderedSame else { return nil }
        let d = XboxDecoder(video: video)
        video.add(d)
        return d
    }
}

/**
 * One H.264 decoder, given each frame by WebRTC (Annex B, as chiaki-ng gives the PS5's): the PS5's
 * H264Decoder on screen, FFmpeg (the shim's) on the CPU while away. A frame that can't be decoded is
 * reported to WebRTC, which then asks the console for a key frame.
 */
final class XboxDecoder: NSObject, RTCVideoDecoder, @unchecked Sendable {
    private let video: XboxVideo
    private var gpu: H264Decoder?
    private var cpuDecoder: OpaquePointer?
    private var callback: RTCVideoDecoderCallback?
    private var rtp: UInt32 = 0
    private var renderMs: Int64 = 0
    private let lock = NSLock()

    init(video: XboxVideo) {
        self.video = video
    }

    func setCallback(_ callback: @escaping RTCVideoDecoderCallback) {
        self.callback = callback
    }

    func startDecode(withNumberOfCores numberOfCores: Int32) -> Int {
        lock.lock()
        defer { lock.unlock() }
        makeGpu()
        return 0
    }

    /** (with the lock) */
    private func makeGpu() {
        guard gpu == nil else { return }
        let video = self.video
        let g = H264Decoder { [weak self] buffer in
            if let slot = video.slot {
                slot.put(buffer)
            } else {
                video.deliver(buffer)
            }
            video.decoded()
            // (to WebRTC too, as its own decoder would: nothing draws it)
            guard let self, let cb = self.callback else { return }
            let f = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: self.renderMs * 1_000_000)
            f.timeStamp = Int32(bitPattern: self.rtp)
            cb(f)
        }
        // (threaded: no copies of the frame's bytes; still decoded before decode() returns, for WebRTC's timestamps)
        g.fast = video.opts.threaded
        g.stats = video.stats
        gpu = g
    }

    // (Swift's name for -releaseDecoder)
    @objc(releaseDecoder)
    func release() -> Int {
        lock.lock()
        defer { lock.unlock() }
        gpu?.close()
        gpu = nil
        if let d = cpuDecoder {
            cpuDecoder = nil
            vit_sw_decoder_free(d)
        }
        return 0
    }

    func decode(_ encodedImage: RTCEncodedImage, missingFrames: Bool, codecSpecificInfo info: RTCCodecSpecificInfo?, renderTimeMs: Int64) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let data = encodedImage.buffer
        guard !data.isEmpty else { return 0 }
        rtp = encodedImage.timeStamp
        renderMs = renderTimeMs
        if let stats = video.stats {
            stats.received(bytes: UInt64(data.count))
            if missingFrames { stats.lost(count: 1) }
        }
        if missingFrames { video.needKeyframe?() }
        let ok: Bool = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let p = raw.bindMemory(to: UInt8.self)
            guard let base = p.baseAddress else { return true }
            if video.cpu {
                if cpuDecoder == nil { cpuDecoder = vit_sw_decoder_new() }
                guard let d = cpuDecoder else { return true }
                let t0 = ProcessInfo.processInfo.systemUptime
                if vit_sw_decode(d, base, p.count) {
                    if let stats = video.stats { CpuFrame.count(stats, d, since: t0) }
                    video.reader?.offer(CpuFrame(decoder: d))
                    video.decoded()
                    return true
                }
                // (no picture yet: the CPU decoder starts at a key frame)
                return false
            }
            makeGpu()
            return gpu?.decode(p) ?? false
        }
        if !ok { video.needKeyframe?() }
        // (WEBRTC_VIDEO_CODEC_OK, WEBRTC_VIDEO_CODEC_ERROR: WebRTC then asks for a key frame)
        return ok ? 0 : -1
    }

    func implementationName() -> String { "VideoToolbox/FFmpeg (VI Translator)" }
}
