import XCTest
@testable import VITranslator

/**
 * The Xbox client's messages as the app gets them from the shared core (Teredo, the candidates and
 * the session's steps are tested in the core itself): the input packets and the greetings.
 */
final class XboxTests: XCTestCase {
    func testInputPackets() {
        let meta = xboxClientMetadata(seq: 0, ms: 12.5)
        XCTAssertEqual(meta.count, 15)
        XCTAssertEqual(meta[0], 8)
        XCTAssertEqual(meta[1], 0)
        let m = xboxMetadata(seq: 7, ms: 1000, epochMs: 0x01020304)
        XCTAssertEqual(m.count, 43)
        XCTAssertEqual(Array(m[0..<2]), [1, 0])
        XCTAssertEqual(Array(m[2..<6]), [7, 0, 0, 0])
        XCTAssertEqual(m[14], 1)
        XCTAssertEqual(Array(m[15..<19]), [4, 3, 2, 1])
        XCTAssertEqual(Array(m[19..<23]), [0xe8, 0x03, 0, 0])
    }

    /** The greetings are JSON messages numbered on from the app's count, their content a JSON string. */
    func testGreetings() throws {
        let g = xboxGreetings(installId: "x", firstCv: 2)
        XCTAssertEqual(g.count, 6)
        for (i, text) in g.enumerated() {
            let o = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertTrue((o["target"] as? String)?.hasPrefix("/streaming/") == true)
            XCTAssertEqual(o["cv"] as? String, String(i + 2))
            XCTAssertNotNil(o["content"] as? String)
        }
        XCTAssertTrue(g[0].contains("[10,19,31,27,32,-44,40,41,-43]"))
        XCTAssertTrue(xboxIsHandshakeAck(text: #"{"type":"HandshakeAck"}"#))
        XCTAssertTrue(xboxStereo(sdp: "a=fmtp:111 useinbandfec=1").hasSuffix("useinbandfec=1;stereo=1"))
    }

    func testRefusals() {
        XCTAssertEqual(xboxRefusal(detail: "The user has disabled streaming"), .remoteFeaturesOff)
        XCTAssertEqual(xboxRefusal(detail: nil), .other)
    }
}
