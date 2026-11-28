import SwiftUI
import WebKit

// ------------------------------------------------------------------------------------- Show on

/**
 * Show on: the TVs (the desktop's "Show on a TV": connect with the code the TV shows), the live
 * translations on other devices (the home-network page), and the preview's options.
 */
struct ShowPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var found: [FoundTv]?
    @State private var looking = false
    @State private var connected: [TvInfo] = []
    @State private var lan: (url: String, error: String, qr: String)?
    @State private var codeFor: CodeTarget?
    @State private var typing = false
    @State private var forgetting: TvInfo?
    /**
     * The connected TVs asked again every few seconds: a TV shows "Connected" once it loads this
     * phone's page, a moment after it was connected here (read once, the list kept saying "Not
     * connected now" while the TV said it was).
     */
    private let tvTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    struct CodeTarget: Identifiable {
        let address: String
        let name: String
        var id: String { address }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
          Group {
            // (the desktop's "Overlays on this PC": here, the translations drawn over the picture in this app)
            H3(L("Overlays on this phone"))
            Check(label: L("Show the overlays on this phone"), on: m.cfg.bool("device_overlays", true)) { m.cfg.put("device_overlays", $0, now: true) }
          }
          Group {
            H3(L("Show on a TV"))
            Muted(L("The translations over the game on a Google TV, Android TV, LG or Samsung TV, with the VI Translator app. Open the app on the TV, then connect it here with the code it shows."))
            KButton(L("Connect a TV"), icon: Icon.tv, primary: true) { findTvs() }.padding(.top, 12)
            if looking {
                Muted(L("Looking for TVs on the home network…"), small: true).padding(.top, 10)
            } else if let f = found {
                if f.isEmpty {
                    Callout(L("No TV found. Is VI Translator open on the TV, on the same network? You can also type its address.")).padding(.top, 10)
                }
                ForEach(f, id: \.address) { tv in
                    HStack(spacing: 10) {
                        Image(systemName: Icon.tv).foregroundColor(k.muted)
                        Text(tv.name).font(k.font(k.base, .bold)).foregroundColor(k.text)
                        Spacer()
                        KButton(L("Connect"), primary: true, full: false) { codeFor = CodeTarget(address: tv.address, name: tv.name) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 12).fill(k.panel))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(k.line, lineWidth: 1))
                    .padding(.top, 8)
                }
            }
            KLink(L("Type the TV's address")) { typing = true }
            if !connected.isEmpty {
                LabelText(L("Connected TVs")).padding(.top, 14).padding(.bottom, 4)
                ForEach(connected, id: \.id) { tv in
                    HStack(spacing: 10) {
                        Image(systemName: Icon.tv).foregroundColor(tv.online ? k.accentUi : k.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tv.name).font(k.font(k.base, .bold)).foregroundColor(k.text)
                            Muted(tv.online ? L("Showing the translations") : L("Not connected now (the TV is off, or VI Translator isn't open on it)"), small: true)
                        }
                        Spacer()
                        // (its translations on or off at once, while translating: it stays connected)
                        Toggle("", isOn: Binding(get: { tv.on }, set: { on in setTv(tv.id, on) }))
                            .labelsHidden().tint(k.accentUi)
                            .accessibilityLabel(L("Show the translations on this TV"))
                        KLink(L("Remove")) { forgetting = tv }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 12).fill(k.panel))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(k.line, lineWidth: 1))
                    .padding(.top, 8)
                }
                // (iOS pauses the app soon after it leaves the screen, and the TVs' page with it)
                Callout(L("Keep VI Translator open on this phone while playing: the TV gets the translations from it, and iOS pauses apps in the background."), k.warn)
                    .padding(.top, 10)
                Muted(L("You don't need the PS Remote Play app: VI Translator connects to the PS5 itself (the PS5 streams to one app at a time). On an iPad, Split View keeps another app beside it. With a PS5, “Keep translating with the screen off” (Source) lets it go on in the background."), small: true)
                    .padding(.top, 6)
            }
          }
          Group {
            H3(L("Live translations on other devices"))
            if let i = Schema.item("sharing", "lan_page") {
                SchemaItem(item: i, value: m.cfg.value("lan_page")) { key, on in
                    m.cfg.put(key, on)
                    updateLan()
                }
            }
            Callout(lanText).padding(.top, 4)
            if let l = lan, !l.url.isEmpty, l.qr.contains("<svg") {
                QrView(svg: l.qr).frame(width: 170, height: 170).padding(.top, 8)
            }
            if let i = Schema.item("sharing", "lan_control") {
                SchemaItem(item: i, value: m.cfg.value("lan_control")) { key, on in m.cfg.put(key, on) }
            }
          }
          Group {
            H3(L("Preview"))
            Field(label: L("PS5 picture in the app (frames per second)"), help: L("Only what the app shows: the reading and the TVs don't change. 30 is the stream's own; fewer saves battery.")) {
                Select(options: [("10", "10"), ("15", "15"), ("30", "30")], value: String(Prefs.previewFps)) {
                    Prefs.previewFps = Int($0) ?? 15
                    m.rev += 1
                }
            }
            // the fps badge and its corner (the core's settings schema)
            ConfigItems(section: "preview")
          }
        }
        .onAppear {
            listTvs()
            updateLan()
        }
        .onReceive(tvTimer) { _ in listTvs() }
        .sheet(item: $codeFor) { t in
            CodeSheet(target: t) {
                codeFor = nil
                found = nil
                listTvs()
            }
            .environmentObject(m).environment(\.kit, k)
        }
        .sheet(isPresented: $typing) {
            AddressSheet { a in
                typing = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { codeFor = CodeTarget(address: a, name: a) }
            }
            .environment(\.kit, k)
        }
        .confirmationDialog(L("Disconnect {name}?", ("name", forgetting?.name ?? "")), isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible) {
            Button(L("Remove"), role: .destructive) {
                if let tv = forgetting, let core = m.core {
                    m.io.async {
                        core.forgetTv(tv.id)
                        DispatchQueue.main.async { listTvs() }
                    }
                }
                forgetting = nil
            }
        }
    }

    private var lanText: String {
        if !m.cfg.bool("lan_page") { return L("Off. Turn it on to read the live translations on another device on your home network.") }
        guard let l = lan else { return L("Starting…") }
        if !l.url.isEmpty { return L("Open {url} on a phone, tablet or PC on the same network.", ("url", l.url)) }
        if !l.error.isEmpty { return L("The page couldn't start ({error}). Another program may be using this port.", ("error", l.error)) }
        return L("Starting…")
    }

    private func listTvs() {
        guard let core = m.core else { return }
        m.io.async {
            let tvs = core.pairedTvs()
            DispatchQueue.main.async {
                // (redrawn only when something changed: this runs every 2 s)
                if connected != tvs { connected = tvs }
                if m.tvCount != tvs.count { m.tvCount = tvs.count }
            }
        }
    }

    private func setTv(_ id: String, _ on: Bool) {
        connected = connected.map { var t = $0; if t.id == id { t.on = on }; return t }
        guard let core = m.core else { return }
        m.io.async { core.setTvOn(id, on) }
    }

    private func findTvs() {
        guard let core = m.core else { return }
        looking = true
        found = nil
        m.io.async {
            let tvs = core.findTvs()
            DispatchQueue.main.async {
                looking = false
                found = tvs
            }
        }
    }

    private func updateLan(tries: Int = 0) {
        guard m.cfg.bool("lan_page"), let core = m.core else {
            lan = nil
            return
        }
        // (the setting is saved first; the page starts with it)
        m.cfg.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 0 ? 0.3 : 0.4)) {
            m.io.async {
                let o = Cfg.parse(core.engine.lanInfo())
                let url = Cfg.s(o, "url"), err = Cfg.s(o, "error"), qr = Cfg.s(o, "qr")
                DispatchQueue.main.async {
                    lan = (url, err, qr)
                    if url.isEmpty && err.isEmpty && tries < 20 { updateLan(tries: tries + 1) }
                }
            }
        }
    }
}

/** The code the TV shows, then connect. */
struct CodeSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    let target: ShowPanel.CodeTarget
    let connected: () -> Void
    @State private var code = ""
    @State private var msg = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Enter the code {name} shows", ("name", target.name))).font(k.font(k.base + 0.5, .bold)).foregroundColor(k.text)
            KInput(value: code, placeholder: "000000", ltr: true, number: true) { code = $0 }
            if !msg.isEmpty { Muted(msg, small: true) }
            KButton(L("Connect"), primary: true) { connect() }
            Spacer()
        }
        .sheetCard(k)
        .presentationDetents([.medium])
    }

    private func connect() {
        let c = Ps5.digitsOnly(code)
        guard c.count == 6 else {
            // (the PS5's 8-digit PIN goes in Source, not here)
            msg = c.count == 8 ? L("The TV's code has 6 digits. The 8-digit PIN is the PS5's: it goes in Source › PlayStation 5.") : L("The code has 6 digits.")
            return
        }
        guard let core = m.core else { return }
        msg = L("Connecting…")
        let address = target.address
        m.io.async {
            let r = core.pairTv(address: address, code: c)
            DispatchQueue.main.async {
                switch r {
                case .ok: msg = L("Connected")
                case .wrongCode: msg = L("That isn't the code the TV shows.")
                case .newCode: msg = L("Too many wrong codes: the TV shows a new one.")
                case .notSharing: msg = L("This phone isn't on a home network: connect it to the same Wi-Fi as the TV.")
                case .unreachable: msg = L("The TV didn't answer. Is VI Translator still open on it?")
                }
                if r == .ok { connected() }
            }
        }
    }
}

struct AddressSheet: View {
    @Environment(\.kit) var k
    let next: (String) -> Void
    @State private var a = ""
    @State private var msg = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("The TV's address")).font(k.font(k.base + 0.5, .bold)).foregroundColor(k.text)
            KInput(value: a, placeholder: "192.168.1.30", ltr: true) { a = $0 }
            if !msg.isEmpty { Muted(msg, small: true) }
            KButton(L("Next"), primary: true) {
                let t = Ps5.asciiDigits(a).trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { return }
                // (an IP address or a host name, with the TV app's port or not: "192.168.1.30:8792")
                var host = t
                if let i = t.lastIndex(of: ":") {
                    let port = t[t.index(after: i)...]
                    if !port.isEmpty, port.count <= 5, port.allSatisfy({ $0.isASCII && $0.isNumber }) { host = String(t[..<i]) }
                }
                guard Ps5.validAddress(host), !Ps5.looksLikePin(t) else {
                    msg = L("That isn't an IP address (like 192.168.1.20) or a host name.")
                    return
                }
                next(t)
            }
            Spacer()
        }
        .sheetCard(k)
        .presentationDetents([.medium])
    }
}

/** The home-network page's QR code (the core draws it as SVG). */
struct QrView: UIViewRepresentable {
    let svg: String

    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.isOpaque = false
        w.scrollView.isScrollEnabled = false
        w.isUserInteractionEnabled = false
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        let page = "<html><head><meta name=viewport content='width=device-width'></head><body style=\"margin:0;background:#fff\">"
            + svg.replacingOccurrences(of: "<svg", with: "<svg style=\"width:100%;height:100%\"") + "</body></html>"
        w.loadHTMLString(page, baseURL: nil)
    }
}

// ------------------------------------------------------------------------------------- Snapshot

/** Snapshot: the whole picture translated at once, like a translated photo; and its service. */
struct SnapshotPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var status: (String, Bool)?
    @State private var snap: SnapResult?

    var body: some View {
        let cfg = m.cfg
        // the services: the live translations' own, the translation services (Claude and ChatGPT read the
        // picture itself), and the image services (the core's settings schema)
        var opts: [(String, String)] = [("", L("Same as live translations ({name})", ("name", Schema.engineName(cfg.str("engine")))))]
        let reads = Schema.strings("snap_reads_picture")
        for e in Schema.list("engines") where Cfg.s(e, "id") != "local" {
            let id = Cfg.s(e, "id"), name = L(Cfg.s(e, "name"))
            opts.append((id, reads.contains(id) ? L("{name} — reads the picture", ("name", name)) : name))
        }
        for e in Schema.list("snap_services") { opts.append((Cfg.s(e, "id"), L(Cfg.s(e, "name")))) }
        let svc = cfg.str("snap_service")
        let used = svc.isEmpty ? cfg.str("engine") : svc
        let notes = Schema.obj("snap_help")
        let note = Cfg.s(notes, used).isEmpty ? Cfg.s(notes, "") : Cfg.s(notes, used)
        let help = note.isEmpty ? "" : L(note)
        return VStack(alignment: .leading, spacing: 0) {
          Group {
            H3(L("Snapshot"))
            Muted(L("Translates all the text on the game's picture at once and shows it over the picture, like a translated photo: menus, the map, the phone, a car's stats."))
            KButton(L("Translate the whole picture"), icon: Icon.camera, primary: true) { take() }.padding(.top, 12)
            if let s = status { Callout(s.0, s.1 ? k.err : nil).padding(.top, 8) }
            KButton(L("Share the picture as read"), icon: "square.and.arrow.up") {
                if let u = Snaps.lastFrame(m) { sharing = ShareItem(url: u) } else { status = (L("No picture yet"), true) }
            }
            .padding(.top, 8)
            Muted(L("The last frame of the game exactly as the app reads it (PNG): send it with a problem report, for example a page that isn't translated."), small: true)
          }
          Group {
            H3(L("Snapshot service"))
            Field(label: L("Service"), help: help) {
                Select(options: opts, value: svc) { cfg.put("snap_service", $0) }
            }
            // its key and model, where the picture goes, the home-network page's snapshots
            ConfigItems(section: "snapshot")
            Muted(L("Text a game page marks as private (other players' names) is never read or sent: it's covered in the picture."), small: true).padding(.top, 10)
          }
        }
        .sheet(item: $snap) { s in SnapView(snap: s).environment(\.kit, k) }
        .sheet(item: $sharing) { s in ShareSheet(items: [s.url]) }
    }

    @State private var sharing: ShareItem?

    private func take() {
        status = (L("Translating the whole picture…"), false)
        Snaps.take(m) { r in
            switch r {
            case let .success(s):
                status = nil
                snap = s
            case let .failure(e):
                status = (L("Could not translate the picture: {e}", ("e", e.localizedDescription)), true)
            }
        }
    }
}

// ------------------------------------------------------------------------------------- Translator

/** Translator: the language, the translation service (with its keys), and the translation memory. */
struct TranslatorPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var memory = ""
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        let cfg = m.cfg
        let langs = m.core?.languages ?? []
        let engine = cfg.str("engine", "local")
        return VStack(alignment: .leading, spacing: 0) {
            // VI Translator's ready translations first (on by default): turning them off asks first, as every line
            // then waits for the translator (and with "Translation memory only", lines not in the player's own
            // memory aren't translated at all)
            Card(pad: 12) {
                Check(label: L("Use VI Translator's ready translations first"), on: cfg.bool("shared_translations", true)) { v in
                    if v { cfg.put("shared_translations", true) } else { askShared = true }
                }
                Muted(L("Most GTA VI lines are already translated and reviewed, and are shown instantly. Only lines not found there go to the translator chosen below. Keep this on: with it off, every line waits for the translator and translations come much slower."), small: true)
            }
            .confirmationDialog(L("Turn off VI Translator's ready translations? Every line will then wait for the translator chosen below, so translations will come much slower.")
                                + (engine == "local" ? " " + L("With no translation service chosen, lines not in your own memory won't be translated at all.") : ""),
                                isPresented: $askShared, titleVisibility: .visible) {
                Button(L("Turn off"), role: .destructive) { cfg.put("shared_translations", false) }
            }
            H3(L("Language"))
            Select(options: langs.map { ($0.code, $0.name.isEmpty || $0.name == $0.native ? $0.native : "\($0.name) — \($0.native)") },
                   value: cfg.str("target_lang", "ar")) { cfg.put("target_lang", $0, now: true) }
            Muted(L("The phone app has no free offline model: lines the translation memory knows (reviewed translations from vitranslator.app) are free; for the others choose DeepL, Azure, Google, LibreTranslate, Claude or ChatGPT."), small: true)
                .padding(.top, 6)

            H3(L("Translation service"))
            // (the core's list: on a phone, "local" is the translation memory only)
            ForEach(Schema.list("engines").map { Cfg.s($0, "id") }, id: \.self) { id in
                let e = Schema.list("engines").first { Cfg.s($0, "id") == id } ?? NSDictionary()
                let on = engine == id
                Button {
                    cfg.put("engine", id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L(Cfg.s(e, "name"))).font(k.font(k.base, .bold)).foregroundColor(k.text)
                            Spacer()
                            Badge(L(Cfg.s(e, "badge")), on: on)
                        }
                        Muted(L(Cfg.s(e, "about")), small: true)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(on ? k.accentSoft : k.panel))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? k.accentUi : k.line, lineWidth: on ? 1.5 : 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
            // the service's fields (the core's settings schema: the Arabic variety only for Arabic)
            ConfigItems(section: "engine_fields")
            Muted(L("Keys are saved only on this phone, in the app's settings."), small: true).padding(.top, 10)
          Group {
            H3(L("Translation memory"))
            Muted(L("Remembers every translated line and reuses it instantly the next time it appears — no translator call, and no waiting for the line to settle."), small: true)
            Callout(memory.isEmpty ? "…" : memory).padding(.top, 8)
            KButton(L("Clear memory"), danger: true, full: false) { askClear = true }.padding(.top, 10)
          }
        }
        .onAppear(perform: stats)
        .onReceive(timer) { _ in stats() }
        .confirmationDialog(L("Forget all remembered translations?"), isPresented: $askClear, titleVisibility: .visible) {
            Button(L("Clear memory"), role: .destructive) {
                guard let core = m.core else { return }
                m.io.async {
                    core.engine.memoryClear()
                    DispatchQueue.main.async { stats() }
                }
            }
        }
    }

    @State private var askClear = false
    @State private var askShared = false

    /** the memory's numbers, every 2 s while shown (as the desktop) */
    private func stats() {
        guard let core = m.core else { return }
        m.io.async {
            let mem = Cfg.parse(core.engine.memoryStatsJson())
            let perf = Cfg.parse(core.engine.perfJson())
            let t = Self.memoryText(mem, perf)
            DispatchQueue.main.async { memory = t }
        }
    }

    static func memoryText(_ m: NSDictionary, _ p: NSDictionary) -> String {
        var lines = [L("{n} remembered line(s)", ("n", Int(Cfg.d(m, "entries"))))]
        let hits = Int(Cfg.d(m, "hits")), misses = Int(Cfg.d(m, "misses"))
        if hits + misses > 0 {
            lines.append(L("This session: {hits} from memory, {misses} translated ({rate}% hits)", ("hits", hits), ("misses", misses), ("rate", Int((100.0 * Double(hits) / Double(hits + misses)).rounded()))))
            lines.append(L("Translation ready after the English appeared: memory {a} · translator {b}",
                           ("a", hits > 0 ? "\(Int(Cfg.d(m, "avg_hit_ms").rounded())) ms" : "—"),
                           ("b", misses > 0 ? "\(Int(Cfg.d(m, "avg_miss_ms").rounded())) ms" : "—")))
        } else {
            lines.append(L("No lines seen yet this session."))
        }
        if let read = p["read"] as? NSDictionary {
            func ms(_ x: NSDictionary?) -> String { x.map { "\(Int(Cfg.d($0, "avg"))) ms" } ?? "—" }
            let ready = p["ready"] as? NSDictionary
            lines.append(L("Last minute: reading {read} per pass · translating {tr} · translation ready {ready} after the English (slowest {max})",
                           ("read", ms(read)), ("tr", ms(p["translate"] as? NSDictionary)), ("ready", ms(ready)),
                           ("max", ready.map { "\(Int(Cfg.d($0, "max"))) ms" } ?? "—")))
            lines.append(L("Running for {m} min", ("m", Int(Cfg.d(p, "minutes")))))
        }
        return lines.joined(separator: "\n")
    }
}
