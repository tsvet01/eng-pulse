import SwiftUI

/// A page of Settings: the standard header over one scrolling column.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.sectionSpacing, content: content)
                .padding(.horizontal, DesignTokens.pagePadding)
                .padding(.top, DesignTokens.pageTop)
                .padding(.bottom, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
        .readableHeader()
        .background(Color.surface)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A small label with plain rows under it, like the sections of a brief.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .textStyle(.small)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// The same space around every row, with one line or two.
    func settingsRow() -> some View {
        padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// The pages inside Settings.
enum SettingsRoute: Hashable, CaseIterable { case account, interests, invitations, testing }

/// A row that opens another page.
struct PageLink: View {
    let title: String
    var detail: String?
    let id: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).textStyle(.body)
                    if let detail { Text(detail).textStyle(.small) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .textStyle(.small)
                    .accessibilityHidden(true)
            }
            .settingsRow()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct SettingsView: View {
    var services = AppServices.shared
    @Binding var path: NavigationPath
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject var appState: AppState
    @Environment(\.openURL) private var openURL
    @AppStorage("ttsSpeechRate") private var speechRate: Double = 0.55
    @AppStorage(OfflineAudio.key) private var offlineAudio = OfflineAudio.week

    @State private var showClearCacheAlert = false
    @State private var readCount: Int = 0
    @State private var cacheSize: String = "—"

    var body: some View {
        SettingsPage(title: "Settings") {
            if let account {
                SettingsSection(title: "Account") {
                    PageLink(title: account.user.email, id: "settings.account") { open(.account) }
                }
            }

            SettingsSection(title: "Briefs") {
                if let context = services.pilotReader {
                    PilotPreferencesSettingsLink(model: context.preferences) { open(.interests) }.id(context.id)
                }
                if let account, account.user.canUsePush, let push = account.model.push {
                    PilotPushSettings(model: push, preference: services.pilotReader?.pushPreference)
                }
                valueRow("Speech rate", rateLabel)
                Slider(value: $speechRate, in: 0.25...0.75, step: 0.05)
                    .tint(.accentColor)
                    .accessibilityLabel("Speech rate")
                    .accessibilityValue(rateLabel)
            }

            if PilotBuild.allowsLegacyServices {
                // Notification delivery is controlled by iOS; the former local
                // toggle and delivery-time value did not update a subscription.
                SettingsSection(title: "Notifications") {
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    } label: {
                        Text("Open notification settings").settingsRow()
                    }
                }
                SettingsSection(title: "Archive") {
                    valueRow("Your feedback", "\(readCount) articles rated")
                }
            }

            SettingsSection(title: "Storage") {
                if services.pilotReader != nil { offlineAudioChoice }
                adaptiveRow {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Saved briefs").textStyle(.body)
                        Text(cacheSize).textStyle(.small)
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                    Button("Clear cache") { showClearCacheAlert = true }
                        .frame(minHeight: 44)
                }
                .settingsRow()
            }

            if account?.user.isAdmin == true {
                SettingsSection(title: "Admin") {
                    PageLink(title: "Invitations", id: "settings.invitations") { open(.invitations) }
                    PageLink(title: "Testing", id: "settings.testing") { open(.testing) }
                }
            }

            SettingsSection(title: "About") {
                if account != nil {
                    Link(destination: PilotConfiguration.privacyPolicy) { Text("Privacy policy").settingsRow() }
                }
                valueRow("Version", "\(appVersion) (\(appBuild))")
            }
        }
        .navigationDestination(for: SettingsRoute.self) { page($0).quickPage() }
        .task {
            if PilotBuild.allowsLegacyServices { loadReadCount() }
            await loadCacheSize()
        }
        .onChange(of: appState.savedAudio) { Task { await loadCacheSize() } }
        .alert("Clear cache?", isPresented: $showClearCacheAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive) {
                clearCache()
            }
        } message: {
            Text("This will remove all saved briefs and their audio. You'll need internet to open them again.")
        }
    }

    private var account: (model: PilotAccountModel, user: PilotUser)? {
        guard let model = services.pilotAccountModel, case .admitted(_, let user) = model.phase else { return nil }
        return (model, user)
    }

    private func open(_ page: SettingsRoute) {
        if path.count == 1 { $path.open(page) } // A double tap opens it once.
    }

    @ViewBuilder
    private func page(_ page: SettingsRoute) -> some View {
        switch page {
        case .account: if let account { PilotAccountPage(model: account.model, user: account.user) }
        case .interests: if let context = services.pilotReader { PilotPreferencesView(model: context.preferences) }
        case .invitations: if let account { PilotInvitePage(model: account.model) }
        case .testing: if let account { PilotTestingPage(model: account.model) }
        }
    }

    private var offlineAudioChoice: some View {
        let row = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 24))
        return VStack(alignment: .leading, spacing: 0) {
            Text("Offline audio").textStyle(.body)
            row {
                ForEach(OfflineAudio.allCases, id: \.self) { choice in
                    let word = choice == .off ? "Off" : "\(choice.rawValue) briefs"
                    Button { choose(choice) } label: { ChoiceLabel(word: word, isSelected: offlineAudio == choice) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Offline audio: \(word)")
                        .accessibilityAddTraits(offlineAudio == choice ? .isSelected : [])
                        .accessibilityIdentifier("settings.offlineAudio.\(choice.rawValue)")
                }
            }
            Text(offlineAudioNote).textStyle(.small)
        }
        .settingsRow()
    }

    private var offlineAudioNote: String {
        switch offlineAudio {
        case .off: "Audio is saved when you play it."
        case .week: "The newest briefs, saved on Wi-Fi. About 25 MB."
        case .month: "The newest briefs, saved on Wi-Fi. About 100 MB."
        }
    }

    private func choose(_ choice: OfflineAudio) {
        guard choice != offlineAudio else { return }
        offlineAudio = choice
        appState.offlineAudioChanged()
        Task {
            await appState.download?.value
            await loadCacheSize()
        }
    }

    private func valueRow(_ title: String, _ value: String) -> some View {
        adaptiveRow {
            Text(title).textStyle(.body)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            Text(value).textStyle(.body, .onSurfaceVariant)
        }
        .settingsRow()
        .accessibilityElement(children: .combine)
    }

    private var adaptiveRow: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout())
    }

    // MARK: - Computed helpers

    private func loadReadCount() {
        let prefixes = ["feedback_selection_", "feedback_summary_"]
        let urls = UserDefaults.standard.dictionaryRepresentation().compactMap { key, value -> String? in
            guard let feedback = value as? String, !feedback.isEmpty,
                  let prefix = prefixes.first(where: { key.hasPrefix($0) }) else { return nil }
            return String(key.dropFirst(prefix.count))
        }
        readCount = Set(urls).count
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    private var rateLabel: String {
        speechRate < 0.35 ? "Slow" : speechRate > 0.65 ? "Fast" : "Normal"
    }

    private func loadCacheSize() async {
        cacheSize = await appState.formattedCacheSize()
    }

    private func clearCache() {
        Task {
            await appState.clearCache()
            await loadCacheSize()
        }
    }
}

private struct PilotPushPreferenceControl: View {
    @ObservedObject var model: PilotPushPreferenceModel
    @ObservedObject var device: PilotPushModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let enabled = model.notifyPush {
                Toggle("Daily brief alerts", isOn: Binding(
                    get: { enabled && device.status == .ready },
                    set: { next in Task { await model.set(next, registering: device) } }
                ))
                .textStyle(.body)
                .tint(.accentColor)
                .disabled(model.isBusy || !model.isActive || device.status == .unavailable || device.status == .disconnecting)
                .accessibilityIdentifier("pilot.push.preference")
                .frame(minHeight: 44)

                if enabled && device.status == .ready {
                    Text("Turning this off pauses alerts on all your devices.")
                        .textStyle(.small)
                }
                if enabled && device.status != .ready {
                    Text("Your account has alerts enabled. This iPhone still needs setup.")
                        .textStyle(.small)
                    Button("Pause alerts on all devices") { Task { await model.set(false) } }
                        .multilineTextAlignment(.leading)
                        .disabled(model.isBusy || !model.isActive)
                        .accessibilityIdentifier("pilot.push.pauseAll")
                }
                if model.isBusy {
                    ProgressView("Updating alerts…")
                        .textStyle(.small)
                }
            } else if model.errorMessage == nil {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading daily alert preference…")
                        .textStyle(.small)
                }
            }

            if let message = model.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Text(message)
                        .textStyle(.small, .tertiaryAccent)
                        .accessibilityIdentifier("pilot.push.preference.error")
                    Spacer(minLength: 8)
                    Button("Retry") { Task { await model.load() } }
                        .disabled(model.isBusy || !model.isActive)
                        .accessibilityIdentifier("pilot.push.preference.retry")
                }
            }
        }
        .task { await model.load() }
    }
}

private struct PilotPushSettings: View {
    @ObservedObject var model: PilotPushModel
    let preference: PilotPushPreferenceModel?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let preference {
                PilotPushPreferenceControl(model: preference, device: model)
                    .id(ObjectIdentifier(preference))
            }
            switch model.status {
            case .unavailable:
                Text("Connect to verify your pilot access before registering this iPhone.").textStyle(.small)
            case .off:
                Text("Turn on daily brief alerts to set up this iPhone.").textStyle(.small)
            case .connecting:
                Text("Connecting this iPhone…").textStyle(.small)
            case .ready:
                EmptyView()
            case .disconnecting:
                Text("Disconnecting this iPhone…").textStyle(.small)
            case .denied:
                Text("Allow notifications in iOS Settings, then turn on daily brief alerts.").textStyle(.small)
                Button("Open notification settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            case .failed(let message):
                Text(message).textStyle(.small)
                Text("Turn on daily brief alerts to try again.").textStyle(.small)
            }
        }
        .padding(.bottom, 8)
    }
}

#Preview {
    SettingsView(path: .constant(NavigationPath()))
        .environmentObject(AppState())
        .environmentObject(TTSService())
}
