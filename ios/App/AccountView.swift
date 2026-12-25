import SwiftUI

struct AccountView: View {
    let model: AccountModel
    let runs: RunModel
    let signIn: () -> Void
    @State private var confirmingSignOut = false

    var body: some View {
        List {
            if !model.isConfigured {
                Text("The Better Run server is not configured for this build.").foregroundStyle(.secondary)
            } else if model.account != nil {
                signedIn
            } else {
                signedOut
            }
            if !model.unsynced.isEmpty {
                Section { UnsyncedRunsLink(model: model, runs: runs, signIn: signIn) }
            }
            if model.account != nil {
                Section {
                    Button("Sign out", role: .destructive) { confirmingSignOut = true }
                        .disabled(model.accountBusy)
                        .accessibilityIdentifier("account.signOut")
                        .confirmationDialog("Sign out of Better Run?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                        } message: {
                            Text(model.pendingForAccount.isEmpty
                                 ? "Your runs stay in your account."
                                 : "Some runs haven’t uploaded yet. They stay on this iPhone, and upload when you sign in to this account again.")
                        }
                }
            }
        }
        .navigationTitle("Account")
        .task(id: model.account) { await model.refreshPending() }
    }

    private var signedIn: some View {
        Section {
            HStack(spacing: 14) {
                AccountSymbol(name: "person.crop.circle.badge.checkmark")
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.owner?.handle ?? "Your account").font(.headline)
                    Text("Signed in").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account.signedIn")
            if let issue = model.accountIssue { Text(issue).foregroundStyle(.secondary) }
        } footer: {
            Text("New runs upload to this account’s private space, not to a Better Run server.")
        }
    }

    /// The owner outlives an expired session, so its runs only wait for the next sign-in.
    private var signedOut: some View {
        Section {
            VStack(spacing: 0) {
                AccountRoute(ended: model.owner != nil)
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.owner == nil ? "Save runs to your account" : "Sign in again")
                            .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        Text(model.owner.map { "Your session\($0.handle.map { " for \($0)" } ?? "") has ended. New runs wait on this iPhone." }
                             ?? "Use Bluesky or another AT Protocol account. Runs go to its private space.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button("Sign in", action: signIn)
                        .buttonStyle(RecordActionStyle())
                        .accessibilityIdentifier("account.signIn")
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .listRowInsets(EdgeInsets())
            if let issue = model.accountIssue { Text(issue).foregroundStyle(.secondary) }
        } footer: {
            if model.owner == nil {
                Text("You can record without an account and add those runs later.")
            }
        }
    }
}

/// A route from this iPhone to the account. Signing in completes it.
private struct AccountRoute: View {
    let ended: Bool

    var body: some View {
        HStack(spacing: 10) {
            stop("iphone", filled: true)
            Line()
                .stroke(RunStyle.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, 9]))
                .frame(height: 3)
            stop(ended ? "exclamationmark" : "person.fill", filled: false)
        }
        .padding(.horizontal, 56)
        .frame(maxWidth: .infinity, minHeight: 112)
        .background(RunStyle.accent.opacity(0.08))
        .accessibilityHidden(true)
    }

    private func stop(_ symbol: String, filled: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(filled ? Color.white : RunStyle.accent)
            .frame(width: 52, height: 52)
            .background(filled ? RunStyle.action : RunStyle.surface, in: Circle())
            .overlay { if !filled { Circle().strokeBorder(RunStyle.accent, lineWidth: 2) } }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

struct AccountSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.title2.weight(.semibold))
            .foregroundStyle(RunStyle.accent)
            .frame(width: 48, height: 48)
            .background(RunStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}
