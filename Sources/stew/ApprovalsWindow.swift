import AppKit
import SwiftUI
import StewCore

/// Standing approvals: hour and category grants in stew's store, and the rules stew
/// wrote into Claude Code allow lists. Revoking a rule removes it from its settings file.
final class ApprovalsModel: ObservableObject {
    @Published private(set) var grants: [Grant] = []
    @Published private(set) var error: String?
    /// Sample grants for `stew snapshot`: reloading leaves them alone.
    private var isSample = false

    func showSample(_ grants: [Grant]) {
        isSample = true
        self.grants = grants
    }

    func reload() {
        guard !isSample else { return }
        let now = Date()
        grants = GrantFile.read()
            .filter { $0.isStanding && $0.isLive(at: now) }
            .sorted { $0.created > $1.created }
    }

    func revoke(_ grant: Grant) {
        do {
            if grant.kind == .claudeRule, let settingsPath = grant.settingsPath {
                let current = FileManager.default.contents(atPath: settingsPath)
                let updated = try ClaudeSettings.removingAllowRule(grant.value, from: current)
                try updated.write(to: URL(fileURLWithPath: settingsPath), options: .atomic)
            }
            GrantFile.update { grants in grants.removeAll { $0.id == grant.id } }
            error = nil
        } catch {
            self.error = "Could not revoke \(grant.value): \(error)"
        }
        reload()
    }
}

struct ApprovalsView: View {
    @ObservedObject var model: ApprovalsModel

    /// The fixed columns of the table; Allows, with its kind under it, takes the rest.
    private enum Column {
        static let project: CGFloat = 110
        static let until: CGFloat = 112
        static let action: CGFloat = 72
    }

    var body: some View {
        WindowPage(title: SettingsTab.approvals.title, subtitle: "Calls that auto mode blocks, let through without asking") {
            FormStack {
                if model.grants.isEmpty {
                    FormGroup {
                        FormCell {
                            EmptyState(
                                symbol: "checkmark.shield",
                                title: "No standing approvals",
                                message: "Choose Allow more… on a blocked call to add one."
                            )
                        }
                    }
                } else {
                    FormGroup(footer: "Rules in a project's .claude/settings.local.json are enforced by Claude Code itself.") {
                        header
                        ForEach(model.grants) { grant in row(grant) }
                    }
                }
                if let error = model.error {
                    Notice(.error, error)
                }
            }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in model.reload() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            TableHeading("Allows").frame(maxWidth: .infinity, alignment: .leading)
            TableHeading("Project").frame(width: Column.project, alignment: .leading)
            TableHeading("Until").frame(width: Column.until, alignment: .leading)
            Color.clear.frame(width: Column.action, height: 1)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    private func row(_ grant: Grant) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(grant.value)
                    .font(grant.kind == .category ? TypeScale.callout : TypeScale.mono)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(grant.value)
                Text(kindLabel(grant.kind))
                    .font(TypeScale.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(grant.projectRoot.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Any")
                .lineLimit(1)
                .truncationMode(.middle)
                .help(grant.projectRoot ?? "")
                .frame(width: Column.project, alignment: .leading)
            Text(grant.expires.map(SettingsDate.text) ?? "Always")
                .monospacedDigit()
                .frame(width: Column.until, alignment: .leading)
            FormButton("Revoke", role: .destructive) { model.revoke(grant) }
                .frame(width: Column.action, alignment: .trailing)
        }
        .font(TypeScale.callout)
        .foregroundStyle(Palette.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func kindLabel(_ kind: Grant.Kind) -> String {
        switch kind {
        case .pattern: "Command pattern"
        case .category: "Auto mode category"
        case .claudeRule: "Claude Code allow rule"
        case .once, .denyNote: "Single call"
        }
    }
}
