import SwiftUI
import UIKit
import HealthKitUI

@MainActor enum RecoveryNotice { static var requested = false }
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        RecoveryNotice.requested = options.shouldHandleActiveWorkoutRecovery
        return UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    }
}

@main struct BetterRunApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = Composition.makeModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RunTabs(model: model)
                .task { await model.boot() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { model.capture.stopPreviews() }
                    if phase == .active { model.foreground() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in model.batteryObservation() }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in model.batteryObservation() }
        }
    }
}

private enum RunTab: Hashable { case history, record, account }

struct RunTabs: View {
    let model: RunModel
    @State private var selectedTab: RunTab = .history
    /// Record opens on top of the page the runner is on, so going back leads there. The app opens on it.
    @State private var pages: [RunTab: [TabPage]] = [.history: [.record]]
    @State private var signingIn = false

    private var isRecordOpen: Bool { pages[selectedTab]?.last == .record }

    var body: some View {
        TabView(selection: Binding { selectedTab } set: { if $0 == .record { openRecord() } else { selectedTab = $0 } }) {
            stack(.history) {
                HistoryView(model: model.account, signIn: { signingIn = true }, showRecording: openRecord)
                    .id(model.account.account)
            }
                .tabActsAsButton(1, action: openRecord)
                .tabItem { Label("History", systemImage: "list.bullet.rectangle") }
                .tag(RunTab.history)
            Color.clear
                .tabItem { Label("Record", systemImage: "record.circle") }
                .tag(RunTab.record)
            stack(.account) { AccountView(model: model.account, signIn: { signingIn = true }) }
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
                .tag(RunTab.account)
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .onChange(of: isRecordOpen) {
            if !isRecordOpen { model.capture.stopPreviews() }
        }
        // Signing in rebuilds History, so the sheet belongs to the tabs.
        .sheet(isPresented: $signingIn) { SignInView(model: model.account) }
        .tint(RunStyle.accent)
    }

    private func stack(_ tab: RunTab, @ViewBuilder root: () -> some View) -> some View {
        NavigationStack(path: Binding { pages[tab] ?? [] } set: { pages[tab] = $0 }) {
            root().navigationDestination(for: TabPage.self) { page in
                switch page {
                case .unsynced: UnsyncedRunsView(model: model.account, runs: model, signIn: { signingIn = true })
                case .record:
                    RecordView(model: model, goBack: { pages[tab]?.removeAll { $0 == .record } }, showHistory: {
                        pages[tab]?.removeAll { $0 == .record }
                        pages[.history] = []
                        selectedTab = .history
                    })
                }
            }
        }
    }

    private func openRecord() {
        if !isRecordOpen { pages[selectedTab, default: []].append(.record) }
    }
}
