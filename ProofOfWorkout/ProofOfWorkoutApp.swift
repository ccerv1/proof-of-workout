import RingCore
import SwiftUI

@main
struct ProofOfWorkoutApp: App {
    @State private var model: AppModel?
    @State private var failure: String?
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    home.environment(model)
                } else if let failure {
                    ContentUnavailableView(
                        "Can't open history", systemImage: "externaldrive.badge.exclamationmark",
                        description: Text(failure))
                } else {
                    ProgressView()
                }
            }
            .task { await open() }
            .onChange(of: phase) { _, phase in
                switch phase {
                case .active: if let model, model.setup == .done { Task { await model.sync() } }
                case .background: model?.enteredBackground()
                default: break
                }
            }
        }
    }

    private var home: HomeView {
        #if DEBUG
        if model?.isDemo == true { return HomeView(path: Demo.openMetrics) }
        #endif
        return HomeView()
    }

    private func open() async {
        guard model == nil else { return }
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demo") {
                model = AppModel(store: try await Demo.store(), isDemo: true)
                return
            }
            #endif
            let opened = AppModel(store: try HistoryStore(path: AppModel.databaseURL().path))
            model = opened
            if opened.setup == .done { await opened.sync() }
        } catch {
            failure = error.localizedDescription
        }
    }
}
