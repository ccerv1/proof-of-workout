import Charts
import RingCore
import SwiftUI

struct MetricView: View {
    enum Span: String, CaseIterable, Identifiable {
        case day = "Day", week = "Week", month = "Month", year = "Year"
        var id: String { rawValue }
        var component: Calendar.Component {
            switch self {
            case .day: return .day
            case .week: return .weekOfYear
            case .month: return .month
            case .year: return .year
            }
        }
    }

    let metric: Metric
    @Environment(AppModel.self) private var model
    @State private var span = Span.month
    @State private var anchor = Date.now
    @State private var points: [TimedValue] = []
    @State private var picked: Date?

    private struct Query: Equatable {
        let period: DateInterval, span: Span, revision: Int
    }

    private var period: DateInterval {
        Calendar.current.dateInterval(of: span.component, for: anchor)
            ?? DateInterval(start: anchor, duration: 86_400)
    }
    /// A night is one value, so it has no view within a day.
    private var spans: [Span] { metric == .timeInBed ? [.week, .month, .year] : Span.allCases }
    private var interval: TimeInterval { metric.isTotal ? 3600 : 600 }
    private var pickedPoint: TimedValue? {
        picked.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Range", selection: $span) {
                    ForEach(spans) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Button("Earlier", systemImage: "chevron.left") { move(-1) }
                    Spacer()
                    Text(periodTitle).font(.headline)
                    Spacer()
                    Button("Later", systemImage: "chevron.right") { move(1) }
                        .disabled(period.end > .now)
                }
                .labelStyle(.iconOnly)
                Text(headline).foregroundStyle(.secondary).monospacedDigit()
                chart.frame(height: 220).padding(.vertical, 8)
            } footer: {
                Text(metric.note)
            }
            if !points.isEmpty {
                Section("Values") {
                    ForEach(points.reversed()) { LabeledContent(label($0.date), value: metric.text($0.value)) }
                }
            }
        }
        .buttonStyle(.borderless)
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Query(period: period, span: span, revision: model.revision)) { await load() }
    }

    @ViewBuilder private var chart: some View {
        if points.isEmpty {
            ContentUnavailableView("No data", systemImage: metric.symbol)
        } else {
            Chart {
                ForEach(points) { point in
                    if metric.isTotal {
                        BarMark(x: .value("Time", point.date, unit: span == .day ? .hour : .day),
                                y: .value(metric.title, point.value))
                            .cornerRadius(span == .year ? 0 : 3)
                    } else {
                        // Dots, not a line: a line would draw over missing data.
                        PointMark(x: .value("Time", point.date), y: .value(metric.title, point.value))
                            .symbolSize(span == .week ? 60 : span == .month ? 40 : 14)
                    }
                }
                if let pickedPoint {
                    RuleMark(x: .value("Selected", pickedPoint.date))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .foregroundStyle(Color.accentColor)
            .chartXScale(domain: period.start...period.end)
            .chartYScale(domain: .automatic(includesZero: metric.isTotal))
            .chartXSelection(value: $picked)
        }
    }

    private var headline: String {
        if let pickedPoint { return "\(label(pickedPoint.date)): \(metric.text(pickedPoint.value))" }
        guard !points.isEmpty else { return " " }
        let total = points.reduce(0) { $0 + $1.value }
        if metric.isTotal && span == .day { return "Total \(metric.text(total))" }
        return "Average \(metric.text(total / Double(points.count)))\(metric.isTotal ? " a day" : "")"
    }

    private var periodTitle: String {
        switch span {
        case .day: return period.start.formatted(date: .abbreviated, time: .omitted)
        case .week: return "Week of \(period.start.formatted(.dateTime.month().day()))"
        case .month: return period.start.formatted(.dateTime.month(.wide).year())
        case .year: return period.start.formatted(.dateTime.year())
        }
    }

    private func label(_ date: Date) -> String {
        span == .day
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday().month().day())
    }

    private func move(_ amount: Int) {
        anchor = Calendar.current.date(byAdding: span.component, value: amount, to: anchor) ?? anchor
    }

    private func load() async {
        let period = period
        let loaded: [TimedValue]
        if span == .day {
            loaded = (try? await model.store.series(
                metric, from: period.start, to: period.end, interval: interval)) ?? []
        } else {
            let days = (try? await model.store.daily(metric, from: period.start, to: period.end)) ?? []
            let parser = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
            loaded = days.compactMap { day in
                // Noon, so the mark sits in the middle of its day.
                (try? parser.parse(day.day)).map {
                    TimedValue(date: $0.addingTimeInterval(43_200), value: day.value, low: day.value, high: day.value)
                }
            }
        }
        guard !Task.isCancelled else { return }
        picked = nil
        points = loaded
    }
}
