import RingCore
import SwiftUI

/// The proof of workout: every day of a year as one square.
struct YearCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("goalActiveMinutes") private var activeGoal = 30.0
    @AppStorage("goalTimeInBed") private var bedGoal = 8.0
    @State private var metric = Metric.activeMinutes
    @State private var year = Calendar(identifier: .gregorian).component(.year, from: .now)
    @State private var grid: YearGrid?
    @State private var selected: YearGrid.Cell?

    private struct Query: Equatable {
        let metric: Metric, year: Int, revision: Int
    }

    /// A calendar made from an identifier has no locale and would say "M09".
    private static let monthNames: [String] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return calendar.shortStandaloneMonthSymbols
    }()

    private let cell: CGFloat = 14
    private let gap: CGFloat = 3
    private var step: CGFloat { cell + gap }
    private var thisYear: Int { Calendar(identifier: .gregorian).component(.year, from: .now) }
    private var goal: Double? {
        switch metric {
        case .activeMinutes: return activeGoal
        case .timeInBed: return bedGoal
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Metric", selection: $metric) {
                    ForEach(Metric.heatmaps) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                Spacer()
                Button("Previous year", systemImage: "chevron.left") { year -= 1 }
                Text(String(year)).monospacedDigit()
                Button("Next year", systemImage: "chevron.right") { year += 1 }
                    .disabled(year >= thisYear)
            }
            .labelStyle(.iconOnly)

            if let grid {
                let scale = HeatScale(values: grid.cells.compactMap(\.value), goal: goal)
                map(grid, scale)
                HStack(alignment: .firstTextBaseline) {
                    caption(grid)
                    Spacer()
                    legend
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .task(id: Query(metric: metric, year: year, revision: model.revision)) { await load() }
    }

    private func load() async {
        let calendar = Calendar.current
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let start = gregorian.date(from: DateComponents(year: year, month: 1, day: 1))!
        let end = gregorian.date(from: DateComponents(year: year + 1, month: 1, day: 1))!
        let values = (try? await model.store.daily(metric, from: start, to: end)) ?? []
        guard !Task.isCancelled else { return }
        selected = nil
        grid = YearGrid(year: year, values: values, calendar: calendar)
    }

    private func map(_ grid: YearGrid, _ scale: HeatScale) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(grid.monthColumns.enumerated()), id: \.offset) { month, column in
                            Text(Self.monthNames[month])
                                .fixedSize()
                                .offset(x: CGFloat(column) * step)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                    Canvas { context, _ in
                        for day in grid.cells { draw(day, scale, in: context) }
                    }
                    .frame(width: CGFloat(grid.weeks) * step, height: 7 * step)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 0) {
                            ForEach(0..<grid.weeks, id: \.self) { Color.clear.frame(width: step).id($0) }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { point in
                        let week = Int(point.x / step), weekday = Int(point.y / step)
                        selected = grid.cells.first { $0.week == week && $0.weekday == weekday }
                    }
                }
            }
            .onAppear { proxy.scrollTo(currentWeek(grid), anchor: .trailing) }
            .onChange(of: grid.year) { proxy.scrollTo(currentWeek(grid), anchor: .trailing) }
        }
        .accessibilityElement()
        .accessibilityLabel("\(metric.title), \(String(grid.year))")
        .accessibilityValue(summary(grid))
    }

    private func draw(_ day: YearGrid.Cell, _ scale: HeatScale, in context: GraphicsContext) {
        guard day.date <= .now else { return }
        let square = CGRect(x: CGFloat(day.week) * step, y: CGFloat(day.weekday) * step, width: cell, height: cell)
        let path = Path(roundedRect: square, cornerRadius: 3)
        if let value = day.value {
            context.fill(path, with: .color(HeatScale.color(scale.level(value))))
        } else {
            // An outline: no data is different from no activity.
            context.stroke(
                Path(roundedRect: square.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3),
                with: .color(Color(.systemFill)))
        }
        if day.id == selected?.id {
            context.stroke(path, with: .color(.primary), lineWidth: 2)
        }
    }

    private func currentWeek(_ grid: YearGrid) -> Int {
        grid.cells.last { $0.date <= .now }?.week ?? 0
    }

    @ViewBuilder private func caption(_ grid: YearGrid) -> some View {
        if let selected {
            Text("\(selected.date.formatted(.dateTime.month().day())): \(selected.value.map(metric.text) ?? "no data")")
        } else {
            Text(summary(grid))
        }
    }

    private func summary(_ grid: YearGrid) -> String {
        let values = grid.cells.compactMap(\.value)
        guard !values.isEmpty else { return "No data" }
        guard let goal else {
            return "Average \(metric.text(values.reduce(0, +) / Double(values.count)))"
        }
        let met = values.filter { $0 >= goal }.count
        guard grid.year == thisYear,
              let today = grid.cells.last(where: { $0.date <= .now })?.day else { return "\(met) goal days" }
        return "\(met) goal days · streak \(grid.currentStreak(goal: goal, today: today))"
    }

    private var legend: some View {
        HStack(spacing: 3) {
            Text("Less")
            ForEach(0..<5) { level in
                RoundedRectangle(cornerRadius: 2).fill(HeatScale.color(level)).frame(width: 9, height: 9)
            }
            Text(goal == nil ? "More" : "Goal")
        }
        .accessibilityHidden(true)
    }
}
