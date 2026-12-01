import SwiftUI

/**
 * The app, as a phone app: one screen at a time over a floating bottom bar (Home, Translator, Source,
 * Show on, More), as the Android app. Home shows what is happening and starts or stops translating,
 * with the picture and the live translations; More leads to the less-used screens (Game profile,
 * Read areas, Game pages, Snapshot) and the app's own settings.
 */
struct RootView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k

    var body: some View {
        ZStack(alignment: .bottom) {
            if m.loaded {
                screen
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bar
                    .padding(.horizontal, 14).padding(.bottom, 6)
            } else {
                VStack {
                    Spacer()
                    ProgressView().tint(k.accentUi)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        // (the status bar's strip, the time and the battery, on the app's ground: a screen scrolled up goes under
        // it, not through it)
        .overlay(alignment: .top) {
            k.bg.frame(height: 0).ignoresSafeArea(edges: .top).allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if !m.savedLabel.isEmpty {
                Text(m.savedLabel).font(k.font(k.base - 2, .bold)).foregroundColor(k.text)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(k.panel2))
                    .overlay(Capsule().stroke(k.line, lineWidth: 1))
                    .padding(.top, 4)
            }
        }
        .background(k.bg.ignoresSafeArea())
        .sheet(item: $m.xbox) { mode in
            XboxPlayerView(mode: mode).environmentObject(m).environment(\.kit, k)
        }
        .sheet(isPresented: Binding(get: { m.askPin != nil }, set: { if !$0 { m.askPin = nil } })) {
            PinSheet(incorrect: m.askPin ?? false).environmentObject(m).environment(\.kit, k)
        }
    }

    /// "dev" for a development build, else "v" and the version (the TestFlight workflow sets the label)
    static var versionLabel: String {
        let label = Bundle.main.object(forInfoDictionaryKey: "VITVersionLabel") as? String ?? "dev"
        return label.isEmpty || label == "dev" ? "dev" : "v" + label
    }

    // ---- the floating bottom bar

    /** The bottom bar's screens, the start of the bar first. */
    static let barItems: [(String, String, String)] = [
        ("home", "Home", "house"),
        ("translator", "Translator", Icon.translator),
        ("source", "Source", Icon.source),
        ("show", "Show on", Icon.show),
        ("more", "More", "square.grid.2x2"),
    ]

    private var bar: some View {
        let lit = Self.barItems.contains { $0.0 == m.tab } ? m.tab : "more"
        return HStack(spacing: 0) {
            ForEach(Self.barItems, id: \.0) { (id, label, icon) in
                let on = id == lit
                Button {
                    m.go(id)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                        Text(L(label)).font(k.font(k.base - 3, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundColor(on ? k.accentUi : k.muted)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Capsule().fill(on ? k.accentSoft : Color.clear))
                    .overlay(Capsule().stroke(on ? k.accentUi.opacity(0.35) : Color.clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L(label))
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("bar-" + id)
            }
        }
        .padding(6)
        .background(Capsule().fill(k.panel2).shadow(color: .black.opacity(0.35), radius: 14, y: 4))
        .overlay(Capsule().stroke(k.line, lineWidth: 1))
        .frame(maxWidth: 560)
    }

    // ---- the screen

    @ViewBuilder private var screen: some View {
        if m.tab == "home" {
            PlayPanel()
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    if let sub = AppModel.moreScreens.first(where: { $0.0 == m.tab }) { backRow(L(sub.1)) }
                    Group {
                        switch m.tab {
                        case "translator": TranslatorPanel()
                        case "show": ShowPanel()
                        case "more": MorePanel()
                        case "snapshot": SnapshotPanel()
                        case "profile": ProfilePanel()
                        case "areas": AreasPanel()
                        case "pages": PagesPanel()
                        default: SourcePanel()
                        }
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 16).padding(.top, 4)
                // (the end of the content clear of the floating bar)
                .padding(.bottom, 110)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .id(m.tab)
        }
    }

    /** More's screens: their name, and the way back to More. */
    private func backRow(_ title: String) -> some View {
        HStack(spacing: 12) {
            Button { m.go("more") } label: {
                Image(systemName: "chevron.backward").font(.system(size: 17, weight: .semibold)).foregroundColor(k.text)
                    .frame(width: 44, height: 44).background(Circle().fill(k.panel2))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("More"))
            Text(title).font(k.font(k.base + 9, .heavy)).foregroundColor(k.text)
            Spacer(minLength: 0)
        }
        .padding(.top, 12).padding(.bottom, 4)
    }
}

/**
 * More: the less-used screens as tiles (Game profile, Read areas, Game pages, Snapshot), then the
 * app's own settings (its language, light or dark, the Preview switch, the version).
 */
struct MorePanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var pickingLanguage = false

    var body: some View {
        let _ = m.rev
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(L("More"), sub: L("Game and app settings"))
            HStack(spacing: 12) {
                tile("profile", Icon.profile, k.accentUi, L("Game profile"), m.cfg.activeProfile().map { Cfg.s($0, "name") } ?? "")
                tile("areas", Icon.areas, k.orange, L("Read areas"), L("Where the app reads text in the picture"))
            }
            HStack(spacing: 12) {
                tile("pages", Icon.pages, k.neon, L("Game pages"), L("Game pages with ready translations"))
                tile("snapshot", Icon.snapshot, k.warn, L("Snapshot"), L("Translate the whole picture"))
            }
            .padding(.top, 12)
            SectionTitle(L("App"))
            Box(pad: 16) {
                SettingRow(icon: Icon.globe, label: L("App language"), action: { pickingLanguage = true }) {
                    HStack(spacing: 6) {
                        Text(I18n.langs.first { $0.code == I18n.code }?.name ?? I18n.code).font(k.font(k.base - 0.5)).foregroundColor(k.muted)
                        Chevron()
                    }
                }
                Line()
                SettingRow(icon: m.dark ? Icon.moon : Icon.sun, label: L("Appearance")) {
                    Segmented(options: [("dark", L("Dark")), ("light", L("Light"))], value: m.dark ? "dark" : "light") { m.setDark($0 == "dark") }
                        .frame(width: 170)
                }
                Line()
                SettingRow(icon: "eye", label: L("Preview")) {
                    Toggle("", isOn: Binding(get: { Prefs.preview }, set: { m.setPreview($0) })).labelsHidden().tint(k.accentUi)
                        .accessibilityLabel(L("Preview"))
                }
                Line()
                SettingRow(icon: "info.circle", label: L("Version")) {
                    Text(RootView.versionLabel).font(k.font(k.base - 0.5)).foregroundColor(k.muted)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }

        }
        .confirmationDialog(L("App language"), isPresented: $pickingLanguage) {
            ForEach(I18n.langs, id: \.code) { l in
                Button(l.name) { m.setLanguage(l.code) }
            }
        }
    }

    private func tile(_ id: String, _ icon: String, _ color: Color, _ title: String, _ sub: String) -> some View {
        Button { m.go(id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                IconChip(name: icon, color: color)
                Text(title).font(k.font(k.base + 2, .heavy)).foregroundColor(k.text).padding(.top, 14).padding(.bottom, 2)
                Text(sub).font(k.font(k.base - 1.5)).foregroundColor(k.muted).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 22).fill(k.panel))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(k.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("more-" + id)
    }
}

/** The PS5 asks for the account's passcode. */
struct PinSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    let incorrect: Bool
    @State private var pin = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L(incorrect ? "Wrong passcode: try again" : "The PS5 asks for the account's passcode")).font(k.font(k.base + 0.5, .bold)).foregroundColor(k.text)
            KInput(value: pin, placeholder: L("Passcode"), secure: true, ltr: true, number: true) { pin = $0 }
            KButton(L("OK"), primary: true) {
                // (digits only: an Arabic keyboard's digits as 0-9, as the PS5 wants them)
                let d = Ps5.digitsOnly(pin)
                if !d.isEmpty { m.pin(d) }
            }
            Spacer()
        }
        .sheetCard(k)
        .presentationDetents([.medium])
    }
}

/** A panel's lock note, with "Make a copy" (the desktop's .lock-note). */
struct LockNote: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k

    var body: some View {
        if m.cfg.locked(), let p = m.cfg.activeProfile() {
            HStack(spacing: 10) {
                Image(systemName: Icon.lock).foregroundColor(k.accentUi)
                Text(L("“{name}” is built in and can't be changed.", ("name", Cfg.s(p, "name")))).font(k.font(k.base - 1, .bold)).foregroundColor(k.text)
                Spacer(minLength: 0)
                KButton(L("Make a copy"), primary: true, full: false) { m.cfg.copyProfile(p) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(k.accentSoft))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(k.accentUi, lineWidth: 1))
            .padding(.top, 12)
        }
    }
}
