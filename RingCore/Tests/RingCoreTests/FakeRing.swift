import Foundation
@testable import RingCore

func hex(_ string: String) -> [UInt8] {
    stride(from: 0, to: string.count, by: 2).map { offset in
        let start = string.index(string.startIndex, offsetBy: offset)
        return UInt8(string[start..<string.index(start, offsetBy: 2)], radix: 16)!
    }
}

/// Stand-in for real AES so the login flow can run on Linux.
func fakeCipher(nonce: [UInt8], key: [UInt8]) -> [UInt8] {
    zip(nonce + [0], key).map { $0 ^ $1 }
}

/// Answers requests the way the protocol notes describe.
final class FakeRing: RingTransport {
    var key: [UInt8]?
    var events: [RingEvent] = []
    var sent: [[UInt8]] = []
    var batchSize = 255
    var dropAfterBatches = Int.max
    var declinesKey = false
    /// Extra events the ring records on every history request.
    var chatty = false
    private let nonce = [UInt8](1...15)

    func exchange(_ request: [UInt8], until isLast: @escaping (Packet) -> Bool) async throws -> [Packet] {
        sent.append(request)
        let replies = respond(to: Packet.parse(request)[0])
        guard replies.contains(where: isLast) else { throw RingError.interrupted }
        return replies
    }

    private func respond(to request: Packet) -> [Packet] {
        let p = request.payload
        switch request.tag {
        case 0x08: return Packet.parse(hex("091202000003040301000105000cffeeddccbbaa"))
        case 0x0c: return Packet.parse(hex("0d0659000001f00f"))
        case 0x12: return [Packet(tag: 0x13, payload: [0])]
        case 0x24:
            if key != nil || declinesKey { return [Packet(tag: 0x25, payload: [1])] }
            key = p
            return [Packet(tag: 0x25, payload: [0])]
        case 0x28: return [Packet(tag: 0x29, payload: [0])]
        case 0x2f where p[0] == 0x2b: return [Packet(tag: 0x2f, payload: [0x2c] + nonce)]
        case 0x2f where p[0] == 0x2d:
            let code: UInt8 = key.map { fakeCipher(nonce: nonce, key: $0) == Array(p[1...]) ? 0 : 1 } ?? 2
            return [Packet(tag: 0x2f, payload: [0x2e, code])]
        case 0x10:
            if dropAfterBatches == 0 { return [] }
            dropAfterBatches -= 1
            if chatty { events.append(RingEvent(tag: 0x43, tick: events.last!.tick + 1, body: [1])) }
            let cursor = p.uint32(at: 0)
            let waiting = events.filter { $0.tick >= cursor }
            let batch = waiting.prefix(batchSize)
            // Past the end, real rings repeat their last few events.
            let answer = batch.isEmpty ? Array(events.suffix(3)) : Array(batch)
            let left = UInt32((waiting.count - batch.count) * 20)
            return answer.map(\.packet)
                + [Packet(tag: 0x11, payload: [UInt8(batch.count), 0] + left.littleEndianBytes)]
        default: return []
        }
    }
}

extension RingEvent {
    var packet: Packet { Packet(tag: tag, payload: tick.littleEndianBytes + body) }
}
