import Foundation

public struct RingInfo: Equatable, Sendable {
    public let firmware: String
    /// Identifies the physical ring, so two rings never share a timeline.
    public let address: String

    public init?(_ packet: Packet) {
        guard packet.tag == 0x09, packet.payload.count >= 18 else { return nil }
        firmware = packet.payload[3..<6].map(String.init).joined(separator: ".")
        address = packet.payload[12..<18].reversed()
            .map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}

public enum AuthResult: Equatable, Sendable {
    case success
    case wrongKey
    /// The ring has no key yet: new, or factory reset.
    case unclaimed
    case otherDevice
    case unknown(UInt8)

    init(code: UInt8) {
        switch code {
        case 0: self = .success
        case 1: self = .wrongKey
        case 2: self = .unclaimed
        case 3: self = .otherDevice
        default: self = .unknown(code)
        }
    }
}

/// Sent by the ring to close a batch of history events.
struct BatchSummary: Equatable {
    let bytesLeft: UInt32

    init?(_ packet: Packet) {
        guard packet.tag == 0x11, packet.payload.count >= 6 else { return nil }
        bytesLeft = packet.payload.uint32(at: 2)
    }
}

/// Live beat notification: a 12-bit interval in ms with a 4-bit validity code.
public enum LiveBeat {
    public static func bpm(_ packet: Packet) -> Double? {
        let p = packet.payload
        guard packet.extendedTag == 0x28, p.count >= 8,
              p[1] == RingFeature.daytimeHeartRate.rawValue, p[7] >> 4 == 1
        else { return nil }
        return Decoder.bpm(interval: Int(p.uint16(at: 6) & 0x0fff))
    }
}
