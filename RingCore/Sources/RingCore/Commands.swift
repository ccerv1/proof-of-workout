import Foundation

/// GATT identifiers shared by Ring 3, 4 and 5.
public enum RingUUID {
    public static let service = "98ED0001-A541-11E4-B6A0-0002A5D5C51B"
    public static let write = "98ED0002-A541-11E4-B6A0-0002A5D5C51B"
    public static let notify = "98ED0003-A541-11E4-B6A0-0002A5D5C51B"
}

/// Sensors whose recording can be switched on the ring.
public enum RingFeature: UInt8, CaseIterable, Identifiable, Sendable {
    case daytimeHeartRate = 0x02
    case bloodOxygen = 0x04
    case restingHeartRate = 0x08

    public var id: UInt8 { rawValue }

    public var name: String {
        switch self {
        case .daytimeHeartRate: return "Daytime heart rate"
        case .bloodOxygen: return "Blood oxygen"
        case .restingHeartRate: return "Resting heart rate"
        }
    }
}

public enum FeatureMode {
    public static let off: UInt8 = 0
    public static let automatic: UInt8 = 1
    public static let connectedLive: UInt8 = 3
}

/// Request builders. There is deliberately no factory-reset command here.
public enum Command {
    public static let firmware: [UInt8] = [0x08, 0x03, 0x00, 0x00, 0x00]
    public static let battery: [UInt8] = [0x0c, 0x00]
    public static let authNonce: [UInt8] = [0x2f, 0x01, 0x2b]
    public static let registerStream: [UInt8] = [0x16, 0x01, 0x02]
    /// Moves buffered events into readable history and runs pending sleep analysis.
    public static let flush: [UInt8] = [0x28, 0x01, 0x00]
    public static let enableNotifications: [UInt8] = [0x1c, 0x01, 0xbf]

    public static func authenticate(_ response: [UInt8]) -> [UInt8] {
        Packet(tag: 0x2f, payload: [0x2d] + response).bytes
    }

    /// Accepted only by a ring that has no key, meaning new or factory reset.
    public static func installKey(_ key: [UInt8]) -> [UInt8] {
        Packet(tag: 0x24, payload: key).bytes
    }

    public static func setTime(unix: UInt64, utcOffsetSeconds: Int) -> [UInt8] {
        let halfHours = Int8(clamping: utcOffsetSeconds / 1800)
        return Packet(
            tag: 0x12, payload: unix.littleEndianBytes + [UInt8(bitPattern: halfHours)]
        ).bytes
    }

    /// Events from `cursor` (100 ms ring ticks) onwards, of every type.
    public static func events(from cursor: UInt32, limit: UInt8 = 255) -> [UInt8] {
        Packet(
            tag: 0x10, payload: cursor.littleEndianBytes + [limit] + Int32(-1).littleEndianBytes
        ).bytes
    }

    public static func featureStatus(_ feature: RingFeature) -> [UInt8] {
        [0x2f, 0x02, 0x20, feature.rawValue]
    }

    public static func setFeature(_ feature: RingFeature, mode: UInt8) -> [UInt8] {
        [0x2f, 0x03, 0x22, feature.rawValue, mode]
    }

    public static func subscribe(_ feature: RingFeature, enabled: Bool) -> [UInt8] {
        [0x2f, 0x03, 0x26, feature.rawValue, enabled ? 0x02 : 0x00]
    }
}
