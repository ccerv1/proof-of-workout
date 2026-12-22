#if DEBUG
import Foundation
import RingCore

/// Synthetic data for the simulator, which has no Bluetooth. Launch with `-demo`.
/// Lives in memory only and never touches real history.
enum Demo {
    /// `-metric 1` opens that metric's charts right away, for screenshots.
    static var openMetrics: [Metric] {
        Metric(rawValue: UserDefaults.standard.integer(forKey: "metric")).map { [$0] } ?? []
    }

    static func store() async throws -> HistoryStore {
        let store = try HistoryStore(path: ":memory:")
        var random = SplitMix(state: 7)
        var samples: [(Metric, Date, Double)] = []
        let calendar = Calendar.current, now = Date()

        for back in 0..<400 {
            let day = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now))!
            if random.unit() < 0.06 { continue }  // Days without the ring.
            let wake = day.addingTimeInterval(6.5 * 3600 + random.unit() * 3600)
            samples.append((.timeInBed, wake, 6.5 + random.unit() * 2.5))
            samples.append((.sleepingHeartRate, wake, 50 + random.unit() * 9))
            samples.append((.hrv, wake, 38 + random.unit() * 34))
            samples.append((.breathing, wake, 13.5 + random.unit() * 2))
            samples.append((.bloodOxygen, wake, 95 + random.unit() * 3))
            samples.append((.temperature, wake, 34.6 + random.unit() * 1.2))
            let busy = random.unit()
            samples.append((.activeMinutes, day.addingTimeInterval(9 * 3600), busy < 0.2 ? 0 : (busy * 30).rounded()))
            samples.append((.activeMinutes, day.addingTimeInterval(18 * 3600), busy < 0.4 ? 5 : (busy * 60).rounded()))
            guard back < 8 else { continue }
            for slot in 0..<288 where random.unit() > 0.2 {
                let hour = Double(slot) / 12
                let base = hour < 7 ? 52.0 : (18...19).contains(hour) ? 128 : 74
                samples.append((.heartRate, day.addingTimeInterval(hour * 3600), base + random.unit() * 14))
            }
        }
        samples.append((.battery, now, 78))
        try await store.insertSamples(samples.filter { $0.1 <= now })
        return store
    }

    private struct SplitMix {
        var state: UInt64
        mutating func unit() -> Double {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
#endif
