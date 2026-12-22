import RingCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("goalActiveMinutes") private var activeGoal = 30.0
    @AppStorage("goalTimeInBed") private var bedGoal = 8.0
    @State private var records: Int?
    @State private var export: URL?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Daily goals") {
                    Stepper("Active minutes: \(Int(activeGoal))", value: $activeGoal, in: 5...240, step: 5)
                    Stepper("Time in bed: \(Metric.timeInBed.text(bedGoal))", value: $bedGoal, in: 4...12, step: 0.5)
                }
                Section {
                    ForEach(RingFeature.allCases) { feature in
                        Toggle(feature.name, isOn: Binding(
                            get: { model.recording[feature] ?? false },
                            set: { on in Task { await model.setRecording(feature, on: on) } }))
                            .disabled(model.recording[feature] == nil || model.isWorking)
                    }
                } header: {
                    Text("Ring recording")
                } footer: {
                    Text("Changes what the ring measures by itself. Available after a sync, if the ring supports it.")
                }
                Section {
                    LabeledContent("Ring records", value: records.map { $0.formatted() } ?? "–")
                    Button("Prepare daily values (CSV)") { prepare("daily.csv") }
                    Button("Prepare full database (SQLite)") { prepare("history.sqlite") }
                    if let export {
                        ShareLink("Save or share \(export.lastPathComponent)", item: export)
                    }
                    if let failure { Text(failure).foregroundStyle(.secondary) }
                } header: {
                    Text("Your data")
                } footer: {
                    Text("Everything stays on this iPhone and is left out of backups. Deleting the app deletes the history, so export a copy now and then. Exports are not encrypted.")
                }
                if let firmware = model.firmware {
                    Section { LabeledContent("Ring firmware", value: firmware) }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task(id: model.revision) { records = try? await model.store.eventCount() }
            .onDisappear { removeExport() }
        }
    }

    private func prepare(_ name: String) {
        Task {
            removeExport()
            failure = nil
            let file = URL.temporaryDirectory.appending(path: name)
            do {
                try? FileManager.default.removeItem(at: file)
                if name.hasSuffix("csv") {
                    try await model.store.dailyCSV().write(to: file, atomically: true, encoding: .utf8)
                } else {
                    try await model.store.export(to: file.path)
                }
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
                export = file
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func removeExport() {
        if let export { try? FileManager.default.removeItem(at: export) }
        export = nil
    }
}
