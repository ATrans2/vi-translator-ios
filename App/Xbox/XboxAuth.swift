import Foundation
import Security

/** One secret in the iOS Keychain (this device only, readable once the phone was unlocked after a restart). */
enum Keychain {
    private static let service = "app.vitranslator.xbox"

    static func get(_ account: String) -> String? {
        let q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ account: String, _ value: String?) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
        guard let value else { return }
        var add = q
        add[kSecValueData] = Data(value.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let st = SecItemAdd(add as CFDictionary, nil)
        if st != errSecSuccess { NSLog("Keychain: not saved (\(st))") }
    }
}

/** Something that went wrong, in words for the user. */
struct XboxFailure: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/** A blocking call to the shared core (it waits on Microsoft's servers) off Swift's own threads. */
func offThread<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in
        DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result { try work() }) }
    }
}

/**
 * Signing in to Xbox without a password page in the app: Microsoft's device code (the user types a
 * short code at microsoft.com/link on any device), as xbox.com's own client and the open-source Xbox
 * players (XStreaming, Greenlight) do. The sign-in itself, and the Xbox tokens made from it when a
 * stream starts, are the shared core's (as the desktop's and the Android app's); the app keeps only
 * Microsoft's refresh token, in the Keychain.
 */
enum XboxAuth {
    struct DeviceCode: Equatable {
        let deviceCode: String
        let userCode: String
        let verificationUri: String
        let interval: Int
        let expiresAt: Date
    }

    /** A new code for the user to type. */
    static func requestCode() async throws -> DeviceCode {
        let c = try await offThread { try xboxRequestCode() }
        return DeviceCode(deviceCode: c.deviceCode, userCode: c.userCode, verificationUri: c.verificationUri,
                          interval: Int(c.intervalS), expiresAt: Date().addingTimeInterval(Double(c.expiresInS)))
    }

    /** How a wait for the code's sign-in ended. */
    enum SignIn: Equatable {
        case done
        case cancelled
        /** Microsoft's reason ("expired_token", "access_denied" …; "expired_token" too when the code ran out here) */
        case failed(reason: String)
    }

    /**
     * Waits for the user to enter [dc] (polling as Microsoft asks, RFC 8628) until signed in, the code
     * expired or was refused (Microsoft's reason), or the task is cancelled. A failed ask (no network
     * for a moment, a server hiccup) keeps the wait going: only Microsoft's own refusal ends it.
     */
    static func waitForSignIn(_ dc: DeviceCode) async -> SignIn {
        var interval = dc.interval
        while Date() < dc.expiresAt {
            if Task.isCancelled { return .cancelled }
            try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            if Task.isCancelled { return .cancelled }
            do {
                switch try await offThread({ try xboxPollCode(deviceCode: dc.deviceCode) }) {
                case .pending: continue
                case .slowDown: interval += 5
                case let .done(refreshToken):
                    keep(refreshToken)
                    return .done
                case let .failed(reason): return .failed(reason: reason)
                }
            } catch {
                // (no network for a moment: keep waiting)
            }
        }
        return Task.isCancelled ? .cancelled : .failed(reason: "expired_token")
    }

    static var signedIn: Bool { Keychain.get("refresh") != nil }

    /** the account as the core keeps it while the app runs (made from the refresh token) */
    private static let lock = NSLock()
    private static var current: XboxAccount?

    /** Forget the sign-in (and the console chosen with it). */
    static func signOut() {
        Keychain.set("refresh", nil)
        lock.lock()
        current = nil
        lock.unlock()
        XboxConsole.saved = nil
    }

    private static func keep(_ refresh: String) {
        Keychain.set("refresh", refresh)
        lock.lock()
        current = nil
        lock.unlock()
    }

    /** Microsoft may give a new refresh token with each refresh: the old one then stops working. */
    private final class Keep: XboxTokenListener {
        func onRefreshToken(refreshToken: String) { Keychain.set("refresh", refreshToken) }
    }

    /** The signed-in account; `XboxError.SignedOut` if none. */
    static func account() throws -> XboxAccount {
        lock.lock()
        defer { lock.unlock() }
        if let a = current { return a }
        guard let refresh = Keychain.get("refresh") else { throw XboxError.SignedOut }
        let a = XboxAccount(refreshToken: refresh, listener: Keep())
        current = a
        return a
    }

    /** The consoles the account can stream from. A sign-in Microsoft no longer takes is forgotten. */
    static func consoles() async throws -> [XboxConsole] {
        do {
            let a = try account()
            return try await offThread { try a.consoles() }.map { XboxConsole(serverId: $0.id, name: $0.name, type: $0.kind, powerState: $0.power) }
        } catch XboxError.SignedOut {
            signOut()
            throw XboxError.SignedOut
        }
    }

    /** What went wrong with Microsoft, in words (the core's own errors read as such). */
    static func say(_ e: Error) -> String {
        if case let XboxError.Failed(reason) = e { return reason }
        return e.localizedDescription
    }
}
