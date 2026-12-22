import RingCore
import SwiftUI

extension Metric {
    var title: String {
        switch self {
        case .heartRate: return "Heart rate"
        case .activeMinutes: return "Active minutes"
        case .timeInBed: return "Time in bed"
        case .sleepingHeartRate: return "Sleeping heart rate"
        case .hrv: return "HRV"
        case .breathing: return "Breathing rate"
        case .temperature: return "Skin temperature"
        case .bloodOxygen: return "Blood oxygen"
        case .battery: return "Ring battery"
        }
    }

    var symbol: String {
        switch self {
        case .heartRate: return "heart"
        case .activeMinutes: return "figure.run"
        case .timeInBed: return "bed.double"
        case .sleepingHeartRate: return "heart.circle"
        case .hrv: return "waveform.path.ecg"
        case .breathing: return "lungs"
        case .temperature: return "thermometer.medium"
        case .bloodOxygen: return "drop"
        case .battery: return "battery.75percent"
        }
    }

    var note: String {
        switch self {
        case .heartRate: return "Estimated from the time between beats. Gaps mean the ring had no reliable reading."
        case .activeMinutes: return "Minutes at 3 MET or more, which is moderate effort such as a brisk walk."
        case .timeInBed: return "The bedtime window the ring detected, filed under the day you woke up. It can include time awake."
        case .sleepingHeartRate: return "The ring's own average for each stretch of sleep."
        case .hrv: return "RMSSD, which the ring averages over five-minute windows."
        case .breathing: return "Breaths per minute during sleep."
        case .temperature: return "Measured at the finger, so lower than core temperature. Readings outside 30–42 °C are left out."
        case .bloodOxygen: return "Experimental: this decoding is not calibrated."
        case .battery: return "Read at each sync."
        }
    }

    func text(_ value: Double) -> String {
        switch self {
        case .heartRate, .sleepingHeartRate: return "\(Int(value.rounded())) bpm"
        case .activeMinutes: return "\(Int(value.rounded())) min"
        case .timeInBed:
            let minutes = Int((value * 60).rounded())
            return "\(minutes / 60) h \(minutes % 60) min"
        case .hrv: return "\(Int(value.rounded())) ms"
        case .breathing: return "\(value.formatted(.number.precision(.fractionLength(1)))) / min"
        case .temperature: return "\(value.formatted(.number.precision(.fractionLength(1)))) °C"
        case .bloodOxygen, .battery: return "\(Int(value.rounded()))%"
        }
    }

    /// Metrics with a daily goal, and where that goal is stored.
    var goal: (key: String, standard: Double)? {
        switch self {
        case .activeMinutes: return ("goalActiveMinutes", 30)
        case .timeInBed: return ("goalTimeInBed", 8)
        default: return nil
        }
    }

    static let heatmaps: [Metric] = [.activeMinutes, .timeInBed, .hrv, .sleepingHeartRate, .heartRate]
}

/// Maps a day's value to one of four shades. 0 means recorded, but nothing.
struct HeatScale {
    private let position: (Double) -> Double

    init(values: [Double], goal: Double?) {
        if let goal, goal > 0 {
            // The darkest shade is kept for days that met the goal.
            position = { $0 / goal * 3 }
        } else {
            let low = values.min() ?? 0, span = (values.max() ?? 0) - low
            position = { span > 0 ? 0.001 + ($0 - low) / span * 3.999 : 2 }
        }
    }

    func level(_ value: Double) -> Int { value <= 0 ? 0 : min(4, Int(position(value)) + 1) }

    static func color(_ level: Int) -> Color {
        level == 0 ? Color(.systemFill) : Color("Level\(level)")
    }
}
