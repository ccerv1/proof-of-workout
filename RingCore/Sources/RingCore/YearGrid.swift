import Foundation

/// Lays out a year as a contribution-style grid: one column per week.
public struct YearGrid: Equatable, Sendable {
    public struct Cell: Equatable, Sendable, Identifiable {
        public let day: String
        public let date: Date
        public let week: Int
        public let weekday: Int
        /// nil means nothing was recorded that day.
        public let value: Double?
        public var id: String { day }
    }

    public let year: Int
    public let cells: [Cell]
    public let weeks: Int
    /// Column of the week containing the first of each month.
    public let monthColumns: [Int]

    public init(year: Int, values: [DayValue], calendar: Calendar) {
        self.year = year
        let lookup = Dictionary(values.map { ($0.day, $0.value) }, uniquingKeysWith: { _, last in last })
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        gregorian.firstWeekday = calendar.firstWeekday

        let first = gregorian.date(from: DateComponents(year: year, month: 1, day: 1))!
        let count = gregorian.range(of: .day, in: .year, for: first)!.count
        let offset = (gregorian.component(.weekday, from: first) - gregorian.firstWeekday + 7) % 7

        var cells: [Cell] = [], months: [Int] = []
        for index in 0..<count {
            let date = gregorian.date(byAdding: .day, value: index, to: first)!
            let parts = gregorian.dateComponents([.month, .day], from: date)
            let day = String(format: "%04d-%02d-%02d", year, parts.month!, parts.day!)
            let position = index + offset
            if parts.day == 1 { months.append(position / 7) }
            cells.append(Cell(
                day: day, date: date, week: position / 7, weekday: position % 7, value: lookup[day]))
        }
        self.cells = cells
        weeks = cells.last!.week + 1
        monthColumns = months
    }

    /// Consecutive days meeting `goal`, ending on `today`. A today that has not
    /// met the goal yet does not break the streak.
    public func currentStreak(goal: Double, today: String) -> Int {
        var past = cells.filter { $0.day <= today }
        if let last = past.last, last.day == today, (last.value ?? 0) < goal { past.removeLast() }
        return past.reversed().prefix { ($0.value ?? 0) >= goal && $0.value != nil }.count
    }
}
