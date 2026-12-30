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
    @State private var selectedTab: RunTab = .record
    /// Where Record's back key leads. The app opens on Record, and then it is History.
    @State private var tabBeforeRecord: RunTab = .history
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
                RecordView(model: model, isSelected: selectedTab == .record,
                           goBack: { selectedTab = tabBeforeRecord }, showHistory: { selectedTab = .history })
            }
                .tabItem { Label("Record", systemImage: "record.circle") }
                .tag(RunTab.record)
            NavigationStack { AccountView(model: model.account, runs: model, signIn: { signingIn = true }) }
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
                .tag(RunTab.account)
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .onChange(of: selectedTab) { previous, tab in
            if tab == .record { tabBeforeRecord = previous } else { model.capture.stopPreviews() }
        }
        // Signing in rebuilds History, so the sheet belongs to the tabs.
        .sheet(isPresented: $signingIn) { SignInView(model: model.account) }
        .tint(RunStyle.accent)
    }
}
