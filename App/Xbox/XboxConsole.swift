import Foundation

/**
 * An Xbox the account can stream from. The account's list and a stream session's steps on
 * Microsoft's servers ("xHome") are the shared core's (`XboxAccount.consoles`, `XboxSession`).
 */
struct XboxConsole: Equatable {
    let serverId: String
    let name: String
    let type: String
    let powerState: String

    var asleep: Bool { ["connectedstandby", "off"].contains(powerState.lowercased()) }
    var title: String { name.isEmpty ? serverId : name }

    private static let d = UserDefaults.standard

    /** The console chosen in Setup (kept with the sign-in; signing out forgets it). */
    static var saved: XboxConsole? {
        get {
            guard let id = d.string(forKey: "xbox_console_id") else { return nil }
            return XboxConsole(serverId: id, name: d.string(forKey: "xbox_console_name") ?? "", type: d.string(forKey: "xbox_console_type") ?? "", powerState: "")
        }
        set {
            d.set(newValue?.serverId, forKey: "xbox_console_id")
            d.set(newValue?.name, forKey: "xbox_console_name")
            d.set(newValue?.type, forKey: "xbox_console_type")
        }
    }
}
