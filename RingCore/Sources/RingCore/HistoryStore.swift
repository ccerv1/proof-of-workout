import Foundation

public struct DayValue: Equatable, Sendable {
    /// Local calendar day, `yyyy-MM-dd`.
    public let day: String
    public let value: Double
}

public struct TimedValue: Equatable, Sendable, Identifiable {
    public let date: Date
    public let value: Double
    public let low: Double
    public let high: Double
    public var id: Date { date }

    public init(date: Date, value: Double, low: Double, high: Double) {
        self.date = date
        self.value = value
        self.low = low
        self.high = high
    }
}

/// All history, in one local SQLite file.
///
/// The ring stamps events with a counter that can restart, for example after a
/// factory reset. Each run of that counter is a separate *timeline*, so old and
/// new ticks never mix. `anchors` tie ticks to real time.
public actor HistoryStore {
    private let db: Database

    public init(path: String) throws {
        db = try Database(path: path)
        let version = try db.run("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= 1 else {
            throw DatabaseError(message: "created by a newer version of the app")
        }
        try db.script("""
            PRAGMA journal_mode = WAL;
            BEGIN;
            CREATE TABLE IF NOT EXISTS timelines (
                id INTEGER PRIMARY KEY, ring TEXT NOT NULL,
                cursor INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS events (
                timeline INTEGER NOT NULL REFERENCES timelines(id),
                tick INTEGER NOT NULL, tag INTEGER NOT NULL, body BLOB NOT NULL,
                PRIMARY KEY (timeline, tick, tag, body)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS anchors (
                timeline INTEGER NOT NULL REFERENCES timelines(id),
                tick INTEGER NOT NULL, unix REAL NOT NULL,
                PRIMARY KEY (timeline, tick)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS samples (
                timeline INTEGER, metric INTEGER NOT NULL,
                tick INTEGER, time REAL, value REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS samples_by_time ON samples (metric, time, value);
            CREATE INDEX IF NOT EXISTS samples_undated ON samples (timeline, tick) WHERE time IS NULL;
            PRAGMA user_version = 1;
            COMMIT;
            """)
    }

    // MARK: Writing

    /// The ring's most recent timeline, created on first use.
    public func timeline(for ring: String) throws -> Int64 {
        let existing = try db.run(
            "SELECT max(id) FROM timelines WHERE ring = ? HAVING count(*) > 0", [.text(ring)]
        ) { $0.int(0) }
        return try existing.first ?? startTimeline(for: ring)
    }

    /// Call after registering a key or when the ring's counter restarts.
    @discardableResult
    public func startTimeline(for ring: String) throws -> Int64 {
        try db.run("INSERT INTO timelines (ring) VALUES (?) RETURNING id", [.text(ring)]) { $0.int(0) }[0]
    }

    public func cursor(of timeline: Int64) throws -> UInt32 {
        UInt32(try db.run("SELECT cursor FROM timelines WHERE id = ?", [.int(timeline)]) { $0.int(0) }.first ?? 0)
    }

    /// Stores a batch and its cursor in one transaction.
    public func save(_ events: [RingEvent], cursor: UInt32, timeline: Int64) throws {
        try db.transaction {
            for event in events {
                try db.run(
                    "INSERT OR IGNORE INTO events (timeline, tick, tag, body) VALUES (?, ?, ?, ?)",
                    [.int(timeline), .int(Int64(event.tick)), .int(Int64(event.tag)), .blob(event.body)])
                guard db.changes == 1 else { continue }
                if let unix = Decoder.clockAnchor(from: event) {
                    try db.run(
                        "INSERT OR REPLACE INTO anchors (timeline, tick, unix) VALUES (?, ?, ?)",
                        [.int(timeline), .int(Int64(event.tick)), .real(Double(unix))])
                }
                for sample in Decoder.samples(from: event) {
                    try db.run(
                        "INSERT INTO samples (timeline, metric, tick, value) VALUES (?, ?, ?, ?)",
                        [.int(timeline), .int(Int64(sample.metric.rawValue)), .int(Int64(sample.tick)),
                         .real(sample.value)])
                }
            }
            try db.run("UPDATE timelines SET cursor = ? WHERE id = ?", [.int(Int64(cursor)), .int(timeline)])
        }
    }

    public func saveBattery(_ percent: Int, at date: Date) throws {
        try db.run(
            "INSERT INTO samples (metric, time, value) VALUES (?, ?, ?)",
            [.int(Int64(Metric.battery.rawValue)), .real(date.timeIntervalSince1970), .real(Double(percent))])
    }

    /// Gives new samples a real time, once a sync has delivered its anchors.
    /// Each sample uses the last anchor before it, or the first one after.
    public func dateSamples(in timeline: Int64, syncedAt now: Date) throws {
        try db.transaction {
            func anchors() throws -> [(tick: Int64, unix: Double)] {
                try db.run(
                    "SELECT tick, unix FROM anchors WHERE timeline = ? ORDER BY tick", [.int(timeline)]
                ) { ($0.int(0), $0.double(1)) }
            }
            if try anchors().isEmpty {
                // Less exact: assume the newest event has only just happened.
                try db.run("""
                    INSERT INTO anchors (timeline, tick, unix)
                    SELECT ?1, max(tick), ?2 FROM events WHERE timeline = ?1 HAVING count(*) > 0
                    """, [.int(timeline), .real(now.timeIntervalSince1970)])
            }
            let known = try anchors()
            for (index, anchor) in known.enumerated() {
                let from = index == 0 ? 0 : anchor.tick
                let to = index + 1 < known.count ? known[index + 1].tick : Int64(UInt32.max) + 1
                try db.run("""
                    UPDATE samples SET time = ? + (tick - ?) / 10.0
                    WHERE timeline = ? AND time IS NULL AND tick >= ? AND tick < ?
                    """, [.real(anchor.unix), .int(anchor.tick), .int(timeline), .int(from), .int(to)])
            }
        }
    }

    // MARK: Reading

    /// One value per local day: the sum for totals, the average for the rest.
    /// Days without data are absent, which is different from zero.
    public func daily(_ metric: Metric, from start: Date, to end: Date) throws -> [DayValue] {
        if metric == .timeInBed { return try nights(from: start, to: end) }
        return try db.run("""
            SELECT date(time, 'unixepoch', 'localtime') AS day, \(metric.isTotal ? "sum" : "avg")(value)
            FROM samples WHERE metric = ? AND time >= ? AND time < ? GROUP BY day ORDER BY day
            """, [.int(Int64(metric.rawValue)), .real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970)]
        ) { DayValue(day: $0.text(0), value: $0.double(1)) }
    }

    /// The ring can report the same night again with adjusted times, so
    /// overlapping windows are merged instead of added.
    private func nights(from start: Date, to end: Date) throws -> [DayValue] {
        let windows = try db.run("""
            SELECT time - value * 3600 AS begin, time, date(time, 'unixepoch', 'localtime')
            FROM samples WHERE metric = ? AND time >= ? AND time < ? ORDER BY begin
            """, [.int(Int64(Metric.timeInBed.rawValue)), .real(start.timeIntervalSince1970),
                  .real(end.timeIntervalSince1970)]
        ) { (begin: $0.double(0), end: $0.double(1), day: $0.text(2)) }

        var merged: [(begin: Double, end: Double, day: String)] = []
        for window in windows {
            if let last = merged.last, window.begin <= last.end {
                if window.end > last.end {
                    merged[merged.count - 1].end = window.end
                    merged[merged.count - 1].day = window.day
                }
            } else {
                merged.append(window)
            }
        }
        var hours: [String: Double] = [:]
        for window in merged { hours[window.day, default: 0] += (window.end - window.begin) / 3600 }
        return hours.map { DayValue(day: $0.key, value: $0.value) }.sorted { $0.day < $1.day }
    }

    /// Averages over fixed intervals for a chart. Empty intervals are absent.
    public func series(_ metric: Metric, from start: Date, to end: Date, interval: TimeInterval) throws -> [TimedValue] {
        try db.run("""
            SELECT CAST((time - ?1) / ?3 AS INTEGER) AS slot,
                   \(metric.isTotal ? "sum" : "avg")(value), min(value), max(value)
            FROM samples WHERE metric = ?4 AND time >= ?1 AND time < ?2 GROUP BY slot ORDER BY slot
            """, [.real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970), .real(interval),
                  .int(Int64(metric.rawValue))]
        ) {
            TimedValue(
                date: start.addingTimeInterval((Double($0.int(0)) + 0.5) * interval),
                value: $0.double(1), low: $0.double(2), high: $0.double(3))
        }
    }

    public func latest(_ metric: Metric) throws -> TimedValue? {
        try db.run(
            "SELECT time, value FROM samples WHERE metric = ? AND time IS NOT NULL ORDER BY time DESC LIMIT 1",
            [.int(Int64(metric.rawValue))]
        ) {
            TimedValue(
                date: Date(timeIntervalSince1970: $0.double(0)),
                value: $0.double(1), low: $0.double(1), high: $0.double(1))
        }.first
    }

    public func eventCount() throws -> Int {
        Int(try db.run("SELECT count(*) FROM events") { $0.int(0) }[0])
    }

    // MARK: Export

    /// Writes a consistent copy of the whole database.
    public func export(to path: String) throws {
        try db.run("VACUUM INTO ?", [.text(path)])
    }

    /// Daily values of every metric as CSV.
    public func dailyCSV() throws -> String {
        var lines = ["day,metric,value"]
        for metric in Metric.allCases {
            for day in try daily(metric, from: .distantPast, to: .distantFuture) {
                lines.append("\(day.day),\(metric),\(String(format: "%.2f", day.value))")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Test and demo hook: adds a dated sample without a ring event.
    public func insertSample(_ metric: Metric, at date: Date, value: Double) throws {
        try db.run(
            "INSERT INTO samples (metric, time, value) VALUES (?, ?, ?)",
            [.int(Int64(metric.rawValue)), .real(date.timeIntervalSince1970), .real(value)])
    }

    public func insertSamples(_ samples: [(Metric, Date, Double)]) throws {
        try db.transaction {
            for (metric, date, value) in samples { try insertSample(metric, at: date, value: value) }
        }
    }
}
