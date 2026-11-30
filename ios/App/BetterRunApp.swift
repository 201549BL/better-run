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
    @State private var model = RunModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RunTabs(model: model)
                .task { await model.boot() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { model.capture.stopPreviewInBackground() }
                    if phase == .active { model.foreground() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in model.batteryObservation() }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in model.batteryObservation() }
        }
    }
}

private enum RunTab: Hashable { case history, record, account }

struct RunTabs: View {
    @Bindable var model: RunModel
    @State private var selectedTab: RunTab = .record

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                BackendHistoryView(model: model.backend,
                                   showAccount: { selectedTab = .account },
                                   showRecording: { selectedTab = .record })
            }
                .id(model.backend.session?.accountID)
                .tabItem { Label("History", systemImage: "list.bullet.rectangle") }
                .tag(RunTab.history)
            NavigationStack {
                RecordView(model: model, isSelected: selectedTab == .record,
                           showHistory: { selectedTab = .history })
            }
                .tabItem { Label("Record", systemImage: "record.circle") }
                .tag(RunTab.record)
            NavigationStack { BackendAccountView(model: model.backend) }
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
                .tag(RunTab.account)
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != .record { model.capture.stopLocationPreview() }
        }
        .tint(RunStyle.accent)
    }
}
