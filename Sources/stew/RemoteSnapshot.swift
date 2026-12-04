import AppKit
import SwiftUI
import StewCore
import StewLink

/// Renders Settings ▸ Remote in each pairing state, for `stew snapshot`. It never touches
/// the keychain or the network.
enum RemoteSnapshot {
    private struct Scenario {
        let name: String
        var pairings: [MacPairing] = []
        var statuses: [String: RelayConnection.Status] = [:]
        var code: PairingCode?
        var error: String?
        var plan: RelayPlanRequired?
        var sample = RemotePaneSample()
        /// Other Macs' pairings this Mac joined, their relay links and their joins' states.
        var joined: [JoinedPairing] = []
        var peerStatuses: [String: RelayConnection.Status] = [:]
        var joinStates: [String: PeerRelay.JoinState] = [:]
        /// phone.relay as config.json sets it; nil keeps the default.
        var relay: String?
        /// Tall enough to show the relay row at the bottom of the pane.
        var tall = false
        /// The relay needs a plan to pair (`plans` in GET /v2/info).
        var relayRequiresPlan = false
        /// The signed-in account, nil when signed out.
        var account: Account?
        /// The version the relay needs while this stew is too old for it.
        var relayNeedsVersion: String?
    }

    static func render(to directory: String, write: (AnyView, Bool, String) -> Void) {
        let identity = LinkIdentity()
        let created = Date(timeIntervalSince1970: 1_794_000_000)
        func pairing(_ id: String, _ state: MacPairing.State, phone: String?, created: Date, paired: Date? = nil) -> MacPairing {
            MacPairing(
                pairingId: id, relay: PhoneConfig.defaultRelay, macName: "Studio", secret: LinkRandom.bytes(32),
                state: state, phoneName: phone, phoneKeys: phone == nil ? nil : LinkIdentity().publicKeys, createdAt: created, pairedAt: paired
            )
        }
        let paired = pairing("samplepaired", .paired, phone: "Abby's iPhone", created: created, paired: created)
        let second = pairing("samplesecond", .paired, phone: "Work iPhone", created: created.addingTimeInterval(86_400 * 9), paired: created.addingTimeInterval(86_400 * 9))
        let confirming = pairing("sampleconfirm", .confirming, phone: "Work iPhone", created: created)
        let code = PairingCode.generate(relay: PhoneConfig.defaultRelay, macName: "Studio", macKeys: identity.publicKeys)
        // The Mac shows the code 2 minutes 19 seconds after it made it: 7:41 left.
        let waiting = MacPairing(
            pairingId: code.pairingId, relay: code.relay, macName: code.macName, secret: code.secret,
            state: .waiting, createdAt: Date().addingTimeInterval(-139)
        )
        let connected: [String: RelayConnection.Status] = ["samplepaired": .connected, "samplesecond": .failed("offline")]
        let expired = Account(
            id: "acc_sample", email: "jamie@example.com",
            plan: AccountPlan(status: .expired, trialEndsAt: created.addingTimeInterval(-3 * 86_400)), entitled: false
        )
        // Another Mac, Abby's MacBook Air, paired both ways: it took this Mac's pairing, and
        // this Mac joined its own.
        let laptop = LinkIdentity()
        var ownMac = pairing("samplemac", .paired, phone: "Abby's MacBook Air", created: created.addingTimeInterval(86_400 * 4), paired: created.addingTimeInterval(86_400 * 4))
        ownMac.isMac = true
        ownMac.linkedJoin = "samplejoined"
        let laptopCode = PairingCode(
            relay: PhoneConfig.defaultRelay, pairingId: "samplejoined", macName: "Abby's MacBook Air", macKeys: laptop.publicKeys, secret: LinkRandom.bytes(32)
        )
        let joinedLaptop = JoinedPairing(code: laptopCode, approved: true, handedOver: true, linkedPairing: "samplemac", joinedAt: created.addingTimeInterval(86_400 * 4))
        var confirmingMac = pairing(code.pairingId, .confirming, phone: "Abby's MacBook Air", created: created)
        confirmingMac.isMac = true
        let joining = MacJoining(pairingId: "samplejoining", digits: "418 207", macName: "Abby's MacBook Air")
        let samplePlan = RelayPlanRequired(message: "A second iPhone needs a stew plan.", upgradeURL: "https://stewcli.com/plans")
        let scenarios = [
            Scenario(name: "empty"),
            Scenario(name: "choose", sample: RemotePaneSample(flow: .choosing)),
            Scenario(name: "mac-code", pairings: [waiting], code: code, sample: RemotePaneSample(flow: .mac), tall: true),
            Scenario(name: "mac-enter", sample: RemotePaneSample(flow: .mac, macMode: .enterCode)),
            Scenario(
                name: "mac-digits", sample: RemotePaneSample(flow: .mac, macMode: .enterCode, joining: joining),
                joinStates: ["samplejoining": .joined]
            ),
            Scenario(name: "mac-confirm", pairings: [confirmingMac], sample: RemotePaneSample(digits: "4182", flow: .mac)),
            Scenario(
                name: "devices", pairings: [paired, ownMac], statuses: ["samplepaired": .connected, "samplemac": .connected],
                joined: [joinedLaptop], peerStatuses: ["samplejoined": .connected]
            ),
            Scenario(name: "pairing", pairings: [waiting], code: code),
            Scenario(name: "confirm", pairings: [paired, confirming], statuses: connected),
            Scenario(name: "mismatch", pairings: [confirming], sample: RemotePaneSample(digits: "418207", mismatch: true)),
            Scenario(name: "error", error: "Cannot reach the relay at \(PhoneConfig.defaultRelay)."),
            Scenario(name: "paired", pairings: [paired, second], statuses: connected, sample: RemotePaneSample(justPaired: "Work iPhone")),
            Scenario(name: "plan", pairings: [paired, second], statuses: ["samplepaired": .connected, "samplesecond": .stopped(.planRequired(samplePlan))]),
            Scenario(name: "plan-pairing", plan: samplePlan),
            Scenario(name: "pro-signed-out", relayRequiresPlan: true),
            Scenario(name: "pro-expired", pairings: [paired], statuses: ["samplepaired": .stopped(.planRequired(samplePlan))], relayRequiresPlan: true, account: expired),
            Scenario(
                name: "too-old", pairings: [paired, second],
                statuses: ["samplepaired": .tooOld(minimumVersion: "0.4.0"), "samplesecond": .tooOld(minimumVersion: "0.4.0")], relayNeedsVersion: "0.4.0"
            ),
            Scenario(name: "relay", pairings: [paired], statuses: connected, tall: true),
            Scenario(name: "relay-own", pairings: [paired], statuses: connected, relay: "http://localhost:4000", tall: true),
        ]
        let link = PhoneLink.shared
        for scenario in scenarios {
            let relayPlans = scenario.relayRequiresPlan ? [scenario.relay ?? PhoneConfig.defaultRelay: true] : [:]
            let store = PhoneStore(sampleIdentity: identity)
            for joined in scenario.joined { store.upsertJoined(joined) }
            link.showSample(
                pairings: scenario.pairings, statuses: scenario.statuses, code: scenario.code, error: scenario.error, plan: scenario.plan,
                relayRequiresPlan: relayPlans, relayNeedsVersion: scenario.relayNeedsVersion, store: store
            )
            PeerRelay.shared.showSample(joinStates: scenario.joinStates, statuses: scenario.peerStatuses)
            AccountModel.shared.showSample(account: scenario.account)
            for dark in [false, true] {
                let model = SettingsModel()
                model.load()
                if let relay = scenario.relay { model.showSample { $0.phone.relay = relay } }
                model.tab = .remote
                let path = "\(directory)/settings-remote-\(scenario.name)-\(dark ? "dark" : "light").png"
                let view = SettingsView(
                    model: model, approvals: ApprovalsModel(), history: HistoryModel(), updater: Updater(log: { _ in }), remoteSample: scenario.sample
                )
                write(AnyView(view.frame(width: Snapshot.settingsSize.width, height: scenario.tall ? 760 : Snapshot.settingsSize.height)), dark, path)
                print(path)
                // Also in the window as wide as History makes it.
                if scenario.name == "paired" {
                    let widePath = "\(directory)/settings-remote-\(scenario.name)-wide-\(dark ? "dark" : "light").png"
                    write(AnyView(view.frame(width: SettingsWindowController.historyWidth, height: Snapshot.settingsSize.height)), dark, widePath)
                    print(widePath)
                }
            }
        }
    }
}
