import Atproto
import AuthenticationServices
import RecorderCore
import SwiftUI

/// Asks for a handle, opens the account's own approval page, then offers the runs recorded so far.
struct SignInView: View {
    let model: AccountModel
    @AppStorage("atprotoHandle") private var handle = ""
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    @State private var attempt: Task<Void, Never>?
    @State private var issue: String?
    @State private var offered: [RunRecord] = []

    private var signingIn: Bool { attempt != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if offered.isEmpty { handleStep } else { runsStep }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if offered.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            attempt?.cancel()
                            dismiss()
                        }
                        .accessibilityIdentifier("signIn.cancel")
                    }
                }
            }
        }
        .interactiveDismissDisabled(signingIn)
    }

    // ── Handle ──

    @ViewBuilder private var handleStep: some View {
        heading("Sign in", symbol: "person.crop.circle",
                text: "Enter the handle of your Bluesky or other AT Protocol account.")
        VStack(alignment: .leading, spacing: 10) {
            TextField("name.bsky.social", text: $handle)
                .textContentType(.username)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .focused($editing)
                .onSubmit(signIn)
                .disabled(signingIn)
                .padding(16)
                .background(RunStyle.wash, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("Handle")
                .accessibilityIdentifier("account.handle")
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(.red)
                    .accessibilityIdentifier("signIn.issue")
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Button(action: signIn) {
                if signingIn { ProgressView().accessibilityLabel("Signing in") } else { Text("Continue") }
            }
            .buttonStyle(RecordActionStyle())
            .disabled(signingIn || handle.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityIdentifier("signIn.continue")
            Text("Next, you approve Better Run on your account’s own page. Better Run never sees your password.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { editing = true }
    }

    private func signIn() {
        guard !signingIn else { return }
        let webAuthentication = webAuthentication
        issue = nil
        editing = false
        attempt = Task {
            defer { attempt = nil }
            do {
                try await model.signIn(handle: handle) { page, callback in
                    guard let host = callback.host() else { throw CancellationError() }
                    return try await webAuthentication.authenticate(using: page, callback: .https(host: host, path: callback.path()),
                                                                    additionalHeaderFields: [:])
                }
                guard model.account != nil else { return }
                offered = model.unassigned
                if offered.isEmpty { dismiss() }
            } catch is CancellationError {
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            } catch AtprotoError.unavailable {
                issue = "Better Run couldn’t reach your account’s server. Check your connection, then try again."
            } catch { issue = AccountModel.message(for: error) }
        }
    }

    // ── Runs recorded before signing in ──

    @ViewBuilder private var runsStep: some View {
        let count = offered.count
        heading("You’re signed in", symbol: "checkmark.circle",
                text: count == 1
                    ? "One run is only on this iPhone. Add it to \(model.owner?.handle ?? "your account")?"
                    : "\(count) runs are only on this iPhone. Add them to \(model.owner?.handle ?? "your account")?")
        VStack(spacing: 12) {
            Button(count == 1 ? "Add run" : "Add \(count) runs") {
                let runs = offered
                Task { await model.addToAccount(runs) }
                dismiss()
            }
            .buttonStyle(RecordActionStyle())
            .accessibilityIdentifier("signIn.addRuns")
            Button("Not now") { dismiss() }
                .buttonStyle(RecordActionStyle(primary: false))
        }
        Text("You can also do this later from Not synced in History. A run can’t move to another account once you add it.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func heading(_ title: String, symbol: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            AccountSymbol(name: symbol)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(text).foregroundStyle(.secondary)
            }
        }
    }
}
