import Foundation
import SwiftUI
import UIKit

/** What is happening (the Android app's Live). */
enum LiveState: Equatable {
    case idle, starting, connecting, reading, ended, failed

    var running: Bool { self == .starting || self == .connecting || self == .reading }
}

/** The live picture and its numbers, apart from the rest (it changes a few times a second). */
final class PictureFeed: ObservableObject {
    @Published var image: UIImage?
    /** the console's video is on screen (VideoOut, every decoded frame), under the preview */
    @Published var video = false
    @Published var stats = ""
    /** the game's sound on the phone (screen-off option), for the Play tab */
    @Published var sound = ""
    /** the console stream's numbers over the picture (Streaming › stream line) */
    @Published var streamLine = ""
}

/**
 * The app's state, for every screen, and translating itself (the Android app's App, Live and
 * TranslateService): the core, the settings, the console's stream, the reader, the TVs.
 *
 * iOS pauses an app soon after it leaves the screen, and the PS5's stream with it: while
 * translating, the phone stays on VI Translator (the screen doesn't lock), and when it comes back
 * from the background translating starts again by itself.
 */
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let core: CoreHost?
    let coreError: String?
    let cfg: Cfg
    let picture = PictureFeed()

    @Published var loaded = false
    /** bumped when the settings change (the screens read them from cfg) */
    @Published var rev = 0
    /** the screen shown: one of the bottom bar's, or one of More's (with a way back to More) */
    @Published var tab: String
    @Published var state: LiveState = .idle
    @Published var detail: String?
    @Published var coreStatus: String?
    @Published var lines: [RecentLine] = []
    @Published var savedLabel = ""
    /** the PS5 asks for the account's passcode (true: the last one was wrong) */
    @Published var askPin: Bool?
    /** the PS5 says it can't stream what it shows now (a screen or game that blocks Remote Play) */
    @Published var psCantDisplay = false
    /** what to do about the last failure (why the PS5 refused Remote Play), under "No picture yet" */
    @Published var failHelp: String?
    /** the PS5 didn't answer: it is being woken and looked for on the network before Start is tried again */
    @Published var psWaking = false
    /** the Xbox's stream paused while the console shows Home (so the game keeps HDR and Atmos on the TV) */
    @Published var xboxHome = false
    /** the Xbox player, open to play and translate, or only to sign in (Setup) */
    @Published var xbox: XboxMode?
    /** the TVs connected to this phone (Show on): while there are any, the screens say to keep the app open */
    @Published var tvCount = 0
    /** back from the background, where the TVs lost the translations: Play says why, until dismissed */
    @Published var tvLost = false
    /** connected TVs showing this phone's page now (asked every few seconds): the phone stays awake meanwhile */
    private var tvsOnline = 0
    @Published var dark = Prefs.dark
    @Published var uiLang = "en"
    @Published var source: Source?

    /**
     * (xbox: Microsoft's web player; xboxStream: the app's own Xbox Remote Play client; demo: a
     * picture drawn by the app, for the simulator and CI: -vitDemoText)
     */
    enum Source { case ps5, xbox, xboxStream, capture, demo }
    enum XboxMode: Identifiable {
        case play, setup
        var id: Int { self == .play ? 0 : 1 }
    }

    private(set) var reader: Reader?
    private var stream: PsStream?
    private var xstream: XboxStream?
    /** asks the Xbox which app is in front while translating from it (the shared core decides) */
    private var homeWatch: XboxHomeWatch?
    private var xboxFocus: String?
    /** the console's stream running now (the PS5's or the Xbox's) */
    private var live: GameStream? { stream ?? xstream }
    /** the source started again on return from the background */
    private var resumeSource: Source = .ps5
    private var card: CaptureCard?
    private var resumeOnActive = false
    private var tick: Timer?
    private var savedClear: DispatchWorkItem?
    private var linesPending = false
    let io = DispatchQueue(label: "app-io", qos: .userInitiated, attributes: .concurrent)

    private init() {
        CoreHost.device = UIDevice.current.name
        Gpu.watch()
        var err: String?
        var c: CoreHost?
        do {
            c = try CoreHost(recognizer: VisionRecognizer())
            // the free local translator ("local"): Apple's on-device translation
            setDeviceTranslator(translator: AppleTranslator())
        } catch {
            err = "\(error)"
            NSLog("the core didn't start: \(error)")
        }
        core = c
        coreError = err
        cfg = Cfg(core: c)
        // (-vitTab picks a screen, -vitMode play is Home: CI's screenshots)
        let asked = UserDefaults.standard.string(forKey: "vitTab") ?? (UserDefaults.standard.string(forKey: "vitMode") == "play" ? "home" : nil)
        tab = AppModel.screens.contains(asked ?? "") ? asked! : (AppModel.screens.contains(Prefs.lastScreen) ? Prefs.lastScreen : "home")
        // (the core's fonts and words, before the first screen)
        Fonts.register()
        I18n.load(Prefs.uiLanguage.isEmpty ? "en" : Prefs.uiLanguage)
        uiLang = I18n.code
        cfg.changed = { [weak self] in self?.rev += 1 }
        cfg.saved = { [weak self] ok in self?.showSaved(ok) }
        let feed = picture
        // (the PS5's, the Xbox stream's and the capture card's video: VideoOut, every frame, while the preview is on)
        VideoOut.shared.onLive = { on in feed.video = on }
        c?.linesChanged = { [weak self] in
            DispatchQueue.main.async { self?.refreshLines() }
        }
        c?.statusChanged = { [weak self] msg in
            DispatchQueue.main.async { self?.coreStatus = msg.isEmpty ? nil : msg }
        }
        load()
    }

    /** The settings come from the core (its files): a moment off the main thread, then the screen. */
    private func load() {
        let cfg = self.cfg
        let core = self.core
        io.async {
            // (the streams' resolutions were this app's own settings: the core takes them in, once)
            do {
                try core?.engine.adoptStreamResolutions(ps5: UInt32(clamping: Prefs.savedPsResolution ?? 0), xbox: UInt32(clamping: Prefs.savedXboxResolution ?? 0))
            } catch {
                NSLog("the stream resolutions weren't taken in: \(error)")
            }
            let json = cfg.loadBlocking()
            // The TV page is served while the app runs (as the PC app does while open): a connected
            // TV finds the phone at once, and shows the translations when translating starts.
            do { try core?.startServer() } catch { NSLog("the TV page couldn't start: \(error)") }
            DispatchQueue.main.async { [self] in
                cfg.set(json)
                // the interface language and the theme are the desktop's settings; the phone's language picks the first
                var lang = cfg.str("ui_lang")
                if lang.isEmpty {
                    lang = I18n.fromLocale(Locale.current)
                    cfg.put("ui_lang", lang)
                }
                apply(lang: lang)
                dark = cfg.str("theme", "dark") != "light"
                Prefs.dark = dark
                loaded = true
                refreshLines()
                refreshTvs()
                debugOptions()
                tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.everySecond() }
                }
            }
        }
    }

    func apply(lang: String) {
        I18n.load(lang)
        Prefs.uiLanguage = I18n.code
        uiLang = I18n.code
    }

    func setLanguage(_ code: String) {
        cfg.put("ui_lang", code, now: true)
        apply(lang: code)
        rev += 1
    }

    func toggleTheme() {
        dark.toggle()
        Prefs.dark = dark
        cfg.put("theme", dark ? "dark" : "light", now: true)
    }

    /** More's screens, with their names */
    static let moreScreens: [(String, String)] = [("profile", "Game profile"), ("areas", "Read areas"), ("pages", "Game pages"), ("snapshot", "Snapshot")]
    static let screens: Set<String> = Set(["home", "translator", "source", "show", "more"] + moreScreens.map { $0.0 })

    /** to a screen: home, translator, source, show, more, or More's profile, areas, pages, snapshot */
    func go(_ t: String) {
        tab = AppModel.screens.contains(t) ? t : "home"
        Prefs.lastScreen = tab
    }

    func setDark(_ on: Bool) {
        if on != dark { toggleTheme() }
    }

    /** the status's colour (Home's pill) */
    var statusColor: Color {
        switch state {
        case .idle, .ended: return Kit(dark: dark).muted
        case .starting, .connecting: return Kit(dark: dark).warn
        case .reading: return Kit(dark: dark).ok
        case .failed: return Kit(dark: dark).err
        }
    }

    private func showSaved(_ ok: Bool) {
        savedLabel = ok ? L("Saved ✓") : L("Save failed")
        savedClear?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.savedLabel = "" }
        savedClear = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    private func refreshLines() {
        guard let core, !linesPending else { return }
        linesPending = true
        io.async {
            let l = core.lines(max: 40)
            DispatchQueue.main.async { [self] in
                linesPending = false
                lines = l
            }
        }
    }

    /**
     * Which TVs show this phone's page now. While one does, the phone doesn't lock by itself: locked,
     * iOS pauses the app and the TV loses it (about a minute after the last touch, at iOS's
     * default Auto-Lock), though nothing is being translated yet.
     */
    private func watchTvs() {
        guard let core else { return }
        io.async {
            let tvs = core.pairedTvs()
            let online = tvs.filter { $0.online }.count
            DispatchQueue.main.async { [self] in
                if tvCount != tvs.count { tvCount = tvs.count }
                if tvsOnline != online {
                    tvsOnline = online
                    keepAwake()
                }
            }
        }
    }

    /** (the phone stays on the app while translating, with the Xbox's player open, or while a TV shows its page: iOS pauses apps that leave the screen) */
    private func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = state.running || xbox == .play || tvsOnline > 0
    }

    /** How many TVs are connected (tvCount). */
    func refreshTvs() {
        guard let core else { return }
        io.async {
            let n = core.pairedTvs().count
            DispatchQueue.main.async { [self] in tvCount = n }
        }
    }

    /**
     * Back on the screen: the TV page must answer again. iOS suspends an app soon after it leaves
     * the screen (unless it plays sound: the PS5's screen-off option), the TV page with it, and may
     * take back its listening socket: then it is started again. With TVs connected, Play says why
     * they lost the translations ([lost]: translating was paused while away).
     */
    private func checkTvPage(lost: Bool) {
        guard let core else { return }
        io.async {
            let answers = core.serverAnswers()
            if !answers {
                NSLog("the TV page didn't answer after the background: started again")
                core.restartServer()
            }
            let n = core.pairedTvs().count
            DispatchQueue.main.async { [self] in
                tvCount = n
                if n > 0 && (lost || !answers) { tvLost = true }
            }
        }
    }

    private var ticks = 0

    private func everySecond() {
        ticks += 1
        if ticks % 3 == 0 { watchTvs() }
        if let r = reader, state == .reading {
            picture.stats = L("{n} read · {ms} ms", ("n", r.read), ("ms", r.lastMs))
        } else if !picture.stats.isEmpty {
            picture.stats = ""
        }
        // Streaming › stream line: what the console's stream does, once a second
        let line = state == .reading ? (stream?.stats ?? xstream?.stats)?.line() ?? "" : ""
        if picture.streamLine != line { picture.streamLine = line }
        let s: String
        if let snd = live?.sound, state == .reading {
            s = !snd.running ? L("Game sound on the phone: not playing (iOS refused it)")
                : snd.received > 0 ? L("Game sound on the phone: playing")
                : xstream != nil ? L("Game sound on the phone: no sound from the Xbox yet") : L("Game sound on the phone: no sound from the PS5 yet")
        } else {
            s = ""
        }
        if picture.sound != s { picture.sound = s }
    }

    // ---- the status line (the header's pill)

    var statusText: String {
        switch state {
        case .idle: return coreStatus ?? (core == nil ? L("Stopped: {reason}", ("reason", coreError ?? "")) : L("Ready"))
        case .starting: return L("Starting…")
        case .connecting:
            if psWaking { return L("Waking {name}…", ("name", Ps5.saved?.name ?? "PS5")) }
            return source == .xboxStream || (source == nil && Prefs.console == "xbox") ? L("Connecting to the Xbox…") : L("Connecting to the PS5…")
        case .reading:
            if psCantDisplay { return L("The PS5 is showing something Remote Play can't stream") }
            if xboxHome { return L("Paused while the Xbox shows Home (so the game keeps HDR and Atmos)") }
            return coreStatus ?? L("Translating")
        case .ended: return L("Stopped") + (detail.map { " (\($0))" } ?? "")
        case .failed: return L("Stopped: {reason}", ("reason", detail ?? ""))
        }
    }

    private func set(_ s: LiveState, _ d: String?) {
        state = s
        detail = d
        if s != .failed { failHelp = nil }
        keepAwake()
    }

    // ---- translating

    /** Start translating from the console chosen in Source (the Xbox: the app's own stream, or Microsoft's player opens). */
    func start() {
        reconnect.reset()
        cancelWake()
        psWakeTried = false
        switch Prefs.console {
        case "ps5": begin(.ps5)
        case "xbox":
            if Prefs.xboxWebPlayer { xbox = .play } else { begin(.xboxStream) }
        case "capture": begin(.capture)
        default: go("source")
        }
    }

    func stop() {
        resumeOnActive = false
        retriesLeft = 0
        cancelWake()
        reconnect.reset()
        end(.idle, nil)
        if xbox == .play { xbox = nil }
    }

    /** The Xbox player opened to play: translating starts with it. */
    func xboxOpened() {
        begin(.xbox)
    }

    func xboxClosed() {
        if source == .xbox { end(.idle, nil) }
    }

    private func begin(_ s: Source) {
        guard !state.running || source != s else { return }
        end(.idle, nil)
        guard let core else {
            set(.failed, coreError)
            return
        }
        source = s
        set(.starting, nil)
        let cfg = self.cfg
        cfg.flush()
        io.async {
            do {
                // the language and the game: the settings' (the desktop's target_lang, and the game of the profile in use)
                let c = Cfg.parse(core.configJson())
                let all = ((c["builtins"] as? [NSDictionary]) ?? []) + ((c["profiles"] as? [NSDictionary]) ?? [])
                var game = all.first { Cfg.s($0, "id") == Cfg.s(c, "profile") }.map { Cfg.s($0, "game") } ?? ""
                if game.isEmpty { game = "gta6" }
                let lang = Cfg.s(c, "target_lang").isEmpty ? "ar" : Cfg.s(c, "target_lang")
                try core.prepare(game: game, language: lang)
                try core.startServer()
            } catch {
                DispatchQueue.main.async { [self] in
                    if source == s { set(.failed, error.localizedDescription) }
                }
                return
            }
            DispatchQueue.main.async { [self] in
                guard source == s, state == .starting else { return }
                let r = Reader(core: core)
                reader = r
                wirePreview()
                switch s {
                case .ps5: startPs(r)
                case .xbox: set(.reading, nil)
                case .xboxStream: startXbox(r)
                case .capture: startCapture(r)
                case .demo: startDemo(r)
                }
            }
        }
    }

    private func startPs(_ r: Reader) {
        guard Ps5.available, let console = Ps5.saved else {
            set(.failed, Ps5.available ? L("Not linked to a PS5 yet.") : L("PS Remote Play isn't in this build of the app."))
            return
        }
        let opts = StreamOpts.current(cfg)
        r.maxFps = opts.readFps
        let st = PsStream(console: console, reader: r, opts: opts)
        VideoOut.shared.meter = st.stats
        st.onState = { [weak self] s, d in
            guard let self, self.stream === st else { return }
            switch s {
            case .connecting: self.set(.connecting, nil)
            case .streaming:
                self.retriesLeft = 0
                self.reconnect.streaming(at: ProcessInfo.processInfo.systemUptime)
                self.set(.reading, nil)
            case .ended, .failed:
                if self.away {
                    // (ended while away: started again on return)
                    self.resumeOnActive = true
                    self.end(.ended, L("iOS paused the app in the background"))
                } else if self.justBack {
                    // (just back: the stream iOS cut while away ends now; connected again, the PS5 may still
                    // hold that session for a moment)
                    NSLog("the PS5's stream ended just after coming back (%@): connecting again", d ?? "")
                    self.retriesLeft = 4
                    self.backAt = nil
                    self.end(.connecting, nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self, self.state == .connecting, self.source == nil else { return }
                        self.begin(.ps5)
                    }
                } else if self.retriesLeft > 0 {
                    // (just back: the PS5 may still hold the last session; again in a moment)
                    self.retriesLeft -= 1
                    self.end(.connecting, nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self, self.state == .connecting, self.source == nil else { return }
                        self.begin(.ps5)
                    }
                } else if self.reconnect.shouldRetry(dropped: st.lostConnection || (self.reconnect.used > 0 && st.stillInUse),
                                                         wasStreaming: self.state == .reading, at: ProcessInfo.processInfo.systemUptime) {
                    // (reconnecting, the PS5 may still hold the session it lost for a moment: "in use" is tried again too)
                    NSLog("the PS5's stream dropped (%@): connecting again (%ld)", d ?? "", self.reconnect.used)
                    self.reconnectSoon(.ps5)
                } else if st.requestFailure == .noAnswer, !self.psWakeTried {
                    // (in rest mode, or the router gave it a new address: woken, found, tried once more)
                    self.psWakeTried = true
                    NSLog("the PS5 didn't answer at %@: waking it and looking for it", console.host)
                    self.end(.connecting, nil)
                    self.wakeAndRetry(console)
                } else {
                    self.end(s == .failed ? .failed : .ended, d)
                    if s == .failed, let f = st.requestFailure {
                        self.failHelp = f.help(name: console.name, address: console.host)
                    }
                }
            }
        }
        st.onLoginPin = { [weak self] incorrect in self?.askPin = incorrect }
        st.onCantDisplay = { [weak self] cant in
            guard let self, self.stream === st else { return }
            self.psCantDisplay = cant
        }
        stream = st
        st.start(height: StreamOpts.ps5Resolution(cfg), sound: Prefs.screenOff)
    }

    /**
     * The Xbox, with the app's own Remote Play client (XboxStream): the console chosen in Setup, with
     * the Microsoft sign-in kept there. Its sound plays on the phone only with the screen-off option.
     */
    private func startXbox(_ r: Reader) {
        guard XboxAuth.signedIn, let console = XboxConsole.saved else {
            set(.failed, L("Sign in to Microsoft and choose your Xbox in Source first."))
            return
        }
        startXboxStream(console, r)
        watchHome(console, r)
    }

    private func startXboxStream(_ console: XboxConsole, _ r: Reader) {
        let opts = StreamOpts.current(cfg)
        r.maxFps = opts.readFps
        let st = XboxStream(console: console, resolution: StreamOpts.xboxResolution(cfg), reader: r, sound: Prefs.screenOff, opts: opts)
        VideoOut.shared.meter = st.stats
        st.onState = { [weak self] s, d in
            guard let self, self.xstream === st else { return }
            switch s {
            case .connecting: self.set(.connecting, nil)
            case .streaming:
                self.reconnect.streaming(at: ProcessInfo.processInfo.systemUptime)
                self.set(.reading, nil)
            case .ended, .failed:
                if self.away {
                    // (ended while away: started again on return)
                    self.resumeOnActive = true
                    self.end(.ended, L("iOS paused the app in the background"))
                } else if self.justBack {
                    NSLog("the Xbox's stream ended just after coming back (%@): connecting again", d ?? "")
                    self.backAt = nil
                    self.reconnectSoon(.xboxStream)
                } else if self.reconnect.shouldRetry(dropped: st.lostConnection, wasStreaming: self.state == .reading, at: ProcessInfo.processInfo.systemUptime) {
                    NSLog("the Xbox's stream dropped (%@): connecting again (%ld)", d ?? "", self.reconnect.used)
                    self.reconnectSoon(.xboxStream)
                } else {
                    self.end(s == .failed ? .failed : .ended, d)
                }
            }
        }
        xstream = st
        st.start()
    }

    /** Waking the PS5 was tried for this Start (once: a PS5 still not answering then gets the message). */
    private var psWakeTried = false
    private var psSearch: PsDiscovery?
    private var wakeId = 0

    /**
     * The PS5 didn't answer: it may be in rest mode, or the router may have given it another address
     * (the app kept the one it was linked at). It is woken, and looked for on the network by its MAC
     * address; once it shows as on, a new address is kept and Start is tried again (after 25 s at
     * most, at the address it has).
     */
    private func wakeAndRetry(_ console: PsConsole) {
        cancelWake()
        wakeId += 1
        let id = wakeId
        psWaking = true
        Ps5.wakeup(console)
        var wokeAt: Set<String> = [console.host]
        func go(_ found: PsHost?) {
            guard wakeId == id, psWaking else { return }
            cancelWake()
            if let found, var c = Ps5.saved, c.host != found.addr, Ps5.validAddress(found.addr) {
                NSLog("the PS5 is at %@ now (linked at %@)", found.addr, c.host)
                c.host = found.addr
                Ps5.saved = c
                rev += 1
            }
            guard state == .connecting, source == nil else { return }
            begin(.ps5)
        }
        psSearch = PsDiscovery { hosts in
            guard let h = hosts.first(where: { $0.isConsole(console) }) else { return }
            if !wokeAt.contains(h.addr) {
                wokeAt.insert(h.addr)
                var c = console
                c.host = h.addr
                Ps5.wakeup(c)
            }
            // (on: Remote Play takes a moment more to listen after rest mode)
            if !h.standby {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { go(h) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { go(nil) }
    }

    private func cancelWake() {
        psSearch?.stop()
        psSearch = nil
        psWaking = false
    }

    /** The stream dropped by itself: "Connecting…" while it connects again in a moment (unless stopped meanwhile). */
    private func reconnectSoon(_ s: Source) {
        end(.connecting, nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + Reconnect.delay) { [weak self] in
            guard let self, self.state == .connecting, self.source == nil else { return }
            self.begin(s)
        }
    }

    /**
     * A game that starts or comes back from the Xbox's Home while Remote Play is connected plays
     * without HDR and Dolby Atmos, on the TV too. So the console is asked which app is in front: on
     * Home the stream ends (the translation stays on, paused), and it starts again a few seconds after
     * a game is back (the shared core's XboxHomeWatch decides).
     */
    private func watchHome(_ console: XboxConsole, _ r: Reader) {
        guard let w = try? XboxHomeWatch(account: XboxAuth.account(), consoleId: console.serverId) else { return }
        homeWatch = w
        let q = DispatchQueue(label: "xbox-home")
        func next(after ms: UInt32) {
            q.asyncAfter(deadline: .now() + .milliseconds(Int(ms))) {
                let c = w.check()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.homeWatch === w, self.source == .xboxStream, let reader = self.reader, reader === r else { return }
                    if c.focus != self.xboxFocus {
                        self.xboxFocus = c.focus
                        NSLog("Xbox in front: %@", c.focus ?? "?")
                    }
                    switch c.action {
                    case .pause:
                        self.xstream?.stop()
                        self.xstream = nil
                        self.xboxHome = true
                        if self.state != .reading { self.set(.reading, nil) }
                    case .resume:
                        if self.xstream == nil {
                            self.xboxHome = false
                            self.startXboxStream(console, r)
                        }
                    case .keep:
                        break
                    }
                    next(after: c.nextMs)
                }
            }
        }
        next(after: 0)
    }

    /** The capture card (an iPad with USB-C): read as soon as it gives frames. */
    private func startCapture(_ r: Reader) {
        let c = CaptureCard(reader: r)
        c.onState = { [weak self] s, d in
            guard let self, self.card === c else { return }
            switch s {
            case .reading: self.set(.reading, nil)
            case .ended: self.end(.ended, d)
            case .failed: self.end(.failed, d)
            }
        }
        card = c
        c.start()
    }

    func setPhoneVolume(_ v: Double) {
        Prefs.phoneVolume = v
        live?.setVolume(v)
    }

    func pin(_ p: String) {
        stream?.setLoginPin(p)
        askPin = nil
    }

    private var demo: Timer?

    /** A game-like picture with [text] as a subtitle, offered as the console's would be (CI). */
    private func startDemo(_ r: Reader) {
        set(.reading, nil)
        let text = UserDefaults.standard.string(forKey: "vitDemoText") ?? "Where were you last night?"
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 720), format: fmt).image { ctx in
            UIColor(red: 0.16, green: 0.2, blue: 0.27, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
            UIColor(red: 0.45, green: 0.35, blue: 0.3, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 430, width: 1280, height: 290))
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let font = UIFont.systemFont(ofSize: 34, weight: .semibold)
            let outline: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .strokeColor: UIColor.black, .strokeWidth: 8]
            let fill: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .foregroundColor: UIColor.white]
            let r = CGRect(x: 140, y: 610, width: 1000, height: 50)
            (text as NSString).draw(in: r, withAttributes: outline)
            (text as NSString).draw(in: r, withAttributes: fill)
        }
        guard let cg = img.cgImage else { return }
        var n = 0
        let core = self.core
        demo = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            r.offer(ImageFrame(image: cg))
            n += 1
            // (for CI: what the core made of it, every 5 s)
            if n % 20 == 0, let core {
                self?.io.async {
                    NSLog("VIT-CI read=%d memory=%@ perf=%@ status=%@", r.read, core.engine.memoryStatsJson(), core.engine.perfJson(), self?.coreStatus ?? "")
                }
            }
        }
    }

    private func end(_ s: LiveState, _ d: String?) {
        demo?.invalidate()
        demo = nil
        stream?.stop()
        stream = nil
        homeWatch = nil
        xboxFocus = nil
        xboxHome = false
        xstream?.stop()
        xstream = nil
        card?.stop()
        card = nil
        reader?.close()
        reader = nil
        source = nil
        picture.stats = ""
        psCantDisplay = false
        set(s, d)
    }

    /** The preview gets frames while it is switched on. */
    func wirePreview() {
        guard let r = reader else { return }
        // (the PS5's, the Xbox stream's and the capture card's video goes to the screen straight from their frames: VideoOut)
        if Prefs.preview && source != .ps5 && source != .xboxStream && source != .capture {
            let feed = picture
            r.preview = { img in DispatchQueue.main.async { feed.image = img } }
        } else {
            r.preview = nil
        }
    }

    func setPreview(_ on: Bool) {
        Prefs.preview = on
        if !on { VideoOut.shared.stop() }
        wirePreview()
        rev += 1
    }

    // ---- the app on and off the screen

    /**
     * The app left the screen (the notification shade, the lock button, another app). iOS lets it run
     * about 30 s more: the PS5's stream is kept that long, so a short trip away doesn't end it (the
     * picture comes back with the next key frame). Away longer, the stream is stopped cleanly (so the
     * PS5 lets it go) before iOS pauses the app, and it starts again on return.
     */
    func scene(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            // (leaving the screen, with "Keep translating with the screen off": the reading and the decoding go to the
            // CPU now, while the GPU may still finish what it has; GPU work caught by the background never finishes,
            // and the reading waiting on it froze the TV's translation on the last picture)
            if state.running, Prefs.screenOff, let src = source, src == .ps5 || src == .xboxStream, let st = live, !awayPlaying {
                VisionRecognizer.cpuOnly = true
                st.background(true)
                cpuEarly = true
            }
        case .background:
            cfg.flush()
            if leftAt == nil { leftAt = Date() }
            guard state.running, let src = source, src == .ps5 || src == .xboxStream, !away else { return }
            resumeSource = src
            if Prefs.screenOff, let st = live {
                // (the game's sound keeps the app running: the picture is read on the CPU while away.
                // If the sound doesn't play after all, iOS would pause the app: then as without the option)
                awayPlaying = true
                VisionRecognizer.cpuOnly = true
                st.background(true)
                bgTask = UIApplication.shared.beginBackgroundTask(withName: "ps5-sound") { [weak self] in self?.endBackgroundTask() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.awayPlaying else { return }
                    if self.live?.sound?.running == true {
                        self.endBackgroundTask()
                    } else {
                        NSLog("the game's sound isn't playing: the stream stops while away")
                        self.awayPlaying = false
                        VisionRecognizer.cpuOnly = false
                        self.away = true
                        self.awayTooLong()
                    }
                }
                return
            }
            away = true
            reader?.paused = true
            bgTask = UIApplication.shared.beginBackgroundTask(withName: "ps5-stream") { [weak self] in self?.awayTooLong() }
            awayTimer?.invalidate()
            awayTimer = Timer.scheduledTimer(withTimeInterval: Self.awayGrace, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.awayTooLong() }
            }
        case .active:
            // (only the control centre or a notification: back on the GPU)
            if cpuEarly && !awayPlaying {
                VisionRecognizer.cpuOnly = false
                live?.background(false)
            }
            cpuEarly = false
            if let t = leftAt {
                // (what happened while away, before it is reset below: translating paused by iOS, or
                // running without the sound that keeps the app going, for longer than iOS allows)
                leftAt = nil
                let keptOn = awayPlaying && live?.sound?.running == true
                let long = Date().timeIntervalSince(t) > Self.awayGrace
                checkTvPage(lost: resumeOnActive || (state.running && long && !keptOn))
            }
            if awayPlaying {
                awayPlaying = false
                VisionRecognizer.cpuOnly = false
                live?.background(false)
            }
            if away {
                away = false
                awayTimer?.invalidate()
                awayTimer = nil
                endBackgroundTask()
                reader?.paused = false
                // (the decoder may have been dropped by iOS while away: the next key frame makes it again)
                live?.refresh()
                watchReturn()
            }
            if resumeOnActive {
                resumeOnActive = false
                retriesLeft = resumeSource == .ps5 ? 4 : 0
                begin(resumeSource)
            }
        default:
            break
        }
    }

    /** on the CPU since the app started leaving the screen (see scene(.inactive)) */
    private var cpuEarly = false

    /** how long the stream is kept while the app is away (iOS allows about 30 s) */
    static let awayGrace: TimeInterval = 25
    private var away = false
    /** when the app last left the screen (nil: it is on it) */
    private var leftAt: Date?
    /** away with the screen-off option: the stream and the reading go on, on the CPU */
    private var awayPlaying = false
    private var awayTimer: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    /** reconnections left after coming back (the PS5 may still hold the last session for a moment) */
    private var retriesLeft = 0
    /** connecting again when the console's stream drops by itself */
    private var reconnect = Reconnect()

    /** when the app came back to the screen with the stream kept while away (nil: not just now) */
    private var backAt: TimeInterval?
    /** back on the screen in the last 15 seconds: a stream that ends now was cut by iOS while away */
    private var justBack: Bool {
        backAt.map { ProcessInfo.processInfo.systemUptime - $0 < 15 } ?? false
    }

    /**
     * Back on the screen with the console's stream kept while away: iOS may have cut its connection
     * without it ending (no pictures come, the preview and the TV stay still). No new picture within
     * 5 seconds: it is connected again.
     */
    private func watchReturn() {
        guard let src = source, src == .ps5 || src == .xboxStream else { return }
        backAt = ProcessInfo.processInfo.systemUptime
        let frames = { [weak self] in self?.stream?.frames ?? self?.xstream?.frames ?? 0 }
        let before = frames()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.source == src, self.state.running, !self.away else { return }
            if frames() == before {
                NSLog("no picture since coming back: connecting again")
                self.backAt = nil
                self.retriesLeft = src == .ps5 ? 4 : 0
                self.reconnectSoon(src)
            }
        }
    }

    private func awayTooLong() {
        awayTimer?.invalidate()
        awayTimer = nil
        if away && (source == .ps5 || source == .xboxStream) && state.running {
            resumeOnActive = true
            end(.ended, L("iOS paused the app in the background"))
        }
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    // ---- for the simulator and CI (launch arguments): -vitMode, -vitTab, -vitConsole, -vitFakePs5 <address>,
    //      -vitPairTv <address> -vitPairCode <code>, -vitPs5Steps YES
    private func debugOptions() {
        let d = UserDefaults.standard
        if let c = d.string(forKey: "vitConsole") { Prefs.console = c }
        if let host = d.string(forKey: "vitFakePs5") {
            Ps5.saved = PsConsole(host: host, nickname: "fake PS5", mac: Data(count: 6),
                                  registKey: Data("0123abcd".utf8) + Data(count: 8), rpKey: Data(count: 16))
        }
        if let lang = d.string(forKey: "vitUiLang") { setLanguage(lang) }
        if let addr = d.string(forKey: "vitPairTv"), let code = d.string(forKey: "vitPairCode"), let core {
            io.async {
                let r = core.pairTv(address: addr, code: code)
                NSLog("VIT-CI pairTv \(addr): \(r)")
            }
        }
        if d.bool(forKey: "vitStart") { start() }
        if d.string(forKey: "vitDemoText") != nil { begin(.demo) }
    }
}
