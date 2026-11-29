import XCTest
@testable import VITranslator

/** Connecting again when the console's stream drops by itself (AppModel, Reconnect, PsStream). */
final class ReconnectTests: XCTestCase {
    func testADroppedStreamIsConnectedAgainAFewTimes() {
        var r = Reconnect()
        r.streaming(at: 0)
        XCTAssertTrue(r.shouldRetry(dropped: true, wasStreaming: true, at: 10))
        // (the reconnection couldn't connect yet: tried again, it was a reconnection)
        XCTAssertTrue(r.shouldRetry(dropped: true, wasStreaming: false, at: 13))
        XCTAssertTrue(r.shouldRetry(dropped: true, wasStreaming: false, at: 16))
        XCTAssertFalse(r.shouldRetry(dropped: true, wasStreaming: false, at: 19), "gives up after \(Reconnect.tries)")
    }

    func testOnlyALostConnectionAfterThePictureIsTriedAgain() {
        var r = Reconnect()
        XCTAssertFalse(r.shouldRetry(dropped: true, wasStreaming: false, at: 0), "a first start that never streamed")
        r.streaming(at: 0)
        XCTAssertFalse(r.shouldRetry(dropped: false, wasStreaming: true, at: 5), "ended on purpose (refused, stopped, shut down)")
        XCTAssertEqual(r.used, 0)
    }

    func testTheCountStartsOverOnceTheStreamRanAWhile() {
        var r = Reconnect()
        r.streaming(at: 0)
        for t in 1...Reconnect.tries {
            XCTAssertTrue(r.shouldRetry(dropped: true, wasStreaming: true, at: Double(t)))
            r.streaming(at: Double(t))
        }
        // (streamed long enough since the last drop: three more)
        r.streaming(at: 100)
        XCTAssertTrue(r.shouldRetry(dropped: true, wasStreaming: true, at: 100 + Reconnect.stableAfter))
        r.reset()
        XCTAssertEqual(r.used, 0)
    }

    func testThePs5sQuitReasonsThatMeanTheNetworkLostIt() {
        // ChiakiQuitReason: 7 CTRL_UNKNOWN, 10 STREAM_CONNECTION_UNKNOWN (no answer in time) …
        for lost: Int32 in [2, 7, 8, 10] { XCTAssertTrue(PsStream.lostConnection(lost), "\(lost)") }
        // … not 1 STOPPED, 4 in use elsewhere, 11 the PS5 disconnected, 12 it shut down
        for kept: Int32 in [0, 1, 3, 4, 5, 6, 9, 11, 12, 13] { XCTAssertFalse(PsStream.lostConnection(kept), "\(kept)") }
        // (the numbers are chiaki's: its words for them)
        XCTAssertEqual(PsStream.quitReasonWords(10), "Unknown Error in Stream Connection")
        XCTAssertEqual(PsStream.quitReasonWords(7), "Unknown Ctrl Error")
        XCTAssertEqual(PsStream.quitReasonWords(11), "Remote has disconnected from Stream Connection")
    }

    func testARefusedSessionRequestIsNotALostConnection() {
        // (2: SESSION_REQUEST_UNKNOWN, chiaki's words for most refusals)
        XCTAssertEqual(PsStream.quitReasonWords(2), "Unknown Session Request Error")
        XCTAssertTrue(PsStream.lostConnection(2, .noAnswer))
        XCTAssertTrue(PsStream.lostConnection(2, .noReply))
        for refused: PsRequestFailure in [.notRegistered, .badAccount, .refused("0x80108bff")] {
            XCTAssertFalse(PsStream.lostConnection(2, refused), "\(refused)")
        }
    }

    func testTheSessionRequestFailuresFromTheShim() {
        // (VIT_PS_SR_*: 1 no answer, 3 in use, 6 not registered, 7 bad account, 8 refused)
        XCTAssertEqual(PsRequestFailure.of(1, code: nil), .noAnswer)
        XCTAssertEqual(PsRequestFailure.of(3, code: "0x80108b10"), .inUse)
        XCTAssertEqual(PsRequestFailure.of(6, code: "0x80108b09"), .notRegistered)
        XCTAssertEqual(PsRequestFailure.of(7, code: "0x80108b02"), .badAccount)
        XCTAssertEqual(PsRequestFailure.of(8, code: "0x80108bff"), .refused("0x80108bff"))
        // (no log line read: chiaki's own reasons)
        XCTAssertEqual(PsRequestFailure.of(quitReason: 3), .noAnswer)
        XCTAssertEqual(PsRequestFailure.of(quitReason: 4), .inUse)
        XCTAssertEqual(PsRequestFailure.of(quitReason: 6), .version)
        XCTAssertTrue(PsRequestFailure.refused("0x80108bff").short.contains("0x80108bff"))
    }

    func testAConsoleFoundIsTheLinkedOneByItsMac() {
        let c = PsConsole(host: "192.168.1.20", nickname: "PS5-458", mac: Data([0xa1, 0xb2, 0xc3, 0x04, 0x05, 0x06]),
                          registKey: Data(count: 16), rpKey: Data(count: 16))
        XCTAssertTrue(PsHost(addr: "192.168.1.31", name: "PS5-458", standby: false, ps5: true, hostId: "A1B2C3040506").isConsole(c))
        XCTAssertFalse(PsHost(addr: "192.168.1.32", name: "PS5-458", standby: false, ps5: true, hostId: "A1B2C3040507").isConsole(c))
        // (no MAC kept: by its name)
        var noMac = c
        noMac.mac = Data(count: 6)
        XCTAssertTrue(PsHost(addr: "192.168.1.31", name: "PS5-458", standby: false, ps5: true).isConsole(noMac))
    }
}
