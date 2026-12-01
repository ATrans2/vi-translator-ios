import AVFoundation
import SwiftUI

/**
 * Source: where the picture comes from, as in the Android app. The desktop picks a window, a capture
 * card or OBS; the phone reads the console itself: a PS5 (PS Remote Play, set up once: sign in to PSN
 * for the account ID, find it, the PIN it shows) or an Xbox (the app's own Remote Play client, signed in
 * with a code, the console chosen once; or Microsoft's web player: XboxLinkView); an iPad with
 * USB-C also reads a capture card (CaptureCard). Then Timing.
 */
struct SourcePanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.kit) var k
    @State private var console = Prefs.console
    @State private var cards: [CaptureCard.Card] = []
    @State private var cardId = Prefs.captureCard
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(L("Source"), sub: L("Where the app reads the game's picture from"))
            // (the consoles as tiles; what the chosen one does under them)
            HStack(spacing: 10) {
                consoleTile("ps5", Icon.source, "PlayStation 5")
                consoleTile("xbox", Icon.tv, "Xbox")
                if CaptureCard.supported { consoleTile("capture", Icon.capture, L("Capture card")) }
            }
            Muted(about, small: true).padding(.top, 12).padding(.horizontal, 4)
            if !CaptureCard.supported {
                Muted(L("Capture cards work on an iPad with USB-C (iPadOS 17 or newer)."), small: true).padding(.top, 6).padding(.horizontal, 4)
            }
            if console == "ps5" { Ps5LinkView() }
            if console == "xbox" { XboxLinkView() }
            if console == "capture" && CaptureCard.supported { captureSetup }
            Group {
                if console == "ps5" || (console == "xbox" && !Prefs.xboxWebPlayer), !Schema.items("streaming").isEmpty {
                    Fold(id: "streaming", icon: "dot.radiowaves.left.and.right", title: L(Schema.title("streaming") ?? "Streaming")) {
                        StreamingSettings(console: console, titled: false)
                    }
                }
                Fold(id: "timing", icon: "arrow.triangle.2.circlepath", title: L("Timing")) { TimingForm() }
            }
        }
    }

    private var about: String {
        switch console {
        case "ps5": return L("PS Remote Play: the phone streams the PS5's picture to read it (no sound). Keep the phone on VI Translator while playing.")
        case "xbox": return Prefs.xboxWebPlayer ? L("Microsoft's Remote Play player, in the app. Keep the phone's screen on while playing.")
            : L("Xbox Remote Play: the phone streams the Xbox's picture to read it (no sound). Keep the phone on VI Translator while playing.")
        case "capture": return L("A USB capture card in the iPad's USB-C port, with the console's HDMI in it. Use a card with HDMI out (pass-through) so the TV keeps showing the game.")
        default: return L("The phone reads the game from your console over the home network; the TV keeps showing the console as usual. Only the translations go to the TV.")
        }
    }

    private func consoleTile(_ id: String, _ icon: String, _ name: String) -> some View {
        let on = console == id
        return Button {
            Prefs.console = id
            console = id
            m.rev += 1
        } label: {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 24, weight: .semibold)).foregroundColor(on ? k.orange : k.muted)
                Text(name).font(k.font(k.base - 0.5, .bold)).foregroundColor(on ? k.text : k.muted).lineLimit(2).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 6).padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 96)
            .background(RoundedRectangle(cornerRadius: 20).fill(on ? k.panel2 : k.panel))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(on ? k.accentUi : k.line, lineWidth: on ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("console-\(id)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /**
     * The capture card: the cards connected now (followed as they are plugged in and out), which one
     * is read, and the camera permission iPadOS asks for once (a capture card is an external camera
     * to it).
     */
    private var captureSetup: some View {
        let chosen = cards.first { $0.id == cardId } ?? cards.first
        return VStack(alignment: .leading, spacing: 4) {
            if cards.isEmpty {
                Callout(L("No capture card found: plug it into the iPad's USB-C port.")).padding(.top, 12)
            } else {
                LabelText(L("Capture card")).padding(.top, 14)
                ForEach(cards, id: \.id) { c in
                    Button {
                        Prefs.captureCard = c.id
                        cardId = c.id
                        m.rev += 1
                    } label: {
                        HStack {
                            Text(c.name).font(k.font(k.base)).foregroundColor(k.text)
                            Spacer()
                            Image(systemName: Icon.check).foregroundColor(c == chosen ? k.accentUi : .clear)
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
            if camera == .denied || camera == .restricted {
                Callout(CaptureCard.noPermission).padding(.top, 12)
                KButton(L("Open Settings"), icon: Icon.setup) {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }.padding(.top, 8)
            }
            LabelText(L("Connecting it")).padding(.top, 14)
            Muted("1. " + L("The console's HDMI into the card's HDMI in; the card's HDMI out into the TV."))
            Muted("2. " + L("The card's USB into the iPad's USB-C port (a USB-A card through a USB-C adapter or hub). A card that needs its own driver doesn't work: it must be a UVC (plug-and-play) card."))
            Muted("3. " + L("Play › Start translating: iPadOS asks once to let VI Translator use the card (as a camera)."))
            Callout(L("On the PS5, turn off HDCP (Settings › System › HDMI), or the card gets no picture.")).padding(.top, 12)
        }
        .onAppear(perform: refreshCards)
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refreshCards() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refreshCards() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refreshCards() }
    }

    private func refreshCards() {
        // (the notifications come on any thread)
        DispatchQueue.main.async {
            cards = CaptureCard.cards()
            camera = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }
}

/**
 * Streaming (the core's settings schema): how the console's stream is asked for, decoded and read,
 * for the PS5 and the app's own Xbox stream, each console's resolution with it (the same setting
 * as in its Setup above). The Xbox's picture is otherwise the console's choice (H.264, its frame
 * rate and bitrate): those items are the PS5's only.
 */
struct StreamingSettings: View {
    let console: String
    /** with its heading (else it's in a Fold that has it) */
    var titled = true

    static let psOnly: Set<String> = ["ps5_resolution", "stream_codec", "stream_fps", "stream_bitrate_kbps"]

    var body: some View {
        if (console == "ps5" || (console == "xbox" && !Prefs.xboxWebPlayer)) && !Schema.items("streaming").isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if titled { H3(L(Schema.title("streaming") ?? "Streaming")) }
                ConfigItems(section: "streaming", except: console == "ps5" ? ["xbox_resolution"] : StreamingSettings.psOnly)
            }
        }
    }
}

/** A section that opens and closes (Timing, Streaming): its name in a box, its settings under it while open (kept while the app runs). */
struct Fold<Content: View>: View {
    @Environment(\.kit) var k
    let id: String
    let icon: String
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var open = false

    var body: some View {
        Box(pad: 16) {
            Button {
                open.toggle()
                if open { FoldState.opened.insert(id) } else { FoldState.opened.remove(id) }
            } label: {
                HStack(spacing: 14) {
                    IconChip(name: icon, color: k.accentUi)
                    Text(title).font(k.font(k.base + 1.5, .heavy)).foregroundColor(k.text)
                    Spacer()
                    Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold)).foregroundColor(k.muted)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { content() }
        }
        .padding(.top, 14)
        .onAppear { open = FoldState.opened.contains(id) }
    }
}

enum FoldState {
    static var opened: Set<String> = []
}

/** The desktop's Timing form (the core's settings schema): what is read how often, and how long text must settle. */
struct TimingForm: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        let cfg = m.cfg
        let items = Schema.items("timing")
        // the timed ones: the game profile's timing unless the player chose their own (as the desktop)
        let timed = items.filter { Cfg.b($0, "timed") }.map { Cfg.s($0, "key") }
        let game = cfg.activeProfile()?["timing"] as? NSDictionary ?? NSDictionary()
        let gameHas = timed.contains { Cfg.d(game, $0) > 0 }
        func inUse(_ key: String) -> Double {
            cfg.bool("timing_custom") || Cfg.d(game, key) <= 0 ? cfg.num(key) : Cfg.d(game, key)
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(items.map { Cfg.s($0, "key") }, id: \.self) { key in
                if let i = Schema.item("timing", key) {
                    SchemaItem(item: i, value: timed.contains(key) ? inUse(key) : cfg.value(key)) { _, x in
                        if timed.contains(key) && !cfg.bool("timing_custom") {
                            for t in timed { cfg.c[t] = inUse(t) }
                            cfg.put("timing_custom", true)
                            for t in timed { cfg.touched(t) }
                        }
                        cfg.put(key, x)
                    }
                }
            }
            if gameHas && cfg.bool("timing_custom") {
                KButton(L("Use the game's timing")) { cfg.put("timing_custom", false) }.padding(.top, 12)
            }
        }
    }
}
