import Foundation
import Testing
@testable import StewCore

struct RemoteDevicesTests {
    private let start = Date(timeIntervalSince1970: 1_794_000_000)

    private func own(_ id: String, _ name: String?, mac: Bool = false, day: Double = 0, linkedJoin: String? = nil) -> RemoteDevices.Own {
        RemoteDevices.Own(pairingId: id, name: name, isMac: mac, pairedAt: start.addingTimeInterval(day * 86_400), linkedJoin: linkedJoin)
    }

    private func joined(_ id: String, _ name: String, day: Double = 0, linkedPairing: String? = nil) -> RemoteDevices.Joined {
        RemoteDevices.Joined(pairingId: id, macName: name, joinedAt: start.addingTimeInterval(day * 86_400), linkedPairing: linkedPairing)
    }

    @Test func anIPhoneIsOneRowThatOnlyAnswersThisMac() {
        let devices = RemoteDevices.list(own: [own("phone", "Abby's iPhone")], joined: [])
        #expect(devices.count == 1)
        #expect(devices[0].kind == .iPhone)
        #expect(devices[0].name == "Abby's iPhone")
        #expect(devices[0].reach == .oursThere)
        #expect(devices[0].ownPairingId == "phone")
    }

    @Test func aMacPairedBothWaysIsOneRowWithBothPairings() {
        // This Mac joined the other Mac's code; its own pairing went back by hand-over.
        let fromJoin = RemoteDevices.list(own: [own("mine", "Studio", mac: true, day: 1, linkedJoin: "theirs")], joined: [joined("theirs", "Studio")])
        // The other Mac joined this Mac's code; this Mac took its pairing in return.
        let fromHost = RemoteDevices.list(own: [own("mine", "Studio", mac: true)], joined: [joined("theirs", "Studio", day: 1, linkedPairing: "mine")])
        for devices in [fromJoin, fromHost] {
            #expect(devices.count == 1)
            #expect(devices[0].kind == .mac)
            #expect(devices[0].reach == .bothWays)
            #expect(devices[0].ownPairingId == "mine")
            #expect(devices[0].joinedPairingId == "theirs")
            #expect(devices[0].pairedAt == start)
        }
    }

    @Test func aMacHalfwayThroughPairingReachesOneWay() {
        let joinedOnly = RemoteDevices.list(own: [], joined: [joined("theirs", "Studio")])
        #expect(joinedOnly.map(\.reach) == [.theirsHere])
        let ownOnly = RemoteDevices.list(own: [own("mine", "Studio", mac: true)], joined: [])
        #expect(ownOnly.map(\.reach) == [.oursThere])
        #expect(ownOnly[0].kind == .mac)
    }

    @Test func twoMacsWithTheSameNameStayApartWithoutLinks() {
        let devices = RemoteDevices.list(own: [own("mine", "Studio", mac: true)], joined: [joined("theirs", "Studio")])
        #expect(devices.count == 2)
    }

    @Test func theListIsOldestFirstAcrossKinds() {
        let devices = RemoteDevices.list(
            own: [own("phone", "Abby's iPhone", day: 2), own("work", "Work iPhone", day: 5)],
            joined: [joined("theirs", "Studio", day: 3), joined("older", "Laptop", day: 1)]
        )
        #expect(devices.map(\.name) == ["Laptop", "Abby's iPhone", "Studio", "Work iPhone"])
    }

    @Test func aDeviceWithoutANameGetsItsKind() {
        let devices = RemoteDevices.list(own: [own("phone", nil), own("mac", nil, mac: true, day: 1)], joined: [])
        #expect(devices.map(\.name) == ["iPhone", "Mac"])
    }
}

struct MacPairingStepsTests {
    @Test func theHostStepsAdvanceOneAtATime() {
        #expect(MacPairingSteps.host(.waiting) == [.active, .active, .upcoming, .upcoming])
        #expect(MacPairingSteps.host(.confirming) == [.done, .done, .active, .upcoming])
        #expect(MacPairingSteps.host(.paired) == [.done, .done, .done, .active])
    }

    @Test func theDigitsStayToTypeUntilBothWaysWork() {
        #expect(MacPairingSteps.join(.entering) == [.active, .upcoming, .upcoming])
        #expect(MacPairingSteps.join(.registering) == [.done, .active, .upcoming])
        #expect(MacPairingSteps.join(.joined) == [.done, .active, .active])
        #expect(MacPairingSteps.join(.approved) == [.done, .active, .done])
    }

    @Test func refusalsBecomeSentences() {
        #expect(MacPairingSteps.sentence("that is not a stew pairing code") == "That is not a stew pairing code.")
        #expect(MacPairingSteps.sentence("the relay refused (402)") == "The relay refused (402).")
        #expect(MacPairingSteps.sentence("Already a sentence.") == "Already a sentence.")
        #expect(MacPairingSteps.sentence("  ") == "")
    }
}
