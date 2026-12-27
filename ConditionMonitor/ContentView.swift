import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .condition
    @State private var store: MockConditionStore
    @State private var showingOnboarding: Bool

    init(store: MockConditionStore) {
        let args = ProcessInfo.processInfo.arguments
        _store = State(initialValue: store)
        let skipOnboardingForUITest = args.contains("-uiTestingSkipOnboarding")
        _showingOnboarding = State(
            initialValue: !skipOnboardingForUITest && store.shouldShowOnboardingOnLaunch
        )
    }

    init(modelContainer: ModelContainer? = nil) {
        let args = ProcessInfo.processInfo.arguments
        let initialStore = MockConditionStore(modelContainer: modelContainer)
        if args.contains("-uiTestingResetOnboarding") {
            initialStore.deleteAllAppData()
        }
        self.init(store: initialStore)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("コンディション", systemImage: "heart.text.square", value: .condition) {
                ConditionView(store: store)
            }

            Tab("履歴", systemImage: "chart.line.uptrend.xyaxis", value: .history) {
                HistoryView(store: store)
            }

            Tab("設定", systemImage: "gearshape", value: .settings) {
                SettingsView(store: store)
            }
        }
        .fullScreenCover(isPresented: $showingOnboarding) {
            OnboardingFlowView(store: store, isRerun: false) {
                showingOnboarding = false
                store.ensureHealthKitObserversRegistered()
                Task {
                    await store.enableHealthKitBackgroundDeliveryIfNeeded()
                    await store.handleAppActivation()
                }
            }
            .interactiveDismissDisabled(true)
        }
        .task {
            store.ensureHealthKitObserversRegistered()
            if !showingOnboarding {
                await store.handleAppActivation()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                store.ensureHealthKitObserversRegistered()
                if !showingOnboarding {
                    Task {
                        await store.handleAppActivation()
                    }
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
