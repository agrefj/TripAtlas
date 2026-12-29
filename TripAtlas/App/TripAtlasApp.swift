import SwiftUI
import SwiftData

@main
struct TripAtlasApp: App {
    @State private var importer = TripImporter()
    @State private var demoImporter = TripImporter(demo: true)
    @State private var boundaries = BoundaryStore()
    @State private var session = AppSession()

    private let container: ModelContainer = {
        do {
            return try ModelContainer(for: Trip.self, DismissedSuggestion.self)
        } catch {
            fatalError("Не удалось открыть хранилище поездок: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            Group {
                if session.isDemo {
                    HomeView()
                        .environment(demoImporter)
                        .modelContainer(DemoData.container)
                        .safeAreaInset(edge: .bottom) {
                            if !AppSession.isScreenshotMode { DemoExitBar() }
                        }
                } else {
                    HomeView()
                        .environment(importer)
                        .modelContainer(container)
                }
            }
            .id(session.isDemo)
            .environment(boundaries)
            .environment(session)
            .fullScreenCover(isPresented: Binding(get: { session.needsOnboarding }, set: { _ in })) {
                OnboardingView()
                    .environment(session)
            }
        }
    }
}
