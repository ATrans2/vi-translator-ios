import SwiftUI

// ------------------------------------------------------------------------------------- Game profile

/**
 * Game profile: a game's read areas, how its translations look, and the game pages it translates.
 * Built-in profiles can't be changed: make a copy to adjust one (as the desktop).
 */
struct ProfilePanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var askDelete = false

    var body: some View {
        let cfg = m.cfg
        return VStack(alignment: .leading, spacing: 0) {
            H3(L("Game profile"))
            Muted(L("A profile holds a game's read areas, how its translations look, and the game's own pages it translates. Built-in profiles can't be changed: make a copy to adjust one."))
            if let p = cfg.activeProfile() {
                let builtin = cfg.isBuiltin(p)
                Field(label: L("Profile in use")) {
                    Select(options: profileOptions(cfg), value: Cfg.s(p, "id")) { cfg.useProfile($0) }
                }
                Card {
                    HStack {
                        if builtin {
                            Text(Cfg.s(p, "name")).font(k.font(k.base + 0.5, .bold)).foregroundColor(k.text)
                            Spacer()
                            Badge(L("Built-in"))
                        } else {
                            KInput(value: Cfg.s(p, "name")) { cfg.renameProfile($0) }
                            Badge(L("Yours"), on: true)
                        }
                    }
                    Muted(L("For {game} · {n} read area(s)", ("game", cfg.gameName(Cfg.s(p, "game"))), ("n", (p["areas"] as? NSArray)?.count ?? 0)), small: true).padding(.top, 8)
                    HStack(spacing: 8) {
                        KButton(L("Make a copy"), full: false) { cfg.copyProfile(p) }
                        if !builtin { KButton(L("Delete"), danger: true, full: false) { askDelete = true } }
                    }
                    .padding(.top, 12)
                }
                .padding(.top, 12)
                Muted(builtin ? L("Built-in profiles get updates for the game automatically. A copy keeps your changes and stays yours.")
                              : L("Your changes to read areas, text style and game pages are saved in this profile."), small: true)
                    .padding(.top, 10)
                    .confirmationDialog(L("Delete the profile “{name}”? This can't be undone.", ("name", Cfg.s(p, "name"))), isPresented: $askDelete, titleVisibility: .visible) {
                        Button(L("Delete"), role: .destructive) { cfg.deleteProfile(p) }
                    }
                // how translations look (every profile, your own too: a copy kept the look it was copied with, and had
                // nowhere to change it)
                Group {
                    let cover = cfg.coverLook()
                    H3(L("How translations look"))
                    ForEach([(false, L("Above the game's text")), (true, L("Over the game's text, on a black box that hides it"))], id: \.0) { look in
                        Card(pad: 12) {
                            Check(label: look.1, on: cover == look.0) { v in cfg.setCoverLook(v ? look.0 : !look.0) }
                        }
                        .padding(.top, 8)
                        // (under "Above the game's text", while it's the look: the translation following the game's lines)
                        if !look.0 && !cover {
                            Card(pad: 12) {
                                Check(label: L("Follow the game's lines up and down"), on: cfg.followLook()) { v in cfg.setFollowLook(v) }
                            }
                            .padding(.top, 4)
                            .padding(.leading, 16)
                        }
                    }
                }
            }
        }
    }

    private func profileOptions(_ cfg: Cfg) -> [(String, String)] {
        var o: [(String, String)] = [(Select.group + "b", L("Built-in"))]
        for p in cfg.builtins() { o.append((Cfg.s(p, "id"), Cfg.s(p, "name"))) }
        if !cfg.profiles().isEmpty {
            o.append((Select.group + "m", L("Your profiles")))
            for p in cfg.profiles() { o.append((Cfg.s(p, "id"), Cfg.s(p, "name"))) }
        }
        return o
    }
}

// ------------------------------------------------------------------------------------- Read areas

/**
 * Read areas: each area is read separately; its translation's place, font, background, size and
 * text style; its position as percentages of the picture (or drag it in the picture above).
 */
struct AreasPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var selected: String?
    @State private var showSample = true
    @State private var styleOpen = Set<String>()
    @State private var deleting: NSMutableDictionary?
    private let sample = "هذا نص تجريبي لمعاينة شكل الترجمة على الشاشة"

    var body: some View {
        let cfg = m.cfg
        let locked = cfg.locked()
        let sel = selected ?? cfg.areaList().first.map { Cfg.s($0, "id") }
        return VStack(alignment: .leading, spacing: 0) {
            LockNote()
            H3(L("Read areas"))
            Muted(L("Each area is read separately. Position and size are a percentage of the window, so they stay right if the window is resized."))
            // the picture with the areas: drag a box to move it, its corner to resize
            AreasPicture(feed: m.picture, sample: showSample ? sample : nil, selected: sel, editable: !locked,
                         moved: { _ in cfg.touched("areas") }, tapped: { selected = $0 })
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(k.line, lineWidth: 1))
                .padding(.top, 12)
            if !locked { Muted(L("Drag a box to move it, drag its corners to resize.") + " " + L("The blue box is where its translation goes: drag it too."), small: true).padding(.top, 6) }
            Check(label: L("Show sample text"), on: showSample) { showSample = $0 }
            ForEach(cfg.editableAreas().map { (Cfg.s($0, "id"), $0) }, id: \.0) { item in
                areaCard(item.1, selected: item.0 == sel, locked: locked)
            }
            KButton(L("＋ Add read area"), primary: true) { addArea() }
                .disabled(locked)
                .padding(.top, 14)
        }
        .confirmationDialog(L("Delete the read area \"{name}\"?", ("name", Cfg.s(deleting, "name"))), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(L("Delete"), role: .destructive) {
                if let a = deleting {
                    cfg.areas().remove(a)
                    cfg.touched("areas")
                }
                deleting = nil
            }
        }
    }

    private func changed() { m.cfg.touched("areas") }

    @ViewBuilder private func areaCard(_ a: NSMutableDictionary, selected sel: Bool, locked: Bool) -> some View {
        let cfg = m.cfg
        let id = Cfg.s(a, "id")
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                // read or not (the player's own choice, even with a built-in profile)
                Toggle("", isOn: Binding(get: { Cfg.b(a, "enabled", true) }, set: {
                    a["enabled"] = $0
                    cfg.setShown(kind: "area", id: id, on: $0)
                    changed()
                }))
                .labelsHidden().tint(k.accentUi).fixedSize()
                if locked {
                    Text(Cfg.s(a, "name")).font(k.font(k.base, .bold)).foregroundColor(k.text)
                } else {
                    KInput(value: Cfg.s(a, "name")) {
                        a["name"] = $0
                        changed()
                    }
                }
                Spacer(minLength: 0)
                if !locked {
                    Button { deleting = a } label: { Image(systemName: Icon.trash).foregroundColor(k.err) }.buttonStyle(.plain).padding(.leading, 8)
                }
            }
            if !sel {
                Muted(L("Translation: {where}", ("where", Schema.options("placements").first { $0.0 == Cfg.s(a, "placement") }?.1 ?? "")), small: true).padding(.top, 6)
            } else {
                areaForm(a, locked: locked)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(k.panel))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(sel ? k.accentUi : k.line, lineWidth: sel ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { if !sel { selected = id } }
        .padding(.top, 12)
    }

    @ViewBuilder private func areaForm(_ a: NSMutableDictionary, locked: Bool) -> some View {
        // (the player's own, even with a built-in profile: not one of the area's locked controls)
        ReaderField(keys: ["area:" + Cfg.s(a, "id")])
        let cfg = m.cfg
        let id = Cfg.s(a, "id")
        let st = Cfg.styleOf(a, cfg.style())
        Group {
            Field(label: L("Translation")) {
                Select(options: Schema.options("placements").map { ($0.0, L("Translation: {where}", ("where", $0.1))) }, value: Cfg.s(a, "placement", "over")) { v in
                    if v == "custom" { toCustom(a) } else { a["placement"] = v }
                    changed()
                }
            }
            Field(label: L("Font")) {
                Select(options: Fonts.options(core: m.core?.engine.fontList() ?? [], withDefault: L("Main font ({font})", ("font", Cfg.s(st, "font_family")))),
                       value: Cfg.s(a, "font_family")) { a["font_family"] = $0; changed() }
            }
            Field(label: L("Background")) {
                Select(options: Schema.options("backgrounds"), value: Cfg.s(a, "background")) { a["background"] = $0; changed() }
            }
            Check(label: L("Only text centred in the picture (subtitles)"), on: Cfg.b(a, "centered_only")) { a["centered_only"] = $0; changed() }
            Field(label: Cfg.b(a, "match_size", true) ? L("Fine-tune") : L("Text size")) {
                KSlider(range: 0.5...2, step: 0.05, value: Cfg.d(a, "font_scale", 1), format: { "\(Int(($0 * 100).rounded()))%" }) {
                    a["font_scale"] = ($0 * 100).rounded() / 100
                    changed()
                }
            }
        }
        .disabled(locked)
        // its text style (the profile's until changed here)
        Button {
            if styleOpen.contains(id) { styleOpen.remove(id) } else { styleOpen.insert(id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: Icon.chevron).rotationEffect(.degrees(styleOpen.contains(id) ? 90 : 0)).foregroundColor(k.muted)
                Text(L("Text style")).font(k.font(k.base - 0.5, .bold)).foregroundColor(k.text)
            }
            .padding(.top, 12).padding(.bottom, 4)
        }
        .buttonStyle(.plain)
        if styleOpen.contains(id) { styleForm(a).disabled(locked) }
        LabelText(L("Read area")).padding(.top, 14)
        PosGrid(a: a, keys: ["x", "y", "w", "h"], changed: changed).disabled(locked)
        if Cfg.s(a, "placement") != "custom" {
            Field(label: L("Text sits")) {
                Select(options: Schema.options("text_pos"), value: Cfg.s(a, "text_pos")) { a["text_pos"] = $0; changed() }
            }
            .disabled(locked)
        } else {
            LabelText(L("Translation region")).padding(.top, 14)
            PosGrid(a: a, keys: ["out_x", "out_y", "out_w", "out_h"], changed: changed).disabled(locked)
            HStack(spacing: 8) {
                Select(options: Schema.options("valign"), value: Cfg.s(a, "out_valign", "bottom")) { a["out_valign"] = $0; changed() }
                Select(options: Schema.options("halign"), value: Cfg.s(a, "out_halign", "center")) { a["out_halign"] = $0; changed() }
            }
            .padding(.top, 8)
            .disabled(locked)
        }
        fxForm(id)
    }

    /** How the area's translation comes on screen (the desktop's fxFields; the core's settings schema): the player's
     *  own, a built-in profile's areas too. An item for one look of the profile is greyed out with the other, with its note. */
    @ViewBuilder private func fxForm(_ id: String) -> some View {
        let cfg = m.cfg
        let fx = cfg.fxOf(id)
        let cover = cfg.coverLook()
        LabelText(L("Showing the translation")).padding(.top, 14)
        ForEach(Schema.items("fx").map { Cfg.s($0, "key") }, id: \.self) { key in
            if let i = Schema.item("fx", key) {
                let look = Cfg.s(i, "look")
                let off = (look == "cover" && !cover) || (look == "above" && cover)
                SchemaItem(item: i, value: fx[key]) { k, v in cfg.setFx(id, k, v) }.disabled(off)
                if off && !Cfg.s(i, "off_note").isEmpty { Muted(L(Cfg.s(i, "off_note")), small: true) }
            }
        }
    }

    /** The desktop's STYLE_FIELDS for one area (the core's settings schema): its own style from its first change on. */
    @ViewBuilder private func styleForm(_ a: NSMutableDictionary) -> some View {
        let s = Cfg.styleOf(a, m.cfg.style())
        let set: (String, Any) -> Void = { key, v in
            if !Cfg.has(a, "style") { a["style"] = Cfg.clone(m.cfg.style()) }
            (a["style"] as? NSMutableDictionary)?[key] = v
            // (a text size picked: "Match the game's text size" unticked — the size picked is the one used from then on)
            if key == "font_size" { a["match_size"] = false }
            changed()
        }
        ForEach(Schema.items("style").map { Cfg.s($0, "key") }, id: \.self) { key in
            if let i = Schema.item("style", key) {
                // ("Match the game's text size" just above the text size)
                if key == "font_size" {
                    Check(label: L("Match the game's text size"), on: Cfg.b(a, "match_size", true)) { a["match_size"] = $0; changed() }
                }
                SchemaItem(item: i, value: Cfg.has(s, key) ? s[key] : nil) { k, v in set(k, v) }
            }
        }
        if Cfg.has(a, "style") {
            KButton(L("Reset to defaults")) {
                a["style"] = NSNull()
                changed()
            }
            .padding(.top, 10)
        }
    }

    /** "Custom position": its region starts where the translation is now (over the area). */
    private func toCustom(_ a: NSMutableDictionary) {
        a["placement"] = "custom"
        if Cfg.d(a, "out_w") <= 0 {
            a["out_x"] = Cfg.d(a, "x")
            a["out_y"] = max(Cfg.d(a, "y") - 0.15, 0)
            a["out_w"] = Cfg.d(a, "w")
            a["out_h"] = 0.15
            a["out_valign"] = "bottom"
            a["out_halign"] = "center"
        }
    }

    private func addArea() {
        let cfg = m.cfg
        guard !cfg.locked() else { return }
        let id = "area_" + String(Int64(Date().timeIntervalSince1970 * 1000), radix: 36)
        let a = NSMutableDictionary(dictionary: [
            "id": id, "name": L("Area {n}", ("n", cfg.areas().count + 1)), "enabled": true,
            "x": 0.35, "y": 0.4, "w": 0.3, "h": 0.12, "placement": "above", "font_scale": 1, "font_family": "",
            "out_x": 0.35, "out_y": 0.25, "out_w": 0.3, "out_h": 0.15, "out_valign": "bottom", "out_halign": "center",
        ])
        cfg.areas().add(a)
        selected = id
        cfg.touched("areas")
    }
}

/** The Read areas tab's picture: the console's video (or the last picture) with the areas over it. */
struct AreasPicture: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var feed: PictureFeed
    let sample: String?
    let selected: String?
    let editable: Bool
    let moved: (NSMutableDictionary) -> Void
    let tapped: (String) -> Void

    var body: some View {
        ZStack {
            if feed.video { VideoSurface() }
            PreviewRepresentable(image: feed.image, lines: [], drawText: false, sample: sample, selected: selected, showAreas: true,
                                 editable: editable, rev: m.rev, overVideo: feed.video, moved: moved, tapped: tapped)
        }
    }
}

/** Four percentage fields for a rectangle kept as fractions (the desktop's posGrid). */
struct PosGrid: View {
    @Environment(\.kit) var k
    let a: NSMutableDictionary
    let keys: [String]
    let changed: () -> Void

    private static let labels = Schema.strings("pos_labels").count == 4 ? Schema.strings("pos_labels") : ["Left %", "Top %", "Width %", "Height %"]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { i in
                VStack(alignment: .leading, spacing: 3) {
                    Text(L(Self.labels[i])).font(k.font(k.base - 3, .bold)).foregroundColor(k.muted)
                    KInput(value: String(format: "%.1f", Cfg.d(a, keys[i]) * 100), ltr: true) { t in
                        guard let v = Double(t.replacingOccurrences(of: ",", with: ".")) else { return }
                        let min = i >= 2 ? 0.02 : 0
                        a[keys[i]] = ((Swift.min(Swift.max(v / 100, min), 1)) * 10000).rounded() / 10000
                        if Cfg.d(a, keys[0]) + Cfg.d(a, keys[2]) > 1 { a[keys[2]] = 1 - Cfg.d(a, keys[0]) }
                        if Cfg.d(a, keys[1]) + Cfg.d(a, keys[3]) > 1 { a[keys[3]] = 1 - Cfg.d(a, keys[1]) }
                        changed()
                    }
                    .keyboardType(.decimalPad)
                }
            }
        }
        .padding(.top, 6)
    }
}

// ------------------------------------------------------------------------------------- Game pages

/** Game pages: the game's own pages that get a hand-made translation, in the game's look. */
struct PagesPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var script: NSDictionary?
    @State private var loaded = false

    var body: some View {
        let cfg = m.cfg
        let game = cfg.profileGame()
        return VStack(alignment: .leading, spacing: 0) {
            LockNote()
            H3(L("Game pages"))
            Muted(L("The game's own pages that get a hand-made translation, in the game's look."))
            // (how the pages are read: PaddleOCR or Apple Vision — the core leaves it out where it has no PaddleOCR)
            if !Schema.items("pages_reader").isEmpty {
                SectionTitle(L("Reading the pages"))
                Box(pad: 16) { ConfigItems(section: "pages_reader") }
            }
            // (GTA VI's phone in the hand — its WhatUp chats translated on a second phone beside it: shown or not, the
            // player's, whatever the profile; with a core that lists What's translated, it's one of those switches)
            if game == "gta6" && groups.isEmpty {
                Card(pad: 12) {
                    Check(label: L("Phone translations"), on: cfg.bool("phone_text", true)) { cfg.put("phone_text", $0) }
                    Muted(L("The phone's WhatUp chats, translated on a second phone beside it."), small: true)
                }
                .padding(.top, 12)
            }
            if loaded {
                let pages = script?["pages"] as? NSArray
                if script == nil || (pages?.count ?? 0) == 0 {
                    Callout(script == nil ? L("The game pages' switches come to the phone app with an update. The pages themselves are translated as on the PC.")
                                          : L("{game}'s own pages aren't known yet, so none are translated for now. Subtitles and the read areas work as usual.", ("game", cfg.gameName(game))))
                        .padding(.top, 12)
                } else {
                    let o = cfg.profileOpts()
                    if !groups.isEmpty { contentCard }
                    let covered = Set(groups.flatMap { Self.strings($0, "pages") })
                    ForEach(Array(((script?["options"] as? NSArray) ?? []).enumerated()), id: \.offset) { _, x in
                        if let opt = x as? NSDictionary, !covered.contains(Cfg.s(opt, "id")) {
                            let id = Cfg.s(opt, "id")
                            let on = optionOn(id)
                            Card(pad: 12) {
                                Check(label: { let n = text(opt["name"]); return n.isEmpty ? id : n }(), on: on) { v in
                                    let mo = (o["more"] as? NSMutableDictionary) ?? { let d = NSMutableDictionary(); o["more"] = d; return d }()
                                    mo[id] = v
                                    cfg.setShown(kind: "page", id: id, on: v)
                                    cfg.touched("profile_opts")
                                }
                                let about = text(opt["about"])
                                if !about.isEmpty { Muted(about, small: true) }
                                ReaderField(keys: ["page:" + id])
                            }
                            .padding(.top, 10)
                        }
                    }
                }
                fontsCard
            }
        }
        .task(id: game) {
            guard let core = m.core else {
                loaded = true
                return
            }
            let s = await Task.detached { core.engine.pageOptions(game: game) }.value
            let d = Cfg.parse(s)
            script = d.count == 0 ? nil : d
            loaded = true
        }
    }

    /**
     * What's translated (as the desktop's Game pages): the core lists the game's switches (page_options "groups"),
     * each one thing — a read area, a switch of the game's pages, or a setting such as the phone's — under a
     * heading ("group"). Their names and notes, and the headings', from the core's settings schema.
     */
    private static var contentGroups: [(String, String)] { Schema.list("content_groups").map { (Cfg.s($0, "id"), Cfg.s($0, "title")) } }

    private static func contentText(_ id: String) -> NSDictionary? { Schema.obj("content_switches")[id] as? NSDictionary }

    /** What a switch's text reader is for: its pages, its read areas, or the phone's chats or message bubble. */
    private static func readerKeys(_ g: NSDictionary) -> [String] {
        switch Cfg.s(g, "setting") {
        case "phone_text": return ["chat"]
        case "phone_bubble": return ["bubble"]
        case "": return strings(g, "areas").map { "area:" + $0 } + strings(g, "pages").map { "page:" + $0 }
        default: return []
        }
    }

    private static func strings(_ g: NSDictionary, _ key: String) -> [String] {
        ((g[key] as? NSArray) ?? []).compactMap { $0 as? String }
    }

    /** the game's What's-translated switches the core lists, those this app knows (none with a core from before them) */
    private var groups: [NSDictionary] {
        let headings = Set(Self.contentGroups.map { $0.0 })
        return ((script?["groups"] as? NSArray) ?? []).compactMap { $0 as? NSDictionary }
            .filter { Self.contentText(Cfg.s($0, "id")) != nil && headings.contains(Cfg.s($0, "group")) }
    }

    private var options: [NSDictionary] {
        ((script?["options"] as? NSArray) ?? []).compactMap { $0 as? NSDictionary }
    }

    private func moreOpts() -> NSMutableDictionary {
        let o = m.cfg.profileOpts()
        return (o["more"] as? NSMutableDictionary) ?? { let d = NSMutableDictionary(); o["more"] = d; return d }()
    }

    /**
     * A page switch as the profile has it: as set; else, one split from an older switch ("inherits"), as that one
     * is (down the chain, a few at most: the map's index from the map, the map from the pause menu); else the
     * script's default (the core's pagescript::option_on).
     */
    private func optionOn(_ id: String, depth: Int = 0) -> Bool {
        let more = moreOpts()
        if more[id] != nil { return Cfg.b(more, id) }
        guard let opt = options.first(where: { Cfg.s($0, "id") == id }) else { return false }
        let old = Cfg.s(opt, "inherits")
        if !old.isEmpty && old != id && depth < 4 {
            if options.contains(where: { Cfg.s($0, "id") == old }) { return optionOn(old, depth: depth + 1) }
            if more[old] != nil { return Cfg.b(more, old) }
        }
        return Cfg.b(opt, "on")
    }

    /** on as the one thing it stands for is (a setting, read areas, or pages of the game) */
    private func groupOn(_ g: NSDictionary) -> Bool {
        let cfg = m.cfg
        let setting = Cfg.s(g, "setting")
        // (the message bubble: as the phone in settings from before its own switch)
        if setting == "phone_bubble" { return cfg.bool("phone_bubble", cfg.bool("phone_text", true)) }
        if !setting.isEmpty { return cfg.bool(setting, true) }
        let areas = Self.strings(g, "areas")
        if !areas.isEmpty { return cfg.areaList().contains(where: { areas.contains(Cfg.s($0, "id")) && Cfg.b($0, "enabled", true) }) }
        return Self.strings(g, "pages").contains(where: { optionOn($0) })
    }

    /** what it stands for on or off */
    private func setGroup(_ g: NSDictionary, _ on: Bool) {
        let cfg = m.cfg
        let setting = Cfg.s(g, "setting")
        if !setting.isEmpty { cfg.put(setting, on) }
        let areas = Self.strings(g, "areas")
        for a in cfg.areaList() where areas.contains(Cfg.s(a, "id")) {
            a["enabled"] = on
            cfg.setShown(kind: "area", id: Cfg.s(a, "id"), on: on)
        }
        let more = moreOpts()
        for id in Self.strings(g, "pages") {
            more[id] = on
            cfg.setShown(kind: "page", id: id, on: on)
        }
        cfg.touched("areas", "profile_opts")
    }

    /** the headings that have switches, in their order */
    private func headings(_ gs: [NSDictionary]) -> [(String, String)] {
        Self.contentGroups.filter { h in gs.contains { Cfg.s($0, "group") == h.0 } }
    }

    /**
     * What's translated: the dialogue always; then the game's switches under their headings; "Dialogue only" turns
     * them and the game's other page switches off.
     */
    private var contentCard: some View {
        let gs = groups
        return Card(pad: 12) {
            Text(L("What's translated")).font(k.font(k.base, .bold)).foregroundColor(k.text)
            Check(label: L("Dialogue and subtitles"), on: true) { _ in }.disabled(true)
            Muted(L("Always translated."), small: true)
            ForEach(headings(gs), id: \.0) { h in
                Text(L(h.1)).font(k.font(k.base, .bold)).foregroundColor(k.text).padding(.top, 14)
                ForEach(Array(gs.filter { Cfg.s($0, "group") == h.0 }.enumerated()), id: \.offset) { _, g in
                    let words = Self.contentText(Cfg.s(g, "id"))
                    Check(label: L(Cfg.s(words, "name")), on: groupOn(g)) { setGroup(g, $0) }
                    Muted(L(Cfg.s(words, "about")), small: true)
                    ReaderField(keys: Self.readerKeys(g))
                }
            }
            KButton(L("Dialogue only"), full: false) {
                for g in gs { setGroup(g, false) }
                let more = moreOpts()
                for opt in options {
                    let id = Cfg.s(opt, "id")
                    more[id] = false
                    m.cfg.setShown(kind: "page", id: id, on: false)
                }
                m.cfg.touched("profile_opts")
            }
            .padding(.top, 12)
            Muted(L("Turns off everything here except the dialogue and subtitles."), small: true).padding(.top, 6)
        }
        .padding(.top, 12)
    }

    /** a script's words: plain, or one per interface language */
    private func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let o = v as? NSDictionary {
            let s = Cfg.s(o, I18n.code)
            if !s.isEmpty { return s }
            let en = Cfg.s(o, "en")
            if !en.isEmpty { return en }
            return (o.allValues.first as? String) ?? ""
        }
        return ""
    }

    private var fontsCard: some View {
        let cfg = m.cfg
        let o = cfg.profileOpts()
        let fonts = Fonts.options(core: m.core?.engine.fontList() ?? [], withDefault: nil)
        return Card(pad: 12) {
            Field(label: L("Title font")) {
                Select(options: fonts, value: Cfg.s(o, "title_font", "Lalezar")) { o["title_font"] = $0; cfg.touched("profile_opts") }
            }
            Field(label: L("Reason and button font")) {
                Select(options: fonts, value: Cfg.s(o, "text_font", "Tajawal")) { o["text_font"] = $0; cfg.touched("profile_opts") }
            }
        }
        .disabled(cfg.locked())
        .padding(.top, 10)
    }
}

/**
 * The text reader for one item's things ("area:<id>", "page:<switch id>", "chat", "bubble"): the phone's reader or
 * PaddleOCR, saved in config.json's `readers`. Nothing where this build has only the phone's reader.
 */
struct ReaderField: View {
    @EnvironmentObject var m: AppModel
    let keys: [String]

    var body: some View {
        if let r = Schema.readers, let first = keys.first {
            let paddle = ((r["paddle_by_default"] as? NSArray) ?? []).compactMap { $0 as? String }
            let chosen = (m.cfg.c["readers"] as? NSDictionary)?[first] as? String
            let cur = (chosen?.isEmpty == false ? chosen : nil) ?? (paddle.contains(first) ? "paddle" : "system")
            Field(label: L(Cfg.s(r, "label"))) {
                Select(options: Schema.options(r["options"] as? NSArray), value: cur) { v in
                    let all = (m.cfg.c["readers"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary ?? NSMutableDictionary()
                    for k in keys { all[k] = v }
                    m.cfg.c["readers"] = all
                    m.cfg.touched("readers")
                }
            }
        }
    }
}
