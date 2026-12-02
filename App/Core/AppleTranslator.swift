import Foundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/**
 * The free local translator on iOS: Apple's on-device translation (the Translation framework),
 * English to the player's language, offline once that language is downloaded (Settings ›
 * Apps › Translate, or the Translator screen's button). The core's "local" translation service calls
 * it for the lines the reviewed memory doesn't know, a sentence at a time, from its translating thread.
 * A session made outside a view needs iOS 26 (TranslationSession(installedSource:target:)); older
 * iOS says so.
 */
final class AppleTranslator: DeviceTranslator, @unchecked Sendable {
    /** Apple's language for one of the core's codes ("es-MX" is Spanish, "zh-Hans" stays as it is) */
    static func language(_ code: String) -> Locale.Language {
        switch code {
        case "es-ES", "es-MX": return Locale.Language(identifier: "es")
        default: return Locale.Language(identifier: code)
        }
    }

    static var supported: Bool {
        #if canImport(Translation) && compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    func translate(text: String, lang: String) -> DeviceTranslation {
        #if canImport(Translation) && compiler(>=6.2)
        // (on the core's translating thread, which has no autorelease pool: what a translation leaves is freed here)
        if #available(iOS 26.0, *) { return autoreleasepool { AppleMT.translate(text, lang) } }
        #endif
        return DeviceTranslation(text: "", error: L("The free local translator needs iOS 26 or newer: choose another translation service."))
    }
}

#if canImport(Translation) && compiler(>=6.2)
@available(iOS 26.0, *)
enum AppleMT {
    private static let english = Locale.Language(identifier: "en")
    private static var sessions: [String: TranslationSession] = [:]
    private static let lock = NSLock()

    enum State { case unsupported, missing, ready }

    /** Whether [code]'s language is on this phone, can be downloaded, or isn't offered at all. */
    static func state(_ code: String) async -> State {
        switch await LanguageAvailability().status(from: english, to: AppleTranslator.language(code)) {
        case .installed: return .ready
        case .supported: return .missing
        default: return .unsupported
        }
    }

    private static func session(_ code: String) -> TranslationSession {
        lock.lock()
        defer { lock.unlock() }
        if let s = sessions[code] { return s }
        let s = TranslationSession(installedSource: english, target: AppleTranslator.language(code))
        sessions[code] = s
        return s
    }

    /** Blocking (the core's translating thread): [text] in [code]'s language, or why not. */
    static func translate(_ text: String, _ code: String) -> DeviceTranslation {
        let done = DispatchSemaphore(value: 0)
        var out = DeviceTranslation(text: "", error: "timed out")
        Task.detached(priority: .utility) {
            defer { done.signal() }
            let name = VITranslator.languages().first { $0.code == code }.map { $0.native.isEmpty ? $0.name : $0.native } ?? code
            switch await state(code) {
            case .unsupported:
                out = DeviceTranslation(text: "", error: L("The free local translator has no {lang}: choose another translation service.", ("lang", name)))
            case .missing:
                out = DeviceTranslation(text: "", error: L("The language isn't on this phone yet: open Translator to download it."))
            case .ready:
                do {
                    let r = try await session(code).translate(text)
                    out = DeviceTranslation(text: r.targetText, error: nil)
                } catch {
                    out = DeviceTranslation(text: "", error: error.localizedDescription)
                }
            }
        }
        _ = done.wait(timeout: .now() + 30)
        return out
    }
}
#endif

/**
 * The free local translator's language on the Translator screen: on this phone, a button to
 * download it (Apple's own download sheet, through a view's translation task), downloading, or
 * why it can't be used (older iOS, a language Apple doesn't offer).
 */
struct LocalTranslatorStatus: View {
    @Environment(\.kit) var k
    let code: String
    let name: String

    var body: some View {
        #if canImport(Translation) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            LocalTranslatorStatus26(code: code, name: name)
        } else {
            Callout(L("The free local translator needs iOS 26 or newer: choose another translation service."), k.warn)
        }
        #else
        Callout(L("The free local translator needs iOS 26 or newer: choose another translation service."), k.warn)
        #endif
    }
}

#if canImport(Translation) && compiler(>=6.2)
@available(iOS 26.0, *)
private struct LocalTranslatorStatus26: View {
    @Environment(\.kit) var k
    let code: String
    let name: String
    @State private var state: AppleMT.State?
    @State private var config: TranslationSession.Configuration?
    @State private var downloading = false
    @State private var failed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch state {
            case .ready:
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").foregroundColor(k.ok)
                    Text(L("{lang} is on this phone: it translates offline.", ("lang", name))).font(k.font(k.base - 0.5, .bold)).foregroundColor(k.ok)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14).fill(k.ok.opacity(0.1)))
            case .unsupported:
                Callout(L("The free local translator has no {lang}: choose another translation service.", ("lang", name)), k.warn)
            case .missing:
                if downloading {
                    HStack(spacing: 12) {
                        ProgressView().tint(k.accentUi)
                        Text(L("Downloading {lang} for the free local translator…", ("lang", name))).font(k.font(k.base - 0.5, .bold)).foregroundColor(k.text)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14).fill(k.panel2))
                } else {
                    if let failed { Callout(L("{lang} couldn't be downloaded: {e}", ("lang", name), ("e", failed)), k.err) }
                    KButton(L("Download {lang}", ("lang", name)), primary: true) {
                        failed = nil
                        downloading = true
                        // (Apple's download sheet, then the language is on the phone)
                        if config == nil {
                            config = TranslationSession.Configuration(source: Locale.Language(identifier: "en"), target: AppleTranslator.language(code))
                        } else {
                            config?.invalidate()
                        }
                    }
                }
            case nil:
                ProgressView().tint(k.accentUi)
            }
        }
        .task(id: code) { state = await AppleMT.state(code) }
        .translationTask(config) { session in
            do {
                try await session.prepareTranslation()
            } catch {
                failed = error.localizedDescription
            }
            downloading = false
            state = await AppleMT.state(code)
        }
    }
}
#endif
