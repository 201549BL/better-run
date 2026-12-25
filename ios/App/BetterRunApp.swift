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
    @State private var signingIn = false

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                HistoryView(model: model.account, runs: model,
                            signIn: { signingIn = true },
                            showRecording: { selectedTab = .record })
            }
                .id(model.account.account)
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
        // Signing in rebuilds History, so the sheet belongs to the tabs.
        .sheet(isPresented: $signingIn) { SignInView(model: model.account) }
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
        else { AccountView(model: model.account, runs: model, signIn: { signingIn = true }) }
        #else
        AccountView(model: model.account, runs: model, signIn: { signingIn = true })
        #endif
    }
}
