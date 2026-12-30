import SwiftUI
import UniformTypeIdentifiers

struct APIKeySettingsView: View {
    @AppStorage("aiProvider") private var selectedProvider: String = "anthropic"
    @AppStorage(AIModelCatalog.mainModelKey) private var selectedModel: String = AIModelCatalog.defaultMainModel
    @AppStorage("awsProfile") private var awsProfile: String = "default"
    @AppStorage("awsRegion") private var awsRegion: String = "us-east-1"

    @State private var apiKey: String = ""
    @State private var isKeyVisible = false
    @State private var isSaved = false
    @State private var isValidating = false
    @State private var validationResult: ValidationResult?
    @State private var availableProfiles: [String] = []
    @State private var hasAWSAccess = false
    @State private var hasClaudeConfig = false
    @State private var isSSOLoggingIn = false
    @State private var keychainSaveError: String?
    @State private var keyIsMemoryOnly = false
    /// Every `~/.aws` profile, classified — shared by the per-feature
    /// account pickers below so the file is read once per refresh.
    @State private var describedProfiles: [AWSCredentialLoader.ProfileInfo] = []
    @State private var tab: AISettingsTab = .account
    @State private var mainChecker = ModelAccessChecker()
    @State private var mainRefreshCount = 0
    @State private var mainCheckedRefreshCount = 0
    private var navigation = SettingsNavigation.shared

    init() {}

    private enum ValidationResult {
        case success
        case failure(String)
    }

    private var isAnthropic: Bool { selectedProvider == "anthropic" }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) {
                ForEach(AISettingsTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 12)

            Form {
                switch tab {
                case .account:
                    providerSection
                    if isAnthropic {
                        anthropicSection
                    } else {
                        bedrockSection
                    }
                case .meetingAnalysis:
                    modelSection
                case .screenFrames:
                    FrameAnalysisModelSection(profiles: describedProfiles, isBedrock: !isAnthropic) {
                        refreshAWSProfiles()
                    }
                case .search:
                    EmbeddingModelSection(profiles: describedProfiles) {
                        refreshAWSProfiles()
                    }
                }
            }
            .formStyle(.grouped)
        }
        // Links from other panes name a tab; the picker mirrors it both ways.
        .onAppear { tab = navigation.aiTab }
        .onChange(of: navigation.aiTab) { _, new in tab = new }
        .onChange(of: tab) { _, new in navigation.aiTab = new }
        .onAppear {
            loadAPIKey()
            refreshAWSProfiles()
        }
        .alert("Keychain Error", isPresented: Binding(
            get: { keychainSaveError != nil },
            set: { if !$0 { keychainSaveError = nil } }
        )) {
            Button("OK", role: .cancel) { keychainSaveError = nil }
        } message: {
            Text(keychainSaveError ?? "")
                + Text("\n\nThe API key is held in memory for this session but will not persist after you quit.")
        }
    }

    // MARK: - Provider

    private var providerSection: some View {
        Section {
            Picker("Provider", selection: $selectedProvider) {
                Text("Anthropic API").tag("anthropic")
                Text("AWS Bedrock").tag("bedrock")
            }
            .onChange(of: selectedProvider) {
                validationResult = nil
            }
            // This picker IS the live setting, not a tab — switching it
            // here immediately switches every AI feature in the app.
            // Without this callout, a validated key on one provider
            // coexists invisibly with a broken active provider.
            Label {
                Text("All AI features are using **\(isAnthropic ? "Anthropic API" : "AWS Bedrock")** right now. Changing this picker switches the whole app immediately — validating a provider only tests that provider.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Label("Provider", systemImage: "cloud")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    // MARK: - Anthropic

    private var anthropicSection: some View {
        Section {
            HStack {
                if isKeyVisible {
                    TextField("sk-ant-...", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                        .fontDesign(.monospaced)
                } else {
                    SecureField("sk-ant-...", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                }

                Button {
                    isKeyVisible.toggle()
                } label: {
                    Image(systemName: isKeyVisible ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
            }

            HStack {
                Button("Save to Keychain") {
                    saveAPIKey()
                }
                .disabled(apiKey.isEmpty)

                if isSaved {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                } else if keyIsMemoryOnly {
                    Label("Not saved to Keychain", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }

                Spacer()

                validationStatus

                Button("Validate") {
                    validateAnthropic()
                }
                .disabled(apiKey.isEmpty || isValidating)
            }

            if keyIsMemoryOnly {
                Text("The API key could not be saved to Keychain. It will work this session but will be lost when you quit the app.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Text("Your API key is stored securely in the macOS Keychain and never transmitted except to the Claude API.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Label("Claude API Key", systemImage: "key")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    // MARK: - Bedrock

    private struct MainCheckRequest: Equatable {
        let probeKey: String
        let accounts: [ResolvedAIAccount]
        let refreshCount: Int
    }

    private var mainProbe: ModelAccessProbe { .mainModel(AIModelCatalog.canonical(selectedModel)) }

    private var mainCheckRequest: MainCheckRequest {
        MainCheckRequest(
            probeKey: mainProbe.key,
            accounts: checkableMainProfiles.map(mainAccount(for:)),
            refreshCount: mainRefreshCount
        )
    }

    private var checkableMainProfiles: [String] {
        availableProfiles.filter { name in
            describedProfiles.first { $0.name == name }?.isSupported ?? false
        }
    }

    /// The account a profile would be if picked: the current one uses the
    /// region shown below it, any other brings its own.
    private func mainAccount(for profile: String) -> ResolvedAIAccount {
        let own = describedProfiles.first { $0.name == profile }?.region
        let region = profile == awsProfile ? awsRegion : (own ?? awsRegion)
        return ResolvedAIAccount(profile: profile, region: region, isMaster: true)
    }

    private func mainAccess(for profile: String) -> ModelAccess? {
        if let info = describedProfiles.first(where: { $0.name == profile }), !info.isSupported {
            return .unavailable(info.kind.reason)
        }
        return mainChecker.access(for: mainAccount(for: profile), probe: mainProbe)
    }

    private var listedMainProfiles: [String] {
        availableProfiles.filter { $0 == awsProfile || mainAccess(for: $0)?.isUnavailable != true }
    }

    private var rejectedMainProfiles: [(name: String, reason: String)] {
        availableProfiles.compactMap { name in
            guard let access = mainAccess(for: name), access.isUnavailable else { return nil }
            return (name, access.reason ?? "")
        }
    }

    private var bedrockSection: some View {
        Section {
            HStack {
                if hasAWSAccess {
                    Label("~/.aws", systemImage: "folder.fill")
                        .font(.caption)
                        .fontDesign(.monospaced)
                } else {
                    Text("Grant access to your ~/.aws directory")
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Locate ~/.aws...") {
                    locateAWSDirectory()
                }
            }

            if hasAWSAccess {
                if availableProfiles.isEmpty {
                    Text("No profiles found in credentials file")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                } else {
                    Picker("AWS Profile", selection: $awsProfile) {
                        ForEach(listedMainProfiles, id: \.self) { profile in
                            Text(profile + ModelAccessLabel.menuSuffix(mainAccess(for: profile))).tag(profile)
                        }
                    }
                    .task(id: mainCheckRequest) {
                        try? await Task.sleep(for: .milliseconds(400))
                        guard !Task.isCancelled else { return }
                        let force = mainRefreshCount != mainCheckedRefreshCount
                        mainCheckedRefreshCount = mainRefreshCount
                        await mainChecker.check(mainCheckRequest.accounts, with: mainProbe, force: force)
                    }
                    .onChange(of: awsProfile) {
                        if let detectedRegion = AWSCredentialLoader.loadRegion(profile: awsProfile) {
                            awsRegion = detectedRegion
                        }
                        validationResult = nil
                    }

                    HStack(spacing: 8) {
                        Button {
                            refreshAWSProfiles()
                            mainRefreshCount += 1
                        } label: {
                            Label("Refresh accounts", systemImage: "arrow.clockwise")
                        }
                        .disabled(mainChecker.isChecking)
                        .help("Re-read ~/.aws and send each account one tiny request to see whether it can call \(mainProbe.modelName)")
                        if mainChecker.isChecking {
                            ProgressView().controlSize(.small)
                            Text("Checking which accounts can call \(mainProbe.modelName)…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ModelAccessLabel(access: mainAccess(for: awsProfile), modelName: mainProbe.modelName)
                        }
                    }

                    RejectedAccountsText(rejected: rejectedMainProfiles, modelName: mainProbe.modelName)
                }
            }

            Picker("Region", selection: $awsRegion) {
                Text("US East (N. Virginia)").tag("us-east-1")
                Text("US East (Ohio)").tag("us-east-2")
                Text("US West (Oregon)").tag("us-west-2")
                Text("EU (Ireland)").tag("eu-west-1")
                Text("EU (Frankfurt)").tag("eu-central-1")
                Text("EU (Paris)").tag("eu-west-3")
                Text("Asia Pacific (Tokyo)").tag("ap-northeast-1")
                Text("Asia Pacific (Sydney)").tag("ap-southeast-2")
            }

            HStack {
                if isSSOLoggingIn {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for browser...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("SSO Login") {
                    performSSOLogin()
                }
                .disabled(availableProfiles.isEmpty || isSSOLoggingIn)

                Spacer()

                validationStatus

                Button("Validate") {
                    validateBedrock()
                }
                .disabled(availableProfiles.isEmpty || isValidating)
            }

            HStack {
                if hasClaudeConfig {
                    Label("trajector-settings.json", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Text("Optional: inference profile config")
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Locate Config...") {
                    locateClaudeConfig()
                }
            }

            if hasClaudeConfig, let settings = TrajectorSettings.load() {
                if let model = settings.sonnetModel {
                    LabeledContent("Sonnet") {
                        Text(model.split(separator: "/").last.map(String.init) ?? model)
                            .font(.caption)
                            .fontDesign(.monospaced)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Uses your local AWS credentials via SSO. Optionally load inference profile ARNs from ~/.claude/trajector-settings.json.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Label("AWS Configuration", systemImage: "server.rack")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    // MARK: - Model

    private var modelSection: some View {
        Section {
            Picker("Model", selection: $selectedModel) {
                Text("Opus 5 (Most capable)").tag(AIModelCatalog.opus)
                Text("Sonnet 5 (Balanced)").tag(AIModelCatalog.sonnet)
                Text("Haiku 4.5 (Fastest)").tag(AIModelCatalog.haiku)
            }

            LabeledContent("Analysis Interval") {
                Text("~45 seconds")
            }

            Text("Meeting intelligence uses Claude to generate summaries, action items, and follow-up questions from your meeting transcript. Ask answers, interview scoring, meeting prep and task tidy-up use this model and account too. Model changes apply to the next recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Label("Meeting analysis", systemImage: "brain")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    // MARK: - Shared UI

    @ViewBuilder
    private var validationStatus: some View {
        if isValidating {
            ProgressView()
                .controlSize(.small)
        }

        if let validationResult {
            switch validationResult {
            case .success:
                Label("Valid", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            case .failure(let message):
                Label(message, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
            }
        }
    }

    // MARK: - Actions

    private func saveAPIKey() {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try KeychainHelper.set(trimmed, key: AIPromptTemplates.keychainKey)
            isSaved = true
            keyIsMemoryOnly = false
            keychainSaveError = nil
            Task {
                try? await Task.sleep(for: .seconds(2))
                isSaved = false
            }
        } catch {
            keyIsMemoryOnly = true
            keychainSaveError = "Keychain error: \(error.localizedDescription)"
            LogManager.send("Keychain save failed: \(error.localizedDescription)", category: .general, level: .error)
        }
    }

    private func refreshAWSProfiles() {
        let accessURL = AWSCredentialLoader.restoreAccess()
        hasAWSAccess = accessURL != nil
        availableProfiles = AWSCredentialLoader.availableProfiles()
        describedProfiles = AWSCredentialLoader.describedProfiles()
        hasClaudeConfig = TrajectorSettings.load() != nil

        // Auto-populate from trajector settings if available
        if let settings = TrajectorSettings.load() {
            if let profile = settings.awsProfile, availableProfiles.contains(profile) {
                awsProfile = profile
            }
            if let region = settings.awsRegion {
                awsRegion = region
            }
        }
    }

    private func locateAWSDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Select your ~/.aws directory"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser

        let handleSelection = { (url: URL) in
            // Start accessing the security-scoped resource from the panel URL
            // before creating the bookmark
            let didAccess = url.startAccessingSecurityScopedResource()
            AWSCredentialLoader.persistAccess(to: url)
            refreshAWSProfiles()
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // Present as sheet on the key window so it appears on top of Settings
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url {
                    handleSelection(url)
                }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            handleSelection(url)
        }
    }

    private func locateClaudeConfig() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.json]
        panel.message = "Select ~/.claude/trajector-settings.json"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url {
                    TrajectorSettings.persistAccess(to: url)
                    hasClaudeConfig = TrajectorSettings.load() != nil
                    refreshAWSProfiles()
                }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            TrajectorSettings.persistAccess(to: url)
            hasClaudeConfig = TrajectorSettings.load() != nil
            refreshAWSProfiles()
        }
    }

    private func loadAPIKey() {
        let stored = try? KeychainHelper.get(AIPromptTemplates.keychainKey)
        apiKey = stored ?? ""
        // If no key is stored in keychain but apiKey somehow has a value (e.g., prior session memory-only),
        // that's fine — keyIsMemoryOnly will only be set if a save attempt explicitly fails.
        keyIsMemoryOnly = false
    }

    private func validateAnthropic() {
        isValidating = true
        validationResult = nil
        Task {
            do {
                let client = ClaudeAPIClient(
                    apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                    model: selectedModel
                )
                _ = try await client.sendMessage(
                    system: "Reply with exactly: OK",
                    userContent: "Reply OK",
                    maxTokens: 16
                )
                validationResult = .success
            } catch {
                validationResult = .failure(error.localizedDescription)
            }
            isValidating = false
            Task {
                try? await Task.sleep(for: .seconds(5))
                validationResult = nil
            }
        }
    }

    private func performSSOLogin() {
        guard let config = AWSCredentialLoader.parseSSOConfig(profile: awsProfile) else {
            validationResult = .failure("Profile '\(awsProfile)' has no SSO configuration")
            return
        }

        isSSOLoggingIn = true
        validationResult = nil
        Task {
            do {
                _ = try await AWSSSOLoginService.login(config: config)
                validationResult = .success
            } catch {
                validationResult = .failure(error.localizedDescription)
            }
            isSSOLoggingIn = false
            Task {
                try? await Task.sleep(for: .seconds(5))
                validationResult = nil
            }
        }
    }

    private func validateBedrock() {
        isValidating = true
        validationResult = nil
        Task {
            do {
                let credentials = try await AWSCredentialLoader.loadCredentials(profile: awsProfile)
                let bedrockModel = AIClientFactory.resolveBedrockModel(for: selectedModel)
                let client = BedrockAPIClient(
                    credentials: credentials,
                    region: awsRegion,
                    model: bedrockModel
                )
                _ = try await client.sendMessage(
                    system: "Reply with exactly: OK",
                    userContent: "Reply OK",
                    maxTokens: 16
                )
                validationResult = .success
            } catch {
                validationResult = .failure(error.localizedDescription)
            }
            isValidating = false
            Task {
                try? await Task.sleep(for: .seconds(5))
                validationResult = nil
            }
        }
    }
}
