import SwiftUI

struct PilotDeleteAccountButton: View {
    @ObservedObject var model: PilotAccountModel
    @State private var confirms = false

    var body: some View {
        Button(model.isBusy ? "Please wait…" : "Delete account", role: .destructive) { confirms = true }
            .disabled(model.isBusy)
            .accessibilityIdentifier("pilot.deleteAccount")
            .alert("Delete your account?", isPresented: $confirms) {
                Button("Cancel", role: .cancel) { }
                Button("Delete account", role: .destructive) { Task { await AppServices.shared.deleteAccount() } }
            } message: {
                Text("This permanently deletes your account, ratings and interests. If you used Sign in with Apple, you can also remove Eng Pulse from your Apple Account in iPhone Settings.")
            }
    }
}

struct PilotAccountSettings: View {
    @ObservedObject var model: PilotAccountModel
    let user: PilotUser

    var body: some View {
        SettingsSection(title: "Account") {
            VStack(alignment: .leading, spacing: 0) {
                Text(user.email).textStyle(.body)
                Button("Sign out") { Task { await model.signOut() } }
                    .disabled(model.isDeleting)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("pilot.signOut")
                Link("Privacy policy", destination: PilotConfiguration.privacyPolicy)
                    .frame(minHeight: 44)
                PilotDeleteAccountButton(model: model).frame(minHeight: 44)
            }
            if let message = model.errorMessage {
                Text(message).textStyle(.small, .tertiaryAccent)
                    .accessibilityIdentifier("pilot.error")
            }
        }
        if user.isAdmin {
            PilotInviteSettings(model: model)
            PilotTestingSettings()
        }
    }
}

/// Only admins see this.
private struct PilotTestingSettings: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var ttsService: TTSService

    var body: some View {
        SettingsSection(title: "Testing") {
            VStack(alignment: .leading, spacing: 2) {
                Text("Voice in use").textStyle(.body)
                Text(ttsService.voiceInUse?.rawValue ?? "Nothing is playing").textStyle(.small)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("testing.voice")
            Button("Mark all as unread") { appState.markAllUnread() }
                .disabled(!appState.hasReadMarks)
                .frame(minHeight: 44)
                .accessibilityIdentifier("testing.markAllUnread")
        }
    }
}

private struct PilotInviteSettings: View {
    let model: PilotAccountModel
    @State private var people = 1
    @State private var code: String?
    @State private var errorMessage: String?
    @State private var isCreating = false

    var body: some View {
        SettingsSection(title: "Invitations") {
            Text("Create a code for people to enter after they sign in. It expires in 90 days.")
                .textStyle(.small)
            Picker("Number of people", selection: $people) {
                ForEach([1, 5, 20], id: \.self) { Text($0 == 1 ? "1 person" : "\($0) people").tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("pilot.invite.people")
            Button(isCreating ? "Creating…" : "Create code") { Task { await create() } }
                .disabled(isCreating)
                .frame(minHeight: 44)
                .accessibilityIdentifier("pilot.invite.create")
            if let code {
                HStack {
                    Text(code).textStyle(.code).textSelection(.enabled)
                        .accessibilityIdentifier("pilot.invite.code")
                    Spacer()
                    ShareLink(item: code).frame(minHeight: 44)
                }
            }
            if let errorMessage {
                Text(errorMessage).textStyle(.small, .tertiaryAccent)
            }
        }
    }

    private func create() async {
        isCreating = true; code = nil; errorMessage = nil
        do { code = try await model.createInvite(people: people) }
        catch { errorMessage = (error as? PilotError)?.localizedDescription ?? "Couldn’t connect. Check your connection and try again." }
        isCreating = false
    }
}
