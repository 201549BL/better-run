#if BETTER_RUN_RUNE
import SwiftUI

@MainActor
struct RuneAppView: View {
    let model: RunModel
    @State private var host = RuneViewHost()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        RunTabs(model: model, runeStats: recordStats, runeSplits: recentSplits, runeAccountStatus: accountStatusRenderer)
    }

    private var accountStatusRenderer: (() -> AnyView)? {
        guard !model.backend.isConfigured, model.backend.unassigned.isEmpty, dynamicTypeSize == .large else { return nil }
        return accountStatus
    }

    private func accountStatus() -> AnyView {
        AnyView(surface(RuneSurfaceSnapshot(surface: .account))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Account"))
    }

    private func recordStats(_ stats: RuneRecordStats) -> AnyView {
        AnyView(surface(RuneSurfaceSnapshot(surface: .recordCompact, recordStats: stats)))
    }

    private func recentSplits(_ splits: [RuneSplit]) -> AnyView {
        AnyView(surface(RuneSurfaceSnapshot(surface: .recordSplits, recentSplits: splits)))
    }

    private func surface(_ snapshot: RuneSurfaceSnapshot) -> some View {
        RuneContainer(host: host, snapshot: snapshot.encode())
    }
}
#endif
