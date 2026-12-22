import Foundation

/// A stored event exactly as the ring sent it. Bodies are always kept, so
/// decoders can improve later without another sync.
public struct RingEvent: Equatable, Hashable, Sendable {
    public let tag: UInt8
    /// 100 ms steps on the ring's own counter. Not wall-clock time.
    public let tick: UInt32
    public let body: [UInt8]

    public init(tag: UInt8, tick: UInt32, body: [UInt8]) {
        self.tag = tag
        self.tick = tick
        self.body = body
    }

    init?(_ packet: Packet) {
        guard packet.isHistoryEvent, packet.payload.count >= 4 else { return nil }
        self.init(tag: packet.tag, tick: packet.payload.uint32(at: 0), body: Array(packet.payload[4...]))
    }
}

/// Raw values are stored in the database. Never renumber them.
public enum Metric: Int, CaseIterable, Identifiable, Sendable {
    case heartRate = 1
    case activeMinutes = 2
    case timeInBed = 3
    case sleepingHeartRate = 4
    case hrv = 5
    case breathing = 6
    case temperature = 7
    case bloodOxygen = 8
    case battery = 9

    public var id: Int { rawValue }

    /// Totals add up over a day; everything else is averaged.
    public var isTotal: Bool { self == .activeMinutes || self == .timeInBed }
}

public struct Sample: Equatable, Sendable {
    public let metric: Metric
    public let tick: UInt32
    public let value: Double
}

public enum Decoder {
    /// Minutes at or above this intensity count as a workout minute. 3 MET is the
    /// conventional start of moderate activity.
    public static let activeMET = 3.0

    static func bpm(interval: Int) -> Double? {
        (300...2000).contains(interval) ? 60_000 / Double(interval) : nil
    }

    /// Unknown or malformed bodies yield nothing rather than a guess.
    public static func samples(from event: RingEvent) -> [Sample] {
        let body = event.body
        func one(_ metric: Metric, _ value: Double?) -> [Sample] {
            value.map { [Sample(metric: metric, tick: event.tick, value: $0)] } ?? []
        }

        switch event.tag {
        case 0x80:  // Green-light beat intervals; quality 1 marks a good beat.
            guard body.count >= 2 else { return [] }
            let beats = stride(from: 0, to: body.count - 1, by: 2).compactMap { i -> Double? in
                guard (body[i + 1] >> 3) & 3 == 1 else { return nil }
                return bpm(interval: Int(body[i]) << 3 | Int(body[i + 1] & 7))
            }
            return one(.heartRate, median(beats))

        case 0x60:  // Six packed intervals without a quality flag, hence the median.
            guard body.count == 14 else { return [] }
            let beats = (0..<6).compactMap { i -> Double? in
                let low = i < 4 ? body[12] >> (6 - 2 * i) : body[13] >> (6 - 2 * (i - 4))
                return bpm(interval: Int(body[i]) << 3 | Int(low & 3) << 1 | Int(body[6 + i] & 1))
            }
            return beats.count >= 4 ? one(.heartRate, median(beats)) : []

        case 0x50:  // A state byte, then one intensity value per minute.
            guard body.count >= 2 else { return [] }
            let active = body.dropFirst().filter { met($0) >= activeMET }.count
            return one(.activeMinutes, Double(active))

        case 0x76:  // Bedtime window as two ring ticks. Filed under the wake-up time.
            guard body.count >= 8 else { return [] }
            let start = body.uint32(at: 0), end = body.uint32(at: 4)
            guard end > start else { return [] }
            let hours = Double(end - start) / 36_000
            guard hours <= 24 else { return [] }
            return [Sample(metric: .timeInBed, tick: end, value: hours)]

        case 0x6a:  // Per-window sleep summary.
            guard body.count >= 10, body[6] < 120, body[7] < 3 else { return [] }
            let rate = Double(body[0]) / 2, breaths = Double(body[4]) / 8
            return one(.sleepingHeartRate, (25...220).contains(rate) ? rate : nil)
                + one(.breathing, (4...60).contains(breaths) ? breaths : nil)

        case 0x5d:  // (bpm, RMSSD ms) pairs, one per five minutes.
            guard !body.isEmpty, body.count.isMultiple(of: 2) else { return [] }
            let values = stride(from: 1, to: body.count, by: 2).map { Double(body[$0]) }.filter { $0 > 0 }
            return one(.hrv, mean(values))

        case 0x46:  // The first probe, only in the range of a worn ring.
            guard body.count >= 2, body.count.isMultiple(of: 2) else { return [] }
            let celsius = Double(Int16(bitPattern: body.uint16(at: 0))) / 100
            return one(.temperature, (30...42).contains(celsius) ? celsius : nil)

        case 0x6f:  // A header byte, then percentages.
            let values = body.dropFirst().filter { (50...100).contains($0) }.map(Double.init)
            return one(.bloodOxygen, mean(values))

        default:
            return []
        }
    }

    /// The ring logs the phone's time whenever it is set, tying ticks to dates.
    public static func clockAnchor(from event: RingEvent) -> UInt32? {
        guard event.tag == 0x42, event.body.count >= 4 else { return nil }
        let unix = event.body.uint32(at: 0)
        // A ring that has not been set yet can report a default date.
        return unix > 1_577_836_800 ? unix : nil
    }

    static func met(_ byte: UInt8) -> Double {
        byte < 128 ? Double(byte) / 10 : 12.8 + Double(byte - 128) / 5
    }

    static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
