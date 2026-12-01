import SwiftUI
import WebKit

/**
 * Home, as the Android app's: the picture with the read areas and their translations, what is
 * happening (ready or translating, the picture source, the translator, the read areas), one big
 * Start / Stop (the phone connects to the console), the Overlays and Live translations switches,
 * where the translations show, and the live translations.
 */
struct PlayPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @Environment(\.horizontalSizeClass) var size
    /** lines older than this were cleared from the list (clear) */
    @State private var clearedAt: UInt64 = 0
    @State private var full = false
    /** the live translations full screen */
    @State private var liveFull = false
    @State private var snap: SnapResult?
    @State private var snapError: String?
    /** the connected TVs, for Show on (asked again every few seconds: their online dots) */
    @State private var tvs: [TvInfo] = []
    private let tvTimer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            Group {
                if size == .regular {
                    VStack(spacing: 0) {
                        brand
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 0) {
                                Stage(feed: m.picture, full: $full, snapshot: takeSnapshot).padding(.top, 12)
                                state
                                startCard
                            }
                            .frame(maxWidth: .infinity)
                            VStack(spacing: 0) {
                                switches.padding(.top, 12)
                                outputsCard.padding(.top, 12)
                                live.padding(.top, 12)
                            }
                            .frame(width: 380)
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        brand
                        Stage(feed: m.picture, full: $full, snapshot: takeSnapshot).padding(.top, 12)
                        state
                        startCard
                        switches.padding(.top, 18)
                        outputsCard.padding(.top, 12)
                        live.padding(.top, 12)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            // (the end of the content clear of the floating bar)
            .padding(.bottom, 110)
            .onAppear(perform: listTvs)
            .onReceive(tvTimer) { _ in listTvs() }
        }
        .fullScreenCover(isPresented: $liveFull) {
            LiveFull(clearedAt: clearedAt).environmentObject(m).environment(\.kit, k)
        }
        .fullScreenCover(isPresented: $full) {
            FullPicture(feed: m.picture).environmentObject(m).environment(\.kit, k)
        }
        .sheet(item: $snap) { s in
            SnapView(snap: s).environment(\.kit, k)
        }
        .alert(snapError ?? "", isPresented: Binding(get: { snapError != nil }, set: { if !$0 { snapError = nil } })) {
            Button(L("OK")) { snapError = nil }
        }
    }

    // ---- start / stop (the phone connects to the console; the desktop reads a window)

    // ---- who we are, and the game profile in use (to its screen)

    private var brand: some View {
        HStack(spacing: 12) {
            Image("Logo").resizable().frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 12))
            Text("VI Translator").font(k.font(k.base + 4, .heavy)).foregroundColor(k.text)
            Spacer(minLength: 8)
            Button { m.go("profile") } label: {
                HStack(spacing: 8) {
                    Image(systemName: Icon.profile).font(.system(size: 15, weight: .semibold))
                    Text(m.cfg.activeProfile().map { Cfg.s($0, "name") } ?? L("Game profile")).font(k.font(k.base - 1, .bold)).lineLimit(1)
                }
                .foregroundColor(k.text)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: 170)
                .background(Capsule().fill(k.panel))
                .overlay(Capsule().stroke(k.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Game profile"))
        }
        .padding(.top, 6)
    }

    // ---- what is happening: the state, its title, then the source, the translator and the read areas

    private var state: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(m.statusColor).frame(width: 8, height: 8)
                Text(m.statusText).font(k.font(k.base - 1, .bold)).foregroundColor(m.state == .failed ? k.err : k.text).lineLimit(2)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Capsule().fill(k.panel))
            .overlay(Capsule().stroke(k.line, lineWidth: 1))
            .padding(.top, 18)
            Text(m.state == .reading ? L("Translating") : (m.state.running ? L("Starting…") : L("Ready to translate")))
                .font(k.font(k.base + 15, .heavy)).foregroundColor(k.text)
                .padding(.top, 10).padding(.bottom, 6)
            glance
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var startCard: some View {
        VStack(spacing: 0) {
            let running = m.state.running
            Button {
                if running { m.stop() } else { m.start() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: running ? "stop.fill" : Icon.play).foregroundColor(running ? k.err : .white)
                    Text(running ? L("Stop") : L("Start translating")).font(k.font(k.base + 3, .bold))
                }
                .foregroundColor(running ? k.text : .white)
                .frame(maxWidth: .infinity, minHeight: 62)
                .background(Capsule().fill(running ? AnyShapeStyle(k.panel2) : AnyShapeStyle(Kit.sunset)))
                .overlay(Capsule().stroke(running ? k.muted : .clear, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("start")
            .padding(.top, 14)
            // (with a TV shown on, its own note below says it: the same note twice otherwise)
            if !tvNoteSays {
                Text(startNote).font(k.font(k.base - 2)).foregroundColor(k.muted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if m.tvLost {
                Callout(L("The TV stopped getting translations while VI Translator was in the background.") + " "
                    + L("Keep VI Translator open on this phone while playing: the TV gets the translations from it, and iOS pauses apps in the background."), k.warn)
                    .padding(.top, 8)
                Muted(L("You don't need the PS Remote Play app: VI Translator connects to the PS5 itself (the PS5 streams to one app at a time). On an iPad, Split View keeps another app beside it. With a PS5, “Keep translating with the screen off” (Source) lets it go on in the background."), small: true)
                    .padding(.top, 6)
                KLink(L("OK")) { m.tvLost = false }
            } else if m.tvCount > 0 {
                Muted(L("Keep VI Translator open on this phone while playing: the TV gets the translations from it, and iOS pauses apps in the background."), small: true)
                    .padding(.top, 4)
            }
            SoundLine(feed: m.picture)
        }
    }

    // ---- the quick switches (the desktop header's): over the game, and the live translations

    private var switches: some View {
        HStack(spacing: 12) {
            toggleCard(Icon.show, L("Overlays"), m.cfg.bool("overlays_enabled", true)) { m.cfg.put("overlays_enabled", $0) }
            toggleCard(Icon.translator, L("Live translations"), m.cfg.bool("live_translations", true)) { m.cfg.put("live_translations", $0) }
        }
    }

    private func toggleCard(_ icon: String, _ name: String, _ on: Bool, _ changed: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                IconChip(name: icon, color: k.accentUi, size: 40)
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(get: { on }, set: { changed($0) })).labelsHidden().tint(k.accentUi)
                    .accessibilityLabel(name)
            }
            Text(name).font(k.font(k.base + 1, .heavy)).foregroundColor(k.text).padding(.top, 10).lineLimit(2)
            Text(L(on ? "Turned on" : "Turned off")).font(k.font(k.base - 1.5)).foregroundColor(k.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22).fill(k.panel))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(k.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { changed(!on) }
    }

    /** the TV's note ("Keep VI Translator open on this phone while playing …") is up and says what startNote would */
    private var tvNoteSays: Bool {
        (m.tvLost || m.tvCount > 0) && (Prefs.console == "ps5" || (Prefs.console == "xbox" && !Prefs.xboxWebPlayer))
    }

    private var startNote: String {
        switch Prefs.console {
        case "xbox":
            return Prefs.xboxWebPlayer ? L("Xbox: Microsoft's Remote Play player opens; keep the phone's screen on while playing.")
                : L("Keep VI Translator open on the screen while playing: iOS pauses apps in the background.")
        case "ps5": return L("Keep VI Translator open on the screen while playing: iOS pauses apps in the background.")
        case "capture": return L("Keep VI Translator open on the screen while playing: iPadOS stops the capture card for apps in the background.")
        default: return L("Choose your console in Source first.")
        }
    }

    // ---- what is running, at a glance (the desktop's .glance cards)

    private var glance: some View {
        let console = Prefs.console
        let ps = Ps5.saved
        let source: String
        switch console {
        case "ps5": source = ps.map { "PlayStation 5 · \($0.nickname.isEmpty ? $0.host : $0.nickname)" } ?? L("PlayStation 5 (not linked yet)")
        case "xbox":
            if Prefs.xboxWebPlayer {
                source = "Xbox"
            } else {
                source = XboxConsole.saved.map { "Xbox · \($0.title)" } ?? L("Sign in to Microsoft and choose your Xbox in Source first.")
            }
        case "capture": source = L("Capture card") + (CaptureCard.chosen().map { " · \($0.name)" } ?? "")
        default: source = L("Not chosen yet")
        }
        let sourceNote = console == "ps5" && !Ps5.available ? L("PS Remote Play isn't in this build of the app.") : (m.state == .reading ? L("Reading the game") : "")
        let langCode = m.cfg.str("target_lang", "ar")
        let lang = m.core?.language(langCode)
        let engine = Schema.engineName(m.cfg.str("engine", "local"))
        let names = m.cfg.editableAreas().filter { Cfg.b($0, "enabled", true) }.map { Cfg.s($0, "name") }.joined(separator: ", ")
        return VStack(spacing: 0) {
            glanceLine(Icon.source, L("Picture source"), source + (sourceNote.isEmpty ? "" : " · " + sourceNote)) { m.go("source") }
            glanceLine(Icon.translator, L("Language"), (lang.map { $0.native.isEmpty ? $0.name : $0.native } ?? langCode) + " · " + engine) { m.go("translator") }
            glanceLine(Icon.areas, L("Read areas"), names.isEmpty ? "—" : names) { m.go("areas") }
        }
    }

    // ---- Show on: this phone's overlay and each connected TV, each on or off at once while translating
    // (the desktop's Play "Show on" card; the header's Overlays switch stays over them all)

    private var outputsCard: some View {
        let allOff = !m.cfg.bool("overlays_enabled", true)
        return HStack(alignment: .top, spacing: 12) {
            IconTile(name: Icon.show)
            VStack(alignment: .leading, spacing: 2) {
                LabelText(L("Show on"))
                Check(label: L("Overlays on this phone"), on: m.cfg.bool("device_overlays", true), small: true) {
                    m.cfg.put("device_overlays", $0, now: true)
                }
                ForEach(tvs, id: \.id) { tv in
                    Check(label: "📺 " + tv.name + (tv.online ? "  ●" : ""), on: tv.on, small: true) { on in
                        setTv(tv.id, on)
                    }
                }
                if allOff {
                    Text(L("Overlays are off for everything: turn on Overlays at the top.")).font(k.font(k.base - 2)).foregroundColor(k.warn)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Muted(L("Turn each one on or off at any time, even while translating."), small: true)
                }
            }
            Spacer(minLength: 0)
            Button { m.go("show") } label: {
                Text(L("Change")).font(k.font(k.base - 1, .bold)).foregroundColor(k.accentUi)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 22).fill(k.panel))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(k.line, lineWidth: 1))
    }

    private func listTvs() {
        guard let core = m.core else { return }
        m.io.async {
            let list = core.pairedTvs()
            DispatchQueue.main.async { tvs = list }
        }
    }

    private func setTv(_ id: String, _ on: Bool) {
        tvs = tvs.map { var t = $0; if t.id == id { t.on = on }; return t }
        guard let core = m.core else { return }
        m.io.async { core.setTvOn(id, on) }
    }

    private func glanceLine(_ icon: String, _ key: String, _ value: String, change: @escaping () -> Void) -> some View {
        Button(action: change) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundColor(k.orange).frame(width: 24)
                Text(value).font(k.font(k.base)).foregroundColor(k.text).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Chevron()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(key): \(value)")
    }

    // ---- the live translations: newest first, the English small above its translation

    private var live: some View {
        let rtl = m.core?.language(m.cfg.str("target_lang", "ar"))?.rtl ?? true
        let ls = m.lines.filter { $0.id > clearedAt }.reversed().prefix(30)
        return Box(pad: 14) {
            HStack(spacing: 8) {
                Circle().fill(k.neon).frame(width: 7, height: 7)
                LabelText(L("Live translations"))
                if !m.cfg.bool("live_translations", true) { Badge(L("Paused")) }
                Spacer()
                KLink(L("clear")) { clearedAt = m.lines.last?.id ?? 0 }
                Button { liveFull = true } label: {
                    Image(systemName: Icon.fullscreen).font(.system(size: 15, weight: .semibold)).foregroundColor(k.text)
                        .frame(width: 40, height: 40).background(Circle().fill(k.panel2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Live translations full screen"))
            }
            if ls.isEmpty {
                Muted(L("Translations appear here as the game shows text."), small: true)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 14)
            } else {
                ForEach(Array(ls), id: \.id) { l in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.en).font(k.font(k.base - 1)).foregroundColor(k.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.layoutDirection, .leftToRight)
                        Text(l.text.isEmpty ? "…" : l.text)
                            .font(rtl ? .custom("Tajawal-Bold", fixedSize: k.base + 3) : k.font(k.base + 2.5, .bold))
                            .foregroundColor(k.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                    }
                    .padding(.vertical, 8)
                    Divider().background(k.line)
                }
            }
        }
    }

    private func takeSnapshot() {
        Snaps.take(m) { r in
            switch r {
            case let .success(s): snap = s
            case let .failure(e): snapError = L("Could not translate the picture: {e}", ("e", e.localizedDescription))
            }
        }
    }
}

/**
 * The picture: the game (the reader's preview copy), the read areas, and the translations over it
 * as the TVs draw them (the core's own TV page, loaded from this phone, transparent; touches go
 * through to the picture).
 */
struct Stage: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var feed: PictureFeed
    @Environment(\.kit) var k
    @Binding var full: Bool
    let snapshot: () -> Void
    @State private var overlayUrl: URL?

    var body: some View {
        ZStack(alignment: .topLeading) {
            // (the console's video, every frame, under the areas and the core's TV page)
            if feed.video { VideoSurface().aspectRatio(16 / 9, contentMode: .fit) }
            PreviewRepresentable(image: feed.image, lines: m.lines, drawText: overlayUrl == nil && m.cfg.bool("device_overlays", true), showAreas: false,
                                 rev: m.rev, overVideo: feed.video)
                .aspectRatio(16 / 9, contentMode: .fit)
            if let u = overlayUrl {
                TvPageView(url: u).allowsHitTesting(false)
            }
            message
            if (!feed.stats.isEmpty && m.cfg.bool("fps_badge")) || !feed.streamLine.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    if !feed.stats.isEmpty && m.cfg.bool("fps_badge") {
                        Text(feed.stats).font(k.font(k.base - 2, .bold)).foregroundColor(.white).shadow(color: .black, radius: 2)
                    }
                    // (Streaming › stream line: received / decoded / shown fps, decode ms, lost / bad, bitrate, size, codec)
                    if !feed.streamLine.isEmpty {
                        Text(feed.streamLine).font(.system(size: max(9, k.base - 4), weight: .semibold, design: .monospaced))
                            .foregroundColor(.white).shadow(color: .black, radius: 2)
                            .lineLimit(2).environment(\.layoutDirection, .leftToRight)
                    }
                }
                .padding(8)
            }
            HStack(spacing: 8) {
                Spacer()
                stageButton(Icon.camera, L("Translate the whole picture"), snapshot)
                stageButton(Icon.fullscreen, L("Full screen")) { full = true }
            }
            .padding(10)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(k.stage)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(k.line, lineWidth: 1))
        .onAppear {
            m.wirePreview()
            guard overlayUrl == nil, let core = m.core else { return }
            m.io.async {
                let u = core.engine.localViewerUrl().flatMap(URL.init(string:))
                DispatchQueue.main.async { overlayUrl = u }
            }
        }
    }

    @ViewBuilder private var message: some View {
        if !Prefs.preview {
            VStack(spacing: 6) {
                Image(systemName: Icon.eyeOff).font(.system(size: 26)).foregroundColor(k.muted)
                Text(L("Preview is off")).font(k.font(k.base + 1, .bold)).foregroundColor(.white)
                Text(L("Translations keep working. Turn it on to see the game here.")).font(k.font(k.base - 1.5)).foregroundColor(Kit.c(0xa193b5)).multilineTextAlignment(.center)
                KButton(L("Turn on preview"), full: false) { m.setPreview(true) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(k.stage)
        } else if feed.image == nil && !feed.video {
            VStack(spacing: 4) {
                Text(L("No picture yet")).font(k.font(k.base + 1, .bold)).foregroundColor(.white)
                Text(m.state == .failed && m.failHelp != nil ? m.failHelp!
                     : m.state.running ? L("Waiting for the console's picture…") : L("Press Start translating: the picture shows here once the console is connected."))
                    .font(k.font(k.base - 1.5)).foregroundColor(Kit.c(0xa193b5)).multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stageButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/** The game's sound on the phone, while the screen-off option plays it. */
struct SoundLine: View {
    @ObservedObject var feed: PictureFeed

    var body: some View {
        if !feed.sound.isEmpty { Muted(feed.sound, small: true).padding(.top, 4) }
    }
}

/**
 * The picture full screen, sideways (the desktop's full-screen preview), as a live landscape view:
 * close and snapshot at one edge, the state (and the read rate) at the other. A tap on the picture
 * hides or shows them; they hide by themselves after a few seconds.
 */
struct FullPicture: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var feed: PictureFeed
    @Environment(\.dismiss) var dismiss
    @Environment(\.kit) var k
    @State private var overlayUrl: URL?
    @State private var controls = true
    @State private var hideAt = Date().addingTimeInterval(4)
    @State private var snap: SnapResult?
    @State private var snapError: String?
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ZStack {
                // (the translations drawn by the core's TV page, as on the small picture and the TVs:
                // each goes when the game's English goes)
                if feed.video { VideoSurface() }
                PreviewRepresentable(image: feed.image, lines: m.lines, drawText: false, showAreas: false, rev: m.rev, overVideo: feed.video)
                if let u = overlayUrl { TvPageView(url: u).allowsHitTesting(false) }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.25)) { controls.toggle() }
            hideAt = Date().addingTimeInterval(4)
        }
        .overlay(alignment: .top) {
            if controls {
                HStack(spacing: 14) {
                    HStack(spacing: 8) {
                        Circle().fill(m.statusColor).frame(width: 8, height: 8)
                        Text(m.state == .reading ? L("Translating") : m.statusText).font(k.font(k.base - 1, .bold)).foregroundColor(.white).lineLimit(1)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
                    if m.state == .reading && !feed.stats.isEmpty {
                        Text(feed.stats).font(k.font(k.base - 1, .bold)).foregroundColor(.white).shadow(color: .black, radius: 2)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    Spacer()
                    roundButton(Icon.camera, L("Translate the whole picture")) { takeSnapshot() }
                    // (close at the screen's edge)
                    roundButton("xmark", L("Close")) { dismiss() }
                }
                .padding(.horizontal, 20).padding(.top, 12)
                .transition(.opacity)
            }
        }
        .onReceive(clock) { now in
            if controls && now >= hideAt { withAnimation(.easeOut(duration: 0.25)) { controls = false } }
        }
        .sheet(item: $snap) { s in
            SnapView(snap: s).environment(\.kit, k)
        }
        .alert(snapError ?? "", isPresented: Binding(get: { snapError != nil }, set: { if !$0 { snapError = nil } })) {
            Button(L("OK")) { snapError = nil }
        }
        .statusBarHidden()
        .onAppear {
            guard overlayUrl == nil, let core = m.core else { return }
            m.io.async {
                let u = core.engine.localViewerUrl().flatMap(URL.init(string:))
                DispatchQueue.main.async { overlayUrl = u }
            }
        }
    }
}

extension FullPicture {
    private func roundButton(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button {
            hideAt = Date().addingTimeInterval(4)
            action()
        } label: {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.black.opacity(0.4)))
                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func takeSnapshot() {
        Snaps.take(m) { r in
            switch r {
            case let .success(s): snap = s
            case let .failure(e): snapError = L("Could not translate the picture: {e}", ("e", e.localizedDescription))
            }
        }
    }
}

/** The core's TV page (its overlays) over the picture: transparent, and not touchable. */
struct TvPageView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.backgroundColor = .clear
        w.scrollView.isScrollEnabled = false
        w.isUserInteractionEnabled = false
        w.load(URLRequest(url: url))
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        if w.url == nil { w.load(URLRequest(url: url)) }
    }
}
