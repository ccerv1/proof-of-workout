import Foundation

/// One `tag | length | payload` frame, the unit of every exchange with the ring.
public struct Packet: Equatable, Sendable {
    public let tag: UInt8
    public let payload: [UInt8]

    public init(tag: UInt8, payload: [UInt8]) {
        self.tag = tag
        self.payload = payload
    }

    public var bytes: [UInt8] { [tag, UInt8(payload.count)] + payload }

    /// Extended operations share tag 0x2f and name themselves in the first payload byte.
    public var extendedTag: UInt8? { tag == 0x2f ? payload.first : nil }

    /// Tags from 0x41 up are stored history events, apart from command replies.
    public var isHistoryEvent: Bool { tag >= 0x41 }

    /// A notification can carry several frames back to back. A truncated final
    /// frame is dropped: storing half an event would corrupt the history.
    public static func parse(_ data: [UInt8]) -> [Packet] {
        var packets: [Packet] = []
        var index = 0
        while index + 2 <= data.count {
            let end = index + 2 + Int(data[index + 1])
            guard end <= data.count else { break }
            packets.append(Packet(tag: data[index], payload: Array(data[(index + 2)..<end])))
            index = end
        }
        return packets
    }
}

extension Array where Element == UInt8 {
    func uint16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func uint32(at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(self[offset + $1]) << (8 * UInt32($1)) }
    }
}

extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: littleEndian) { Array($0) }
    }
}
