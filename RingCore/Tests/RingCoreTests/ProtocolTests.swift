import XCTest
@testable import RingCore

final class ProtocolTests: XCTestCase {
    private func values(_ tag: UInt8, _ body: String) -> [Metric: Double] {
        let event = RingEvent(tag: tag, tick: 100, body: hex(body))
        return Dictionary(uniqueKeysWithValues: Decoder.samples(from: event).map { ($0.metric, $0.value) })
    }

    func testCommandsMatchKnownBytes() {
        XCTAssertEqual(Command.events(from: 0, limit: 8), hex("10090000000008ffffffff"))
        XCTAssertEqual(Command.setTime(unix: 1_700_000_000, utcOffsetSeconds: 3600), hex("120900f153650000000002"))
        XCTAssertEqual(Command.setTime(unix: 0, utcOffsetSeconds: -5 * 3600).last, UInt8(bitPattern: -10))
        XCTAssertEqual(Command.battery, hex("0c00"))
    }

    func testParsesSeveralPacketsAndDropsTruncatedTail() {
        let packets = Packet.parse(hex("0d0639000000360f290100") + [0x43, 0x08, 0x01])
        XCTAssertEqual(packets.map(\.tag), [0x0d, 0x29])
        XCTAssertEqual(Packet.parse([0x43]), [])
    }

    func testFirmwareReply() {
        let info = RingInfo(Packet.parse(hex("091202000003040301000105000cffeeddccbbaa"))[0])
        XCTAssertEqual(info?.firmware, "3.4.3")
        XCTAssertEqual(info?.address, "aa:bb:cc:dd:ee:ff")
    }

    func testDecodesCapturedBodies() {
        // Bytes captured from real rings by the open_oura project.
        XCTAssertEqual(values(0x80, "9d09940b9d0d9a099a09a62e946e")[.heartRate]!, 48.6, accuracy: 1.5)
        XCTAssertEqual(values(0x46, "1c0dec0b8d0aa90e1f0dae0c9c0c")[.temperature]!, 33.56, accuracy: 0.001)
        XCTAssertEqual(values(0x76, "74376100e6366500")[.timeInBed]!, 7.28, accuracy: 0.01)
    }

    func testDecodesSyntheticBodies() {
        let sleep = values(0x6a, "68fd10087064030100 80".replacingOccurrences(of: " ", with: ""))
        XCTAssertEqual(sleep, [.sleepingHeartRate: 52, .breathing: 14])
        XCTAssertEqual(values(0x5d, "3c283e2d3a32"), [.hrv: 45])
        // 2.9, 3.0, 12.8 and 1.0 MET: two active minutes.
        XCTAssertEqual(values(0x50, "001d1e800a"), [.activeMinutes: 2])
        XCTAssertEqual(values(0x6f, "0061635fff"), [.bloodOxygen: 97])
    }

    func testPackedIntervals() {
        // Six beats of exactly 1000 ms: 125 << 3, low bits zero.
        XCTAssertEqual(values(0x60, "7d7d7d7d7d7d0000000000000000"), [.heartRate: 60])
        // Low bits land on the right beat: every beat becomes 1007 ms.
        XCTAssertEqual(
            values(0x60, "7d7d7d7d7d7d010101010101fff0")[.heartRate]!, 60_000.0 / 1007, accuracy: 0.001)
    }

    func testMalformedBodiesYieldNothing() {
        for tag in UInt8.min...UInt8.max {
            for length in 0...20 {
                for fill in [UInt8(0), 0x7f, 0xff] {
                    let event = RingEvent(tag: tag, tick: 1, body: Array(repeating: fill, count: length))
                    for sample in Decoder.samples(from: event) { XCTAssertTrue(sample.value.isFinite) }
                }
            }
        }
        XCTAssertEqual(values(0x46, "c409"), [:], "25 °C is a ring on the table, not on a finger")
        XCTAssertEqual(values(0x76, "0a00000005000000"), [:])
    }

    func testLiveBeat() {
        let beat = Packet(tag: 0x2f, payload: [0x28, 2, 0, 0, 0, 0, 0xe8, 0x13])
        XCTAssertEqual(LiveBeat.bpm(beat), 60)
        XCTAssertNil(LiveBeat.bpm(Packet(tag: 0x2f, payload: [0x28, 2, 0, 0, 0, 0, 0xe8, 0x03])), "invalid beat")
    }

    #if canImport(CommonCrypto)
    func testLoginCipher() throws {
        XCTAssertEqual(
            try RingCipher.response(
                nonce: hex("0e2d6a0a08c99b4365f458e6e97382"), key: hex("4431967d8bacc2659743142b68391d9a")),
            hex("a38a8772d3acb6db5c2b516dd56987c8"))
    }
    #endif
}
