import RingCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showsSettings = false
    @State private var today: [Metric: String] = [:]
    @State private var path: [Metric]

    init(path: [Metric] = []) { _path = State(initialValue: path) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if model.setup != .done { SetupSection() }
                statusSection
                Section { YearCard().padding(.vertical, 4) }
                if model.setup == .done {
                    Section { LiveRow() }
                }
                Section("Latest") {
                    ForEach(Metric.allCases) { metric in
                        NavigationLink(value: metric) {
                            LabeledContent {
                                Text(today[metric] ?? "–").monospacedDigit()
                            } label: {
                                Label(metric.title, systemImage: metric.symbol)
                            }
                        }
                    }
                }
            }
            // Rows inside the year card have their own buttons.
            .buttonStyle(.borderless)
            .navigationTitle("Proof of Workout")
            .navigationDestination(for: Metric.self) { MetricView(metric: $0) }
            .toolbar {
                Button("Settings", systemImage: "slider.horizontal.3") { showsSettings = true }
            }
            .sheet(isPresented: $showsSettings) { SettingsView() }
            .refreshable { await model.sync() }
            .task(id: model.revision) { await load() }
        }
    }

    @ViewBuilder private var statusSection: some View {
        switch model.activity {
        case .working(let label):
            Section { HStack(spacing: 12) { ProgressView(); Text(label) } }
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle")
                Button("Try again") { Task { await model.sync() } }
            }
        case .idle:
            if model.setup == .done {
                Section {
                    LabeledContent("Last sync") {
                        if let date = model.lastSync {
                            Text(date, format: .relative(presentation: .named))
                        } else {
                            Text(model.isDemo ? "Demo data" : "Never")
                        }
                    }
                }
            }
        }
    }

    /// Totals show the most recent day; everything else the most recent reading.
    private func load() async {
        var values: [Metric: String] = [:]
        for metric in Metric.allCases {
            if metric.isTotal {
                let start = Calendar.current.date(byAdding: .day, value: -7, to: .now)!
                let day = try? await model.store.daily(metric, from: start, to: .distantFuture).last
                values[metric] = day.map { metric.text($0.value) }
            } else if let sample = try? await model.store.latest(metric) {
                values[metric] = metric.text(sample.value)
            }
        }
        today = values
    }
}

private struct LiveRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Label("Live heart rate", systemImage: "dot.radiowaves.left.and.right")
            Spacer()
            if model.isLive {
                Text(model.liveBPM.map(Metric.heartRate.text) ?? "Waiting for a beat…")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button(model.isLive ? "Stop" : "Start") {
                if model.isLive { model.stopLive() } else { Task { await model.startLive() } }
            }
            .disabled(model.isWorking || model.isDemo)
        }
    }
}

private struct SetupSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsRegistration = false

    var body: some View {
        Section("Set up your ring") {
            switch model.setup {
            case .notConnected:
                Text("Put the ring on its powered charger next to this iPhone. If you use the Oura app, reset the ring there first: a ring only talks to the app it is registered with.")
                Button("Connect to ring") { Task { await model.sync() } }
            case .readyToRegister:
                Text("Ring found\(model.firmware.map { ", firmware \($0)" } ?? ""). Registering gives this iPhone a private key for the ring. The Oura app cannot use the ring until you reset it again.")
                Button("Register this ring") { confirmsRegistration = true }
            case .ownedElsewhere:
                Text("This ring already has another key. In the Oura app, sync one last time, then factory reset the ring. That erases the data on it. Do not set it up in the Oura app again. Then forget the ring in Settings → Bluetooth and reconnect here.")
                Button("Connect again") { Task { await model.register() } }
            case .done:
                EmptyView()
            }
        }
        .disabled(model.isWorking)
        .confirmationDialog("Register this ring?", isPresented: $confirmsRegistration, titleVisibility: .visible) {
            Button("Register") { Task { await model.register() } }
        } message: {
            Text("The key exists only on this iPhone. If you erase or lose the phone, the ring needs another factory reset.")
        }
    }
}
