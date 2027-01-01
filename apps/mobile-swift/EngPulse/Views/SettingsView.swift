import SwiftUI

/// A small label with plain controls under it, like the sections of a brief.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .textStyle(.small)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var ttsService: TTSService
    @Environment(\.openURL) private var openURL
    @AppStorage("ttsSpeechRate") private var speechRate: Double = 0.55
    @AppStorage("ttsPitch") private var pitch: Double = 1.0
    @AppStorage("ttsVoice") private var selectedVoice: String = Neural2Voice.maleJ.rawValue

    @State private var showClearCacheAlert = false
    @State private var readCount: Int = 0
    @State private var cacheSize: String = "—"

    var body: some View {
        ScrollView {
            VStack(spacing: DesignTokens.sectionSpacing) {

                // Listening
                SettingsSection(title: "Listening") {
                    VStack(alignment: .leading, spacing: 4) {
                        adaptiveRow {
                            Text("Speech rate").textStyle(.body)
                            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                            Text(rateLabel).textStyle(.body, .onSurfaceVariant)
                        }
                        Slider(value: $speechRate, in: 0.25...0.75, step: 0.05)
                            .tint(.accentColor)
                            .accessibilityLabel("Speech rate")
                            .accessibilityValue(rateLabel)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        adaptiveRow {
                            Text("Voice pitch").textStyle(.body)
                            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                            Text(pitchLabel).textStyle(.body, .onSurfaceVariant)
                        }
                        Slider(value: $pitch, in: 0.5...1.5, step: 0.1)
                            .tint(.accentColor)
                            .accessibilityLabel("Voice pitch")
                            .accessibilityValue(pitchLabel)
                    }
                }

                if PilotBuild.allowsLegacyServices {
                // Notification delivery is controlled by iOS; the former local
                // toggle and delivery-time value did not update a subscription.
                SettingsSection(title: "Notifications") {
                    Text("Manage alerts, sounds, and badges in iOS Settings.")
                        .textStyle(.small)
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    } label: {
                        Label("Open notification settings", systemImage: "arrow.up.right.square")
                            .frame(minHeight: 44)
                    }
                }

                // Archive
                SettingsSection(title: "Archive") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your feedback").textStyle(.body)
                            Text("\(readCount) articles rated")
                                .textStyle(.small)
                        }
                        Spacer()
                    }
                }

                } else if let model = AppServices.shared.pilotAccountModel,
                          case .admitted(_, let user) = model.phase {
                    if user.canUsePush, let push = model.push {
                        PilotPushSettings(model: push, preference: AppServices.shared.pilotReader?.pushPreference)
                    }
                    PilotAccountSettings(model: model, user: user)
                }

                if let context = AppServices.shared.pilotReader {
                    PilotPreferencesSettingsLink(model: context.preferences).id(context.id)
                }

                // Infrastructure
                SettingsSection(title: "Storage") {
                    adaptiveRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Saved articles").textStyle(.body)
                            Text(cacheSize)
                                .textStyle(.small)
                        }
                        if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                        Button("Clear cache") { showClearCacheAlert = true }
                            .frame(minHeight: 44)
                    }
                }

                // About
                SettingsSection(title: "About") {
                    VStack(spacing: 8) {
                        PulseMark(size: 56)
                        Text("Eng Pulse")
                            .textStyle(.heading)
                        Text("Version \(appVersion) · Build \(appBuild)")
                            .textStyle(.small)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.top, DesignTokens.pageTop)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .readableHeader()
        .background(Color.surface)
        .scrollContentBackground(.hidden)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if PilotBuild.allowsLegacyServices { loadReadCount() }
            await loadCacheSize()
        }
        .alert("Clear cache?", isPresented: $showClearCacheAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive) {
                clearCache()
            }
        } message: {
            Text("This will remove all downloaded articles. You'll need internet to read them again.")
        }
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

    private var pitchLabel: String {
        pitch < 0.7 ? "Low" : pitch > 1.3 ? "High" : "Normal"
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

                Text("Turning on sets up alerts on this iPhone. Turning off pauses daily alerts across your registered devices.")
                    .textStyle(.small)
                if enabled && device.status != .ready {
                    Text("Your account has alerts enabled. This iPhone still needs setup.")
                        .textStyle(.small)
                    Button("Pause alerts on all devices") { Task { await model.set(false) } }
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
        SettingsSection(title: "Push notifications") {
            if let preference {
                PilotPushPreferenceControl(model: preference, device: model)
                    .id(ObjectIdentifier(preference))
                if model.status != .ready { Divider() }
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
    }
}

#Preview {
    SettingsView()
        .environmentObject(AppState())
        .environmentObject(TTSService())
}
