import SwiftUI
import SwiftData
import UIKit

@MainActor
final class ConditionMonitorAppDelegate: NSObject, UIApplicationDelegate {
    static weak var sharedStore: MockConditionStore?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Self.sharedStore?.startHealthKitBackgroundObservation()
        return true
    }
}

@main
struct MyApp: App {
    @UIApplicationDelegateAdaptor(ConditionMonitorAppDelegate.self) private var appDelegate
    private let modelContainer: ModelContainer
    private let sharedStore: MockConditionStore

    init() {
        let resolvedContainer: ModelContainer
        if let persistent = try? ConditionModelContainerFactory.makePersistent() {
            resolvedContainer = persistent
        } else if let fallback = try? ConditionModelContainerFactory.makeInMemory() {
            resolvedContainer = fallback
        } else {
            fatalError("Unable to initialize SwiftData ModelContainer")
        }
        self.modelContainer = resolvedContainer

        let store = MockConditionStore(modelContainer: resolvedContainer)
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetOnboarding") {
            store.deleteAllAppData()
        }
        self.sharedStore = store
        ConditionMonitorAppDelegate.sharedStore = store
        // 起動直後の早い段階で Observer Query を登録する（重複登録は HealthKitService 側で防止）
        store.startHealthKitBackgroundObservation()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: sharedStore)
        }
        .modelContainer(modelContainer)
    }
}
