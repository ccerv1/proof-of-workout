import Observation
import RingCore
import SwiftUI

/// Connects the ring, the database and the screens.
@MainActor @Observable
final class AppModel {
    enum Activity: Equatable {
        case idle
        case working(String)
        case failed(String)
    }

    /// What stands between this phone and the ring's data.
    enum Setup {
        case notConnected, readyToRegister, ownedElsewhere, done
    }

    private(set) var activity = Activity.idle
    private(set) var setup: Setup
    private(set) var lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
    private(set) var firmware: String?
    private(set) var recording: [RingFeature: Bool] = [:]
    private(set) var liveBPM: Double?
    private(set) var isLive = false
    /// Changes whenever new data is stored, so screens know to reload.
    private(set) var revision = 0

    let store: HistoryStore
    let isDemo: Bool

    @ObservationIgnored private let link = RingLink()
    @ObservationIgnored private var session: RingSession
    @ObservationIgnored private var beats: [Double] = []
    @ObservationIgnored private var liveTask: Task<Void, Never>?

    var isWorking: Bool { if case .working = activity { true } else { false } }

    init(store: HistoryStore, isDemo: Bool = false) {
        self.store = store
        self.isDemo = isDemo
        session = RingSession(transport: link, cipher: RingCipher.response)
        setup = isDemo || UserDefaults.standard.bool(forKey: "registered") ? .done : .notConnected
        link.onLiveBeat = { [weak self] in self?.addBeat($0) }
        link.onDisconnect = { [weak self] in self?.endLive() }
    }

    static func databaseURL() throws -> URL {
        var folder = URL.applicationSupportDirectory.appending(path: "History")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appending(path: "history.sqlite")
    }

    // MARK: Sync and setup

    func sync() async {
        guard !isDemo else { return }
        await perform("Connecting…") {
            try await self.link.connect()
            let info = try await self.session.info()
            self.firmware = info.firmware

            guard let key = try KeyStore.load() else {
                self.setup = .readyToRegister
                return
            }
            switch try await self.session.logIn(key: key) {
            case .success: self.markRegistered()
            case .unclaimed:
                self.setup = .readyToRegister
                return
            case let refusal:
                self.setup = .ownedElsewhere
                throw RingError.loginRefused(refusal)
            }
            try await self.download(from: info.address)
        }
    }

    /// Claims a new or factory-reset ring for this iPhone.
    func register() async {
        await perform("Registering…") {
            try await self.link.connect()
            let info = try await self.session.info()
            let key = try KeyStore.loadOrCreate()
            // An earlier attempt may have succeeded without us hearing back.
            if try await self.session.logIn(key: key) != .success {
                // Before installing: if the reply gets lost, the next sync must not
                // resume from a position on the counter the ring had before a reset.
                try await self.store.startTimeline(for: info.address)
                do {
                    try await self.session.installKey(key)
                } catch RingError.keyDeclined {
                    self.setup = .ownedElsewhere
                    throw RingError.keyDeclined
                }
            }
            self.markRegistered()
            try await self.download(from: info.address)
        }
    }

    private func markRegistered() {
        setup = .done
        UserDefaults.standard.set(true, forKey: "registered")
    }

    private func download(from ring: String) async throws {
        // Speeds up the connection. Not every firmware answers.
        _ = try? await link.exchange(Command.registerStream) { $0.tag == 0x17 }
        guard link.isConnected else { throw RingError.interrupted }
        try await session.setTime(Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT())
        try await store.saveBattery(try await session.battery(), at: Date())

        activity = .working("Reading history…")
        var timeline = try await store.timeline(for: ring)
        do {
            try await readEvents(into: timeline)
        } catch RingError.clockRestarted {
            timeline = try await store.startTimeline(for: ring)
            try await readEvents(into: timeline)
        }
        try await store.dateSamples(in: timeline, syncedAt: Date())
        lastSync = Date()
        UserDefaults.standard.set(lastSync, forKey: "lastSync")
        revision += 1

        for feature in RingFeature.allCases {
            recording[feature] = (try? await session.mode(of: feature)).map { $0 != FeatureMode.off }
        }
    }

    private func readEvents(into timeline: Int64) async throws {
        try await session.syncEvents(
            from: try await store.cursor(of: timeline),
            save: { try await self.store.save($0, cursor: $1, timeline: timeline) },
            progress: { self.activity = .working("Reading history… \($0.newEvents) records") })
    }

    func setRecording(_ feature: RingFeature, on: Bool) async {
        await perform("Updating ring…") {
            guard self.link.isConnected else { throw RingError.interrupted }
            try await self.session.setMode(on ? FeatureMode.automatic : FeatureMode.off, of: feature)
            self.recording[feature] = try await self.session.mode(of: feature) != FeatureMode.off
        }
    }

    private func perform(_ label: String, _ work: @escaping () async throws -> Void) async {
        guard !isWorking else { return }
        stopLive()
        activity = .working(label)
        // Lets a running sync finish if the user leaves the app.
        let background = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(background) }
        // Not a child of the caller: pull-to-refresh cancels its own task.
        let result = await Task { try await work() }.result
        switch result {
        case .success: activity = .idle
        case .failure(let error): activity = .failed(error.localizedDescription)
        }
        if UIApplication.shared.applicationState == .background { link.disconnect() }
    }

    func enteredBackground() {
        guard !isWorking else { return }
        stopLive()
        link.disconnect()
    }

    // MARK: Live heart rate

    func startLive() async {
        if !link.isConnected { await sync() }
        guard setup == .done, link.isConnected, !isWorking, !isLive else { return }
        isLive = true
        beats = []
        link.send(Command.enableNotifications)
        liveTask = Task { [link] in
            // The ring falls back to automatic after about 20 seconds.
            while !Task.isCancelled {
                link.send(Command.setFeature(.daytimeHeartRate, mode: FeatureMode.connectedLive))
                link.send(Command.subscribe(.daytimeHeartRate, enabled: true))
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func stopLive() {
        guard isLive else { return }
        link.send(Command.setFeature(.daytimeHeartRate, mode: FeatureMode.automatic))
        link.send(Command.subscribe(.daytimeHeartRate, enabled: false))
        endLive()
    }

    private func endLive() {
        liveTask?.cancel()
        liveTask = nil
        isLive = false
        liveBPM = nil
    }

    private func addBeat(_ bpm: Double) {
        guard isLive else { return }
        beats = (beats + [bpm]).suffix(5)
        liveBPM = beats.sorted()[beats.count / 2]
    }
}
