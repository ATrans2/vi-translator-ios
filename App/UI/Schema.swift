import SwiftUI

/**
 * The settings menus as the shared core describes them for every app (settingsSchema: its
 * settings_schema.rs), as the Android app's Schema: which settings each menu has, each one's
 * control, range, choices, default and English words, and the lists the menus choose from (the
 * translation services, a read area's placements, the fonts …). The screens draw them in this app's
 * look with SchemaItem; what only the phone does (the console, the TVs) stays in the screens.
 */
enum Schema {
    private static let json: NSDictionary = Cfg.parse(settingsSchema(platform: "ios"))

    /** A section's items ("timing", "style", "fx", "engine_fields", "snapshot", "preview", "sharing"). */
    static func items(_ section: String) -> [NSDictionary] {
        let secs = (json["sections"] as? NSArray)?.compactMap { $0 as? NSDictionary } ?? []
        return (secs.first { Cfg.s($0, "id") == section }?["items"] as? NSArray)?.compactMap { $0 as? NSDictionary } ?? []
    }

    /** A section's title (English: the phrase key), nil when the core has no such section. */
    static func title(_ section: String) -> String? {
        let secs = (json["sections"] as? NSArray)?.compactMap { $0 as? NSDictionary } ?? []
        return secs.first { Cfg.s($0, "id") == section }.map { Cfg.s($0, "title") }
    }

    static func item(_ section: String, _ key: String) -> NSDictionary? { items(section).first { Cfg.s($0, "key") == key } }

    /** One of the lists ("engines", "fonts", "snap_services", "content_groups" …). */
    static func list(_ name: String) -> [NSDictionary] { (json[name] as? NSArray)?.compactMap { $0 as? NSDictionary } ?? [] }

    /** A list of choices ("placements", "text_pos" …), each label in the interface's language. */
    static func options(_ name: String) -> [(String, String)] { options(json[name] as? NSArray) }

    static func options(_ a: NSArray?) -> [(String, String)] {
        (a ?? []).compactMap { $0 as? NSDictionary }.map { (text($0["value"]), L(Cfg.s($0, "label"))) }
    }

    static func obj(_ name: String) -> NSDictionary { json[name] as? NSDictionary ?? NSDictionary() }

    /** Each read area's and game page's text reader: its label, choices, what's read with PaddleOCR unless chosen
     *  (nil: this build has only the phone's reader). */
    static var readers: NSDictionary? { json["readers"] as? NSDictionary }

    static func strings(_ name: String) -> [String] { (json[name] as? NSArray)?.compactMap { $0 as? String } ?? [] }

    /** A JSON value as the schema's choices and conditions compare them ("true", "150", "ar"). */
    static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            let d = n.doubleValue
            return d == d.rounded() ? String(Int64(d)) : String(d)
        }
        return ""
    }

    /** An item's conditions (`when`, `enabled_when`: each `{key, in}` holds) against the values [get] gives. */
    static func holds(_ conds: NSArray?, _ get: (String) -> Any?) -> Bool {
        for case let c as NSDictionary in conds ?? [] {
            guard let any = c["in"] as? NSArray else { continue }
            let v = text(get(Cfg.s(c, "key")))
            if !any.contains(where: { text($0) == v }) { return false }
        }
        return true
    }

    /** A translation service's name as the menus show it (its id when the core doesn't know it). */
    static func engineName(_ id: String) -> String {
        list("engines").first { Cfg.s($0, "id") == id }.map { L(Cfg.s($0, "name")) } ?? id
    }
}

/**
 * One item of the core's settings schema as this app's control: a switch, a slider, a choice, a text
 * field or a colour, with its words and note. [value] is its value (nil: the item's default);
 * [changed] takes a change (numbers whole when the slider's steps are, else to two decimals).
 */
struct SchemaItem: View {
    let item: NSDictionary
    let value: Any?
    let changed: (String, Any) -> Void

    var body: some View {
        let key = Cfg.s(item, "key")
        let label = L(Cfg.s(item, "label"))
        let helpEn = Cfg.s(item, "help")
        let help: String? = helpEn.isEmpty ? nil : L(helpEn)
        // (an empty choice is the item's default too: the text readers' "")
        let v: Any? = value == nil || value is NSNull || (value as? String) == "" ? item["default"] : value
        switch Cfg.s(item, "kind") {
        case "check":
            VStack(alignment: .leading, spacing: 0) {
                Check(label: label, on: (v as? NSNumber)?.boolValue ?? false) { changed(key, $0) }
                if let help { Muted(help, small: true) }
            }
        case "range", "size":
            let min = Cfg.d(item, "min"), max = Cfg.d(item, "max", 1), step = Cfg.d(item, "step", 1)
            let whole = step == step.rounded() && min == min.rounded()
            let unit = Cfg.s(item, "unit").isEmpty ? "" : " " + Cfg.s(item, "unit")
            Field(label: label, help: help) {
                KSlider(range: min...max, step: step, value: (v as? NSNumber)?.doubleValue ?? min,
                        format: { whole ? "\(Int($0.rounded()))\(unit)" : String(format: "%.2f", $0) + unit }) { x in
                    changed(key, whole ? Int(x.rounded()) as Any : ((x * 100).rounded() / 100) as Any)
                }
            }
        case "select":
            let raw = (item["options"] as? NSArray)?.compactMap { $0 as? NSDictionary } ?? []
            Field(label: label, help: help) {
                Select(options: Schema.options(item["options"] as? NSArray), value: Schema.text(v)) { s in
                    // (the choice as the schema has it: a number stays a number)
                    changed(key, raw.first { Schema.text($0["value"]) == s }?["value"] ?? s)
                }
            }
        case "color":
            Field(label: label, help: help) { ColorPick(value: (v as? String) ?? "#ffffff") { changed(key, $0) } }
        case "textarea":
            Field(label: label, help: help) {
                NotesInput(value: (v as? String) ?? "", maxLen: item["max_len"] as? Int) { changed(key, $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        case "text", "password":
            Field(label: label, help: help) {
                KInput(value: (v as? String) ?? "", placeholder: Cfg.s(item, "placeholder"), secure: Cfg.s(item, "kind") == "password", ltr: true) {
                    changed(key, $0.trimmingCharacters(in: .whitespaces))
                }
            }
        default:
            EmptyView()
        }
    }
}

/** Several lines the player writes (in their own language), saved as they are typed. */
struct NotesInput: View {
    @Environment(\.kit) var k
    let value: String
    var maxLen: Int?
    let changed: (String) -> Void
    @State private var text: String?

    var body: some View {
        TextField("", text: Binding(get: { text ?? value }, set: { typed in
            let t = maxLen.map { n in String(typed.prefix(n)) } ?? typed
            text = t
            changed(t)
        }), axis: .vertical)
            .lineLimit(3...8)
            .font(k.font(k.base))
            .foregroundColor(k.text)
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 9).fill(k.panel2))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(k.line, lineWidth: 1))
    }
}

/**
 * A section's items for config.json's settings, those whose `when` holds, each drawn and saved
 * straight to the settings (a setting that doesn't apply now, `enabled_when`, greyed out).
 */
struct ConfigItems: View {
    @EnvironmentObject var m: AppModel
    let section: String
    /** keys of the section not drawn here (another app's, or another console's) */
    var except: Set<String> = []

    var body: some View {
        let cfg = m.cfg
        let get: (String) -> Any? = { k in cfg.value(k) ?? Schema.item(section, k)?["default"] }
        ForEach(Schema.items(section).map { Cfg.s($0, "key") }.filter { !except.contains($0) }, id: \.self) { key in
            if let i = Schema.item(section, key), Schema.holds(i["when"] as? NSArray, get) {
                SchemaItem(item: i, value: cfg.value(key)) { k, v in cfg.put(k, v) }
                    .disabled(!Schema.holds(i["enabled_when"] as? NSArray, get))
            }
        }
    }
}
