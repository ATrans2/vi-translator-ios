import Foundation

/**
 * When the console's stream drops by itself (the home network lost the console for a moment), the
 * app connects again on its own instead of stopping: a few times in a row at most, and the count
 * starts over once the stream has run for a while. Stopped by the user, refused by the console, or
 * ended by it on purpose, the stream stays stopped.
 */
struct Reconnect {
    /** reconnections in a row before giving up */
    static let tries = 3
    /** streaming this long counts as stable again (the count starts over) */
    static let stableAfter: TimeInterval = 60
    /** the wait before connecting again */
    static let delay: TimeInterval = 3

    private(set) var used = 0
    private var streamingSince: TimeInterval?

    /** The stream shows the game (now). */
    mutating func streaming(at now: TimeInterval) {
        streamingSince = now
    }

    /**
     * The stream ended: true when it should be connected again now ([dropped]: the connection was
     * lost rather than ended on purpose; [wasStreaming]: it had shown the game). A first start that
     * never showed the game isn't tried again (wrong console, PS5 off: the user sees why); a
     * reconnection that couldn't connect yet is, up to [tries].
     */
    mutating func shouldRetry(dropped: Bool, wasStreaming: Bool, at now: TimeInterval) -> Bool {
        if let since = streamingSince, now - since >= Self.stableAfter { used = 0 }
        streamingSince = nil
        guard dropped, wasStreaming || used > 0, used < Self.tries else { return false }
        used += 1
        return true
    }

    /** Started or stopped by the user: a fresh count. */
    mutating func reset() {
        used = 0
        streamingSince = nil
    }
}
