import AppKit
import SwiftUI

/// Which AWS account one AI feature bills to: the master from Settings →
/// AI, the same as another feature, or a named profile — plus the region,
/// which follows the profile unless overridden. Shows the resolved answer
/// on a line of its own, because "Same as search embeddings" is only
/// meaningful once you can see what that is right now.
struct AIAccountPicker: View {
    let slot: AIAccountSlot
    let profiles: [AWSCredentialLoader.ProfileInfo]
    /// The model this feature calls. Accounts that can't call it are left out
    /// of the list and named underneath with the reason.
    let probe: ModelAccessProbe
    var onRefresh: () -> Void
    /// Called after any change, so the host can clear a stale test result.
    var onChange: () -> Void = {}

    @State private var choiceRaw = AIAccountChoice.master.storedValue
    @State private var regionRaw = ""
    @State private var checker = ModelAccessChecker()
    @State private var refreshCount = 0
    @State private var checkedRefreshCount = 0

    private var usableProfiles: [AWSCredentialLoader.ProfileInfo] {
        profiles.filter(\.isSupported)
    }

    /// The account a profile would give this feature if it were picked now.
    private func account(for info: AWSCredentialLoader.ProfileInfo) -> ResolvedAIAccount {
        if choice == .profile(info.name) { return resolved }
        return ResolvedAIAccount(profile: info.name, region: info.region ?? master.region, isMaster: false)
    }

    private func access(for account: ResolvedAIAccount) -> ModelAccess? {
        checker.access(for: account, probe: probe)
    }

    /// Everything not known to be a dead end. The current selection stays
    /// listed whatever its state: a picker whose value has no row shows blank.
    private var listedProfiles: [AWSCredentialLoader.ProfileInfo] {
        usableProfiles.filter {
            choice == .profile($0.name) || access(for: account(for: $0))?.isUnavailable != true
        }
    }

    private var rejectedProfiles: [(name: String, reason: String)] {
        usableProfiles.compactMap { info in
            guard let access = access(for: account(for: info)), access.isUnavailable else { return nil }
            return (info.name, access.reason ?? "")
        }
    }

    private struct CheckRequest: Equatable {
        let probeKey: String
        let accounts: [ResolvedAIAccount]
        let refreshCount: Int
    }

    private var checkRequest: CheckRequest {
        var accounts: [ResolvedAIAccount] = [master]
        for slot in AIAccountSlot.allCases {
            accounts.append(AIAccountSettings.resolved(for: slot))
        }
        for info in usableProfiles {
            accounts.append(account(for: info))
        }
        return CheckRequest(probeKey: probe.key, accounts: accounts, refreshCount: refreshCount)
    }

    private var unusableProfiles: [AWSCredentialLoader.ProfileInfo] {
        profiles.filter { !$0.isSupported }
    }

    private var choice: AIAccountChoice {
        AIAccountChoice(storedValue: choiceRaw) ?? .master
    }

    private var resolved: ResolvedAIAccount {
        AIAccountSettings.resolved(for: slot)
    }

    private var master: ResolvedAIAccount {
        AIAccountSettings.master()
    }

    var body: some View {
        Group {
            controls
        }
        // Seeded here rather than in `init`: `@State` set in an initializer
        // loses its binding, and `@AppStorage` can't express a key that
        // depends on `slot`.
        .onAppear {
            choiceRaw = AIAccountSettings.choice(for: slot).storedValue
            regionRaw = AIAccountSettings.regionOverride(for: slot) ?? ""
        }
        .task(id: checkRequest) {
            // Settles the burst of changes as the pane loads, and typing in
            // the ARN field.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let force = refreshCount != checkedRefreshCount
            checkedRefreshCount = refreshCount
            await checker.check(checkRequest.accounts, with: probe, force: force)
        }
    }

    @ViewBuilder
    private var controls: some View {
        Picker("AWS account", selection: $choiceRaw) {
            Text("Main AI account (\(master.profile))\(suffix(for: master))").tag(AIAccountChoice.master.storedValue)
            ForEach(AIAccountSlot.allCases.filter { $0 != slot }) { other in
                let target = AIAccountSettings.resolved(for: other)
                Text("Same as \(other.displayName.lowercased()) (\(target.profile))\(suffix(for: target))")
                    .tag(AIAccountChoice.sameAs(other).storedValue)
            }
            Divider()
            ForEach(listedProfiles) { info in
                Text("\(info.name) — \(info.kind.reason)\(suffix(for: account(for: info)))").tag(AIAccountChoice.profile(info.name).storedValue)
            }
        }
        .onChange(of: choiceRaw) { _, raw in
            // The seed above also fires this; only a real change writes,
            // or seeding would wipe a stored region override.
            let chosen = AIAccountChoice(storedValue: raw) ?? .master
            guard chosen != AIAccountSettings.choice(for: slot) else { return }
            AIAccountSettings.setChoice(chosen, for: slot)
            // A profile usually declares its own region; adopting it saves
            // the most common misconfiguration, a valid account pointed at
            // a region the model isn't enabled in.
            AIAccountSettings.setRegionOverride(nil, for: slot)
            regionRaw = ""
            onChange()
        }

        if case .profile = choice {
            Picker("Region", selection: $regionRaw) {
                Text("Profile's own (\(resolved.region))").tag("")
                Text("US East (N. Virginia)").tag("us-east-1")
                Text("US East (Ohio)").tag("us-east-2")
                Text("US West (Oregon)").tag("us-west-2")
                Text("EU (Ireland)").tag("eu-west-1")
                Text("EU (Frankfurt)").tag("eu-central-1")
                Text("EU (Paris)").tag("eu-west-3")
                Text("Asia Pacific (Tokyo)").tag("ap-northeast-1")
                Text("Asia Pacific (Sydney)").tag("ap-southeast-2")
            }
            .onChange(of: regionRaw) { _, raw in
                AIAccountSettings.setRegionOverride(raw, for: slot)
                onChange()
            }
        }

        LabeledContent("Uses") {
            HStack(spacing: 6) {
                Text("\(resolved.profile) · \(resolved.region)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                ModelAccessLabel(access: access(for: resolved), modelName: probe.modelName)
            }
        }

        HStack(spacing: 8) {
            Button {
                // ~/.aws is edited outside this app — by the AWS CLI, by a
                // credential manager, by hand — so the list has to be
                // re-readable without relaunching.
                onRefresh()
                refreshCount += 1
                onChange()
            } label: {
                Label("Refresh accounts", systemImage: "arrow.clockwise")
            }
            .disabled(checker.isChecking)
            .help("Re-read ~/.aws and send each account one tiny request to see whether it can call \(probe.modelName)")
            if checker.isChecking {
                ProgressView().controlSize(.small)
                Text("Checking which accounts can call \(probe.modelName)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        RejectedAccountsText(rejected: rejectedProfiles, modelName: probe.modelName)

        if let helper = helperCommand {
            HStack(spacing: 8) {
                Button("Locate credential helper…") { locateHelper(helper) }
                Text(AWSCredentialLoader.hasHelperAccess(forExecutable: helper.executable)
                     ? "Access granted to \(helper.displayName)."
                     : "This profile runs \(helper.displayName) to fetch credentials. A sandboxed app can only launch a program you've explicitly pointed it at.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        if !unusableProfiles.isEmpty {
            // Naming these is the point. They were once offered and failed
            // with "profile not found" at the first request, which reads as
            // a bug in the app rather than a property of the profile.
            Text("Not selectable: \(unusableProfiles.map { "\($0.name) (\($0.kind.reason))" }.joined(separator: ", ")).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func suffix(for account: ResolvedAIAccount) -> String {
        ModelAccessLabel.menuSuffix(access(for: account))
    }

    // MARK: - Credential helpers

    struct HelperCommand {
        let executable: String
        var displayName: String { (executable as NSString).lastPathComponent }
    }

    /// The external helper the resolved profile depends on, if it has one.
    private var helperCommand: HelperCommand? {
        guard let command = AWSCredentialLoader.credentialProcessCommand(profile: resolved.profile),
              let executable = AWSCredentialLoader.tokenizeCommand(command).first else { return nil }
        return HelperCommand(executable: executable)
    }

    private func locateHelper(_ helper: HelperCommand) {
        let panel = NSOpenPanel()
        panel.message = "Select \(helper.displayName) so Grey Eminence can run it for AWS credentials."
        panel.directoryURL = URL(fileURLWithPath: helper.executable).deletingLastPathComponent()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AWSCredentialLoader.persistHelperAccess(to: url)
        onChange()
    }
}

/// One account's verdict, beside the account it belongs to.
struct ModelAccessLabel: View {
    let access: ModelAccess?
    let modelName: String

    var body: some View {
        switch access {
        case .callable:
            Label("Can call \(modelName)", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .unavailable(let reason):
            Label("Can't call \(modelName): \(reason)", systemImage: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        case .unknown(let reason):
            Label("Couldn't check: \(reason)", systemImage: "questionmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case nil:
            EmptyView()
        }
    }

    /// For menu rows, which show text only. Callable is the expected state,
    /// so it goes unmarked.
    static func menuSuffix(_ access: ModelAccess?) -> String {
        switch access {
        case .callable, nil: ""
        case .unavailable(let reason): " — can't use: \(reason)"
        case .unknown: " — not checked"
        }
    }
}

/// Where the accounts missing from a picker went. Dropping them silently
/// would read as the app failing to find them.
struct RejectedAccountsText: View {
    let rejected: [(name: String, reason: String)]
    let modelName: String

    var body: some View {
        if !rejected.isEmpty {
            Text("Can't call \(modelName): \(rejected.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ")).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}
