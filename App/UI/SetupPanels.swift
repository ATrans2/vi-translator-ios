import SwiftUI
import UIKit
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
    @State private var copied = false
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
          PageTitle(L("Show on"), sub: L("Where you want to see the translations"))
          Group {
            // ---- a TV: the main way, as a card of its own with a small TV drawn in it
            Box(pad: 18, border: k.pink.opacity(0.35),
                fill: AnyShapeStyle(LinearGradient(colors: [k.pink.opacity(0.18), k.panel, k.orange.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))) {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Show on a TV")).font(k.font(k.base + 4, .heavy)).foregroundColor(k.text)
                        Muted(L("The translations over the game on a Google TV, Android TV, LG or Samsung TV, with the VI Translator app. Open the app on the TV, then connect it here with the code it shows."), small: true)
                    }
                    TvDrawing()
                }
                Button { findTvs() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: Icon.tv)
                        Text(L("Connect a TV")).font(k.font(k.base + 1, .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Capsule().fill(Kit.sunset))
                }
                .buttonStyle(.plain)
                .padding(.top, 16)
                Text("Google TV · Android TV · LG · Samsung").font(k.font(k.base - 2)).foregroundColor(k.muted)
                    .frame(maxWidth: .infinity).padding(.top, 8)
                    .environment(\.layoutDirection, .leftToRight)
            }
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
                SectionTitle(L("Connected TVs"))
                ForEach(connected, id: \.id) { tv in
                    HStack(spacing: 10) {
                        IconChip(name: Icon.tv, color: tv.online ? k.ok : k.muted)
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
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 22).fill(k.panel))
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(k.line, lineWidth: 1))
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
            // ---- this phone (the desktop's "Overlays on this PC": the translations drawn over the picture in this app)
            SectionTitle(L("Overlays on this phone"))
            Box(pad: 14) {
                HStack(spacing: 14) {
                    IconChip(name: "iphone", color: k.accentUi)
                    Check(label: L("Show the overlays on this phone"), on: m.cfg.bool("device_overlays", true)) { m.cfg.put("device_overlays", $0, now: true) }
                }
            }
          }
          Group {
            // ---- other devices: the home-network page
            SectionTitle(L("Other devices"))
            Box(pad: 16) {
                if let i = Schema.item("sharing", "lan_page") {
                    HStack(alignment: .top, spacing: 14) {
                        IconChip(name: "wifi", color: k.accentUi)
                        SchemaItem(item: i, value: m.cfg.value("lan_page")) { key, on in
                            m.cfg.put(key, on)
                            updateLan()
                        }
                    }
                }
                HStack(spacing: 10) {
                    Callout(lanText)
                    if let l = lan, !l.url.isEmpty {
                        Button {
                            UIPasteboard.general.string = l.url
                            copied = true
                        } label: {
                            Image(systemName: "doc.on.doc").font(.system(size: 17, weight: .semibold)).foregroundColor(k.text)
                                .frame(width: 48, height: 48).background(Circle().fill(k.panel2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Copy the link"))
                    }
                }
                .padding(.top, 8)
                if copied { Muted(L("Copied."), small: true).padding(.top, 4) }
                if let l = lan, !l.url.isEmpty, l.qr.contains("<svg") {
                    QrView(svg: l.qr).frame(width: 170, height: 170).padding(.top, 8)
                }
                if let i = Schema.item("sharing", "lan_control") {
                    SchemaItem(item: i, value: m.cfg.value("lan_control")) { key, on in m.cfg.put(key, on) }
                }
            }
          }
          Group {
            // ---- the preview's options: the fps badge and its corner (the core's settings schema)
            SectionTitle(L("Preview"))
            Box(pad: 16) { ConfigItems(section: "preview") }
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

/** A small TV with a sunset on it and a subtitle line: what showing on a TV gives. */
struct TvDrawing: View {
    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Kit.c(0x3a1a5c), Kit.c(0xc2407a), Kit.c(0xff8a3d)], startPoint: .top, endPoint: .bottom)
                Circle().fill(Kit.c(0xffd98a)).frame(width: 28, height: 28).offset(y: -14)
                Rectangle().fill(Kit.c(0x120c1c)).frame(height: 18)
                RoundedRectangle(cornerRadius: 2).fill(Color.white).frame(width: 54, height: 3).padding(.bottom, 8)
            }
            .frame(width: 110, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Kit.c(0x8a7fa0), lineWidth: 2))
            Capsule().fill(Kit.c(0x8a7fa0)).frame(width: 34, height: 4)
        }
        .accessibilityHidden(true)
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
    /** the section shown: service, model, memory (kept while the app runs) */
    @State private var part = TranslatorPanel.lastPart
    static var lastPart = "service"
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    /**
     * Translator, in three short sections, as the Android app's: the service (VI Translator's ready
     * translations, the translation service and its key), the model and style (the language, the model,
     * the Arabic variety, the notes for the model), and the translation memory.
     */
    var body: some View {
        let cfg = m.cfg
        let langs = m.core?.languages ?? []
        let engine = cfg.str("engine", "local")
        let lang = langs.first { $0.code == cfg.str("target_lang", "ar") }
        let langName = lang.map { $0.native.isEmpty ? $0.name : $0.native } ?? cfg.str("target_lang", "ar")
        return VStack(alignment: .leading, spacing: 0) {
            PageTitle(title: L("Translator"), sub: [modelName ?? Schema.engineName(engine), langName].joined(separator: " · ")) {
                Menu {
                    ForEach(langs, id: \.code) { l in
                        Button(l.name.isEmpty || l.name == l.native ? l.native : "\(l.name) — \(l.native)") { cfg.put("target_lang", l.code, now: true) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: Icon.globe).foregroundColor(k.accentUi)
                        Text(langName).font(k.font(k.base - 0.5, .bold)).foregroundColor(k.text).lineLimit(1)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Capsule().fill(k.panel))
                    .overlay(Capsule().stroke(k.line, lineWidth: 1))
                }
                .accessibilityLabel(L("Language"))
            }
            Segmented(options: [("service", L("Service")), ("model", L("Model & style")), ("memory", L("Memory"))], value: part) {
                part = $0
                TranslatorPanel.lastPart = $0
            }
            switch part {
            case "model": modelPart(langs)
            case "memory": memoryPart
            default: servicePart(engine)
            }
        }
        .onAppear(perform: stats)
        .onReceive(timer) { _ in if part == "memory" { stats() } }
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

    /** the model in use, as its card shows it ("Claude Sonnet 5.5"), when the service has one */
    private var modelName: String? {
        let get: (String) -> Any? = { k in m.cfg.value(k) ?? Schema.item("engine_fields", k)?["default"] }
        guard let i = Schema.items("engine_fields").first(where: { Cfg.s($0, "key").hasSuffix("_model") && Schema.holds($0["when"] as? NSArray, get) }) else { return nil }
        let v = "\(get(Cfg.s(i, "key")) ?? "")"
        return Schema.options(i["options"] as? NSArray).first { $0.0 == v }.map { $0.1.components(separatedBy: " — ").first ?? $0.1 }
    }

    // ---- the service

    @ViewBuilder private func servicePart(_ engine: String) -> some View {
        let cfg = m.cfg
        // VI Translator's ready translations first (on by default): turning them off asks first, as every line
        // then waits for the translator (and with "Translation memory only", lines not in the player's own
        // memory aren't translated at all)
        Box(pad: 14) {
            Check(label: L("Use VI Translator's ready translations first"), on: cfg.bool("shared_translations", true)) { v in
                if v { cfg.put("shared_translations", true) } else { askShared = true }
            }
            Muted(L("Most GTA VI lines are already translated and reviewed, and are shown instantly. Only lines not found there go to the translator chosen below. Keep this on: with it off, every line waits for the translator and translations come much slower."), small: true)
        }
        .padding(.top, 16)
        .confirmationDialog(L("Turn off VI Translator's ready translations? Every line will then wait for the translator chosen below, so translations will come much slower.")
                            + (engine == "local" ? " " + L("With no translation service chosen, lines not in your own memory won't be translated at all.") : ""),
                            isPresented: $askShared, titleVisibility: .visible) {
            Button(L("Turn off"), role: .destructive) { cfg.put("shared_translations", false) }
        }
        SectionTitle(L("Translation service"))
        // (the core's list: on a phone, "local" is the translation memory only; it alone takes the whole width)
        let engines = Schema.list("engines")
        let ids = engines.map { Cfg.s($0, "id") }
        if ids.contains("local") { engineCard("local", engine) }
        let others = ids.filter { $0 != "local" }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(others, id: \.self) { id in engineCard(id, engine) }
        }
        .padding(.top, 10)
        if let e = engines.first(where: { Cfg.s($0, "id") == engine }) {
            Muted(L(Cfg.s(e, "about")), small: true).padding(.top, 12).padding(.horizontal, 4)
        }
        // the free local translator: its language on this phone, or a button to download it
        if engine == "local" {
            let code = cfg.str("target_lang", "ar")
            let lang = (m.core?.languages ?? []).first { $0.code == code }
            LocalTranslatorStatus(code: code, name: lang.map { $0.native.isEmpty ? $0.name : $0.native } ?? code)
                .id(code)
                .padding(.top, 12)
        }
        // the service's key (and server or region): the core's settings schema
        let keys = Set(Schema.items("engine_fields").filter { ["password", "text"].contains(Cfg.s($0, "kind")) }.map { Cfg.s($0, "key") })
        let shown = Schema.items("engine_fields").contains { keys.contains(Cfg.s($0, "key")) && Schema.holds($0["when"] as? NSArray, { k in cfg.value(k) ?? Schema.item("engine_fields", k)?["default"] }) }
        if shown {
            Box(pad: 16) {
                ConfigItems(section: "engine_fields", except: Set(Schema.items("engine_fields").map { Cfg.s($0, "key") }).subtracting(keys))
                Muted(L("Keys are saved only on this phone, in the app's settings."), small: true).padding(.top, 10)
            }
            .padding(.top, 16)
        }
    }

    private func engineCard(_ id: String, _ engine: String) -> some View {
        let e = Schema.list("engines").first { Cfg.s($0, "id") == id } ?? NSDictionary()
        let on = engine == id
        return Button {
            m.cfg.put("engine", id)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L(Cfg.s(e, "name"))).font(k.font(k.base + 0.5, .bold)).foregroundColor(k.text).multilineTextAlignment(.leading)
                    Text(L(Cfg.s(e, "badge"))).font(k.font(k.base - 1.5, on ? .bold : .regular)).foregroundColor(on ? k.orange : k.muted)
                }
                Spacer(minLength: 0)
                Circle().fill(on ? AnyShapeStyle(Kit.sunset) : AnyShapeStyle(Color.clear))
                    .overlay(Circle().stroke(on ? Color.clear : k.muted, lineWidth: 1.5))
                    .frame(width: 22, height: 22)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18).fill(on ? k.panel2 : k.panel))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(on ? k.accentUi : k.line, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // ---- the model and style

    @ViewBuilder private func modelPart(_ langs: [Language]) -> some View {
        let cfg = m.cfg
        let get: (String) -> Any? = { k in cfg.value(k) ?? Schema.item("engine_fields", k)?["default"] }
        let items = Schema.items("engine_fields").filter { !["password", "text"].contains(Cfg.s($0, "kind")) && Schema.holds($0["when"] as? NSArray, get) }
        SectionTitle(L("Language"))
        Select(options: langs.map { ($0.code, $0.name.isEmpty || $0.name == $0.native ? $0.native : "\($0.name) — \($0.native)") },
               value: cfg.str("target_lang", "ar")) { cfg.put("target_lang", $0, now: true) }
        ForEach(items.map { Cfg.s($0, "key") }, id: \.self) { key in
            if let i = Schema.item("engine_fields", key) {
                let v = "\(get(key) ?? "")"
                if key.hasSuffix("_model") {
                    SectionTitle(L(Cfg.s(i, "label")))
                    HStack(spacing: 8) {
                        ForEach(Schema.options(i["options"] as? NSArray), id: \.0) { o in modelCard(o, on: o.0 == v) { cfg.put(key, o.0) } }
                    }
                } else if Cfg.s(i, "kind") == "select" {
                    SectionTitle(L(Cfg.s(i, "label")))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Schema.options(i["options"] as? NSArray), id: \.0) { o in
                                let on = o.0 == v
                                Button { cfg.put(key, o.0) } label: {
                                    Text(o.1).font(k.font(k.base, .bold)).foregroundColor(on ? .white : k.text)
                                        .padding(.horizontal, 18).padding(.vertical, 12)
                                        .background(Capsule().fill(on ? AnyShapeStyle(Kit.sunset) : AnyShapeStyle(k.panel)))
                                        .overlay(Capsule().stroke(on ? Color.clear : k.line, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    SchemaItem(item: i, value: cfg.value(key)) { k2, x in cfg.put(k2, x) }
                }
            }
        }
        if items.isEmpty {
            Callout(L("This service has no model or style to choose.")).padding(.top, 16)
        }
    }

    /** a model as a card: its name big, what it costs under it ("Claude Haiku 5.5 — cheapest, fast") */
    private func modelCard(_ o: (String, String), on: Bool, pick: @escaping () -> Void) -> some View {
        let parts = o.1.components(separatedBy: " — ")
        return Button(action: pick) {
            VStack(spacing: 4) {
                Text(parts[0]).font(k.font(k.base, .heavy)).foregroundColor(k.text).multilineTextAlignment(.center)
                    .environment(\.layoutDirection, .leftToRight)
                if parts.count > 1 {
                    Text(parts[1]).font(k.font(k.base - 2, on ? .bold : .regular)).foregroundColor(on ? k.orange : k.muted).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 18).fill(on ? k.panel2 : k.panel))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(on ? k.accentUi : k.line, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // ---- the translation memory

    @ViewBuilder private var memoryPart: some View {
        SectionTitle(L("Translation memory"))
        Muted(L("Remembers every translated line and reuses it instantly the next time it appears — no translator call, and no waiting for the line to settle."), small: true)
        Callout(memory.isEmpty ? "…" : memory).padding(.top, 12)
        KButton(L("Clear memory"), icon: Icon.trash, danger: true) { askClear = true }.padding(.top, 12)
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
