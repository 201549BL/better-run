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
            rootView
                .task { await model.boot() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { model.capture.stopPreviews() }
                    if phase == .active { model.foreground() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in model.batteryObservation() }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in model.batteryObservation() }
        }
    }

    @ViewBuilder private var rootView: some View {
        #if BETTER_RUN_RUNE
        RuneAppView(model: model)
        #else
        RunTabs(model: model)
        #endif
    }
}

private enum RunTab: Hashable { case history, record, account }

struct RunTabs: View {
    @Bindable var model: RunModel
    #if BETTER_RUN_RUNE
    var runeStats: ((RuneRecordStats) -> AnyView)? = nil
    var runeSplits: (([RuneSplit]) -> AnyView)? = nil
    var runeAccountStatus: (() -> AnyView)? = nil
    #endif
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
                recordScreen
            }
                .tabItem { Label("Record", systemImage: "record.circle") }
                .tag(RunTab.record)
            NavigationStack { accountScreen }
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
                .tag(RunTab.account)
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != .record { model.capture.stopPreviews() }
        }
        .tint(RunStyle.accent)
    }

    private var recordScreen: some View {
        #if BETTER_RUN_RUNE
        RecordView(model: model, isSelected: selectedTab == .record,
                   showHistory: { selectedTab = .history },
                   runeStats: selectedTab == .record ? runeStats : nil,
                   runeSplits: selectedTab == .record ? runeSplits : nil)
        #else
        RecordView(model: model, isSelected: selectedTab == .record,
                   showHistory: { selectedTab = .history })
        #endif
    }

    @ViewBuilder private var accountScreen: some View {
        #if BETTER_RUN_RUNE
        if selectedTab == .account, let runeAccountStatus { runeAccountStatus() }
        else { BackendAccountView(model: model.backend) }
        #else
        BackendAccountView(model: model.backend)
        #endif
    }
}
