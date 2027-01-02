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

struct PilotAccountPage: View {
    @ObservedObject var model: PilotAccountModel
    let user: PilotUser

    var body: some View {
        SettingsPage(title: "Account") {
            SettingsSection(title: "Signed in as") {
                Text(user.email).textStyle(.body).settingsRow()
                Button { Task { await model.signOut() } } label: { Text("Sign out").settingsRow() }
                    .disabled(model.isDeleting)
                    .accessibilityIdentifier("pilot.signOut")
            }
            PilotDeleteAccountButton(model: model).frame(minHeight: 44)
            if let message = model.errorMessage {
                Text(message).textStyle(.small, .tertiaryAccent)
                    .accessibilityIdentifier("pilot.error")
            }
        }
    }
}

/// Only admins can open this.
struct PilotTestingPage: View {
    let model: PilotAccountModel
    @State private var report: PilotAlertReport?
    @State private var errorMessage: String?
    @State private var isSending = false
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var ttsService: TTSService

    var body: some View {
        SettingsPage(title: "Testing") {
            SettingsSection(title: "Alerts") {
                Button { Task { await sendTestAlert() } } label: {
                    Text(isSending ? "Sending…" : "Send a test alert").settingsRow()
                }
                .disabled(isSending)
                .accessibilityIdentifier("testing.alert")
                if let report {
                    Text("\(report.test)\n\(report.lastDaily())").textStyle(.small)
                        .accessibilityIdentifier("testing.alert.result")
                }
                if let errorMessage {
                    Text(errorMessage).textStyle(.small, .tertiaryAccent)
                }
            }
            SettingsSection(title: "Voice in use") {
                Text(ttsService.voiceInUse?.rawValue ?? "Nothing is playing").textStyle(.body).settingsRow()
                    .accessibilityIdentifier("testing.voice")
            }
            SettingsSection(title: "Read marks") {
                Button { appState.markAllUnread() } label: { Text("Mark all as unread").settingsRow() }
                    .disabled(!appState.hasReadMarks)
                    .accessibilityIdentifier("testing.markAllUnread")
            }
        }
    }

    private func sendTestAlert() async {
        isSending = true; report = nil; errorMessage = nil
        do { report = try await model.sendTestAlert() }
        catch { errorMessage = (error as? PilotError)?.localizedDescription ?? "Couldn’t connect. Check your connection and try again." }
        isSending = false
    }
}

/// Only admins can open this.
struct PilotInvitePage: View {
    let model: PilotAccountModel
    @State private var people = 1
    @State private var code: String?
    @State private var errorMessage: String?
    @State private var isCreating = false

    var body: some View {
        SettingsPage(title: "Invitations") {
            Text("Create a code for people to enter after they sign in. It expires in 90 days.")
                .textStyle(.small)
            Picker("Number of people", selection: $people) {
                ForEach([1, 5, 20], id: \.self) { Text($0 == 1 ? "1 person" : "\($0) people").tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("pilot.invite.people")
            Button { Task { await create() } } label: { Text(isCreating ? "Creating…" : "Create code").settingsRow() }
                .disabled(isCreating)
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
