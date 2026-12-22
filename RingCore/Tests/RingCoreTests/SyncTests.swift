import XCTest
@testable import RingCore

final class SyncTests: XCTestCase {
    private let key = [UInt8](repeating: 7, count: 16)
    private var ring: FakeRing!
    private var session: RingSession!
    private var store: HistoryStore!

    override func setUp() async throws {
        setenv("TZ", "UTC", 1)
        tzset()
        ring = FakeRing()
        session = RingSession(transport: ring, cipher: fakeCipher)
        store = try HistoryStore(path: ":memory:")
    }

    private func sync(_ timeline: Int64) async throws {
        try await session.syncEvents(from: store.cursor(of: timeline), save: { events, cursor in
            try await self.store.save(events, cursor: cursor, timeline: timeline)
        })
    }

    private func notes(_ ticks: some Sequence<UInt32>) -> [RingEvent] {
        ticks.map { RingEvent(tag: 0x43, tick: $0, body: [0x61]) }
    }

    func testRegisteringAndLoggingIn() async throws {
        let before = try await session.logIn(key: key)
        XCTAssertEqual(before, .unclaimed)
        try await session.installKey(key)
        let after = try await session.logIn(key: key)
        XCTAssertEqual(after, .success)
        let wrong = try await session.logIn(key: [UInt8](repeating: 8, count: 16))
        XCTAssertEqual(wrong, .wrongKey)
    }

    func testClaimedRingDeclinesKey() async throws {
        ring.key = [UInt8](repeating: 9, count: 16)
        do {
            try await session.installKey(key)
            XCTFail("expected a refusal")
        } catch { XCTAssertEqual(error as? RingError, .keyDeclined) }
    }

    func testSyncDownloadsEverythingOnce() async throws {
        ring.events = notes(100..<1100)
        let timeline = try await store.timeline(for: "a")
        try await sync(timeline)
        try await sync(timeline)
        let count = try await store.eventCount(), cursor = try await store.cursor(of: timeline)
        XCTAssertEqual(count, 1000)
        XCTAssertEqual(cursor, 1100)
    }

    func testInterruptedSyncResumes() async throws {
        ring.events = notes(100..<1100)
        ring.dropAfterBatches = 2
        let timeline = try await store.timeline(for: "a")
        do {
            try await sync(timeline)
            XCTFail("expected an interruption")
        } catch { XCTAssertEqual(error as? RingError, .interrupted) }
        let partial = try await store.eventCount()
        XCTAssertEqual(partial, 510)

        ring.dropAfterBatches = .max
        try await sync(timeline)
        let count = try await store.eventCount()
        XCTAssertEqual(count, 1000)
    }

    func testChattyRingStillFinishes() async throws {
        ring.events = notes(100..<110)
        ring.chatty = true
        try await sync(store.timeline(for: "a"))
        XCTAssertLessThan(ring.sent.count, 12)
    }

    func testCorruptTimesDoNotMoveTheCursor() {
        let good = notes([6_906_620])
        XCTAssertEqual(RingSession.accept(good + notes([3_970_646_416]), from: 6_906_561), good)
        // First sync of an old ring, with a corrupt event on either side.
        let old = notes([200_000_000, 200_000_010, 200_000_020])
        XCTAssertEqual(RingSession.accept(notes([3_970_646_416, 7]) + old, from: 0), old)
    }

    func testRestartedCounterIsDetected() async throws {
        ring.events = notes(100..<200)
        do {
            try await session.syncEvents(from: 9_000_000, save: { _, _ in })
            XCTFail("expected a restart")
        } catch { XCTAssertEqual(error as? RingError, .clockRestarted) }
    }

    func testSamplesGetRealTimes() async throws {
        let unix: UInt32 = 1_780_000_000  // 2026-05-28 20:26:40 UTC
        ring.events = [
            RingEvent(tag: 0x50, tick: 10_000, body: [0, 40, 40, 5]),
            RingEvent(tag: 0x42, tick: 20_000, body: unix.littleEndianBytes + [0, 0, 0, 0, 0]),
            RingEvent(tag: 0x50, tick: 20_600, body: [0, 40]),
            // The ring lost time: a later anchor overrides the counter.
            RingEvent(tag: 0x42, tick: 30_000, body: (unix + 86_400).littleEndianBytes + [0, 0, 0, 0, 0]),
            RingEvent(tag: 0x50, tick: 30_100, body: [0, 40, 40, 40]),
        ]
        let timeline = try await store.timeline(for: "a")
        try await sync(timeline)
        try await store.dateSamples(in: timeline, syncedAt: Date())

        let days = try await store.daily(.activeMinutes, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(days, [DayValue(day: "2026-05-28", value: 3), DayValue(day: "2026-05-29", value: 3)])
        let last = try await store.latest(.activeMinutes)
        XCTAssertEqual(last?.date.timeIntervalSince1970, Double(unix) + 86_410)
    }

    func testWithoutAnchorsTheNewestEventIsNow() async throws {
        ring.events = [RingEvent(tag: 0x50, tick: 1_000, body: [0, 40]), RingEvent(tag: 0x43, tick: 1_600, body: [])]
        let timeline = try await store.timeline(for: "a")
        try await sync(timeline)
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        try await store.dateSamples(in: timeline, syncedAt: now)
        let last = try await store.latest(.activeMinutes)
        XCTAssertEqual(last?.date, now.addingTimeInterval(-60))
    }

    func testResetStartsASeparateTimeline() async throws {
        let first = try await store.timeline(for: "a")
        try await store.save(notes([50]), cursor: 51, timeline: first)
        let second = try await store.startTimeline(for: "a")
        try await store.save(notes([50]), cursor: 51, timeline: second)
        let current = try await store.timeline(for: "a"), other = try await store.timeline(for: "b")
        let count = try await store.eventCount()
        XCTAssertEqual(current, second)
        XCTAssertNotEqual(other, second)
        XCTAssertEqual(count, 2)
    }

    func testAdjustedNightsAreNotCountedTwice() async throws {
        let wake = Date(timeIntervalSince1970: 1_780_038_000)  // 07:00 UTC
        try await store.insertSample(.timeInBed, at: wake, value: 8)
        try await store.insertSample(.timeInBed, at: wake.addingTimeInterval(1800), value: 8)
        try await store.insertSample(.timeInBed, at: wake.addingTimeInterval(8 * 3600), value: 1)
        let nights = try await store.daily(.timeInBed, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(nights, [DayValue(day: "2026-05-29", value: 9.5)])
    }

    func testSeriesAndExport() async throws {
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        for (offset, bpm) in [(0.0, 50.0), (30, 70), (120, 80)] {
            try await store.insertSample(.heartRate, at: start.addingTimeInterval(offset), value: bpm)
        }
        let series = try await store.series(.heartRate, from: start, to: start.addingTimeInterval(180), interval: 60)
        XCTAssertEqual(series.map(\.value), [60, 80])
        XCTAssertEqual(series[0].low, 50)
        let csv = try await store.dailyCSV()
        XCTAssertEqual(csv, "day,metric,value\n2026-05-28,heartRate,66.67\n")

        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: copy) }
        try await store.export(to: copy)
        let reopened = try await HistoryStore(path: copy).latest(.heartRate)
        XCTAssertEqual(reopened?.value, 80)
    }
}

final class YearGridTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()

    func testLayout() {
        // 2024 is a leap year starting on a Monday.
        let grid = YearGrid(year: 2024, values: [DayValue(day: "2024-02-29", value: 4)], calendar: calendar)
        XCTAssertEqual(grid.cells.count, 366)
        XCTAssertEqual(grid.weeks, 53)
        XCTAssertEqual(grid.monthColumns.prefix(3), [0, 4, 8])
        XCTAssertEqual(grid.cells.first { $0.value != nil }?.day, "2024-02-29")
        XCTAssertEqual(grid.cells[59].weekday, 3, "a Thursday, counted from Monday")
    }

    func testStreak() {
        let values = [("01", 40.0), ("02", 10), ("03", 30), ("04", 35), ("05", 5)]
            .map { DayValue(day: "2024-01-\($0.0)", value: $0.1) }
        let grid = YearGrid(year: 2024, values: values, calendar: calendar)
        XCTAssertEqual(grid.currentStreak(goal: 30, today: "2024-01-04"), 2)
        XCTAssertEqual(grid.currentStreak(goal: 30, today: "2024-01-05"), 2, "today is not over yet")
        XCTAssertEqual(grid.currentStreak(goal: 30, today: "2024-01-06"), 0)
    }
}
