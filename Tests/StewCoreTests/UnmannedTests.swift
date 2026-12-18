import Foundation
import Testing
@testable import StewCore

@Suite struct UnmannedTests {
    private let here = MacPresence(idleSeconds: 5, screenLocked: false)
    private let idle = MacPresence(idleSeconds: 120, screenLocked: false)
    private let locked = MacPresence(idleSeconds: 0, screenLocked: true)

    @Test func automaticFollowsThePhonesAwayRule() {
        #expect(!Unmanned.isUnmanned(setting: nil, presence: here, idleAfter: 120))
        #expect(Unmanned.isUnmanned(setting: nil, presence: idle, idleAfter: 120))
        #expect(Unmanned.isUnmanned(setting: nil, presence: locked, idleAfter: 120))
        // The same moment a request goes to the phone in "away" mode.
        let config = PhoneConfig(idleAfter: 120)
        for presence in [here, idle, locked] {
            #expect(
                Unmanned.isUnmanned(setting: nil, presence: presence, idleAfter: config.idleAfter)
                    == PushPolicy.shouldPush(source: .caller, config: config, openFor: 60, presence: presence)
            )
        }
    }

    @Test func theUsersSettingWins() {
        #expect(Unmanned.isUnmanned(setting: .on, presence: here, idleAfter: 120))
        #expect(!Unmanned.isUnmanned(setting: .off, presence: locked, idleAfter: 120))
        #expect(!Unmanned.isUnmanned(setting: .off, presence: idle, idleAfter: 120))
    }

    @Test func someoneHereCountsTheOwnFrontOnly() {
        #expect(Unmanned.clockCounts(atOwnFront: true, unmanned: false, peerFront: ["mac": false], connected: ["mac"]))
        #expect(!Unmanned.clockCounts(atOwnFront: false, unmanned: false, peerFront: ["mac": true], connected: ["mac"]))
    }

    @Test func nobodyHereCountsThePairedMacsFront() {
        // The incident: the request waits behind a notice here while the user looks at the
        // MacBook, where it is at the front.
        #expect(Unmanned.clockCounts(atOwnFront: false, unmanned: true, peerFront: ["mac": true], connected: ["mac"]))
        // At the front of this empty desk, behind something on the MacBook: it waits.
        #expect(!Unmanned.clockCounts(atOwnFront: true, unmanned: true, peerFront: ["mac": false], connected: ["mac"]))
        // Any one of several paired Macs is enough.
        #expect(Unmanned.clockCounts(atOwnFront: false, unmanned: true, peerFront: ["mac": false, "mini": true], connected: ["mac", "mini"]))
    }

    @Test func withoutALiveReportTheOwnFrontCounts() {
        // No paired Mac reports, such as one on an older stew: as before.
        #expect(Unmanned.clockCounts(atOwnFront: true, unmanned: true, peerFront: [:], connected: ["mac"]))
        #expect(!Unmanned.clockCounts(atOwnFront: false, unmanned: true, peerFront: [:], connected: ["mac"]))
        // A Mac whose link is down cannot hold the clock either way.
        #expect(Unmanned.clockCounts(atOwnFront: true, unmanned: true, peerFront: ["mac": false], connected: []))
        #expect(!Unmanned.clockCounts(atOwnFront: false, unmanned: true, peerFront: ["mac": true], connected: ["mini"]))
    }

    @Test func theCommandLineTakesOnOffAndAuto() {
        #expect(Unmanned.parse("on") == .some(.on))
        #expect(Unmanned.parse("OFF") == .some(.off))
        #expect(Unmanned.parse("auto") == .some(nil))
        #expect(Unmanned.parse("maybe") == nil)
        for setting in [UnmannedSetting.on, .off, nil] {
            #expect(Unmanned.parse(Unmanned.argument(setting)) == .some(setting))
        }
    }

    @Test func theStatusSaysWhatItChanges() {
        #expect(Unmanned.status(setting: nil, unmanned: false, pairedMacs: 1) == "Nobody at this Mac: automatic, and someone is here now.")
        #expect(Unmanned.status(setting: .on, unmanned: true, pairedMacs: 1).hasSuffix("counts while it is at the front of a paired Mac's panel."))
        #expect(Unmanned.status(setting: .on, unmanned: true, pairedMacs: 0).hasSuffix("No Mac is paired, so this changes nothing."))
    }

    @Test func theSettingIsKeptAndOldStateFilesReadWithout() throws {
        let state = DaemonState(unmanned: .on)
        #expect(DaemonState.decode(try state.encoded()).unmanned == .on)
        #expect(DaemonState.decode(Data(#"{"announcedVersions":["0.3.5"]}"#.utf8)).unmanned == nil)
        // A value from a newer stew counts as automatic, and the rest of the file is kept.
        let newer = DaemonState.decode(Data(#"{"announcedVersions":["0.3.5"],"unmanned":"sometimes"}"#.utf8))
        #expect(newer.unmanned == nil)
        #expect(newer.announcedVersions == ["0.3.5"])
    }
}

@Suite struct UnmannedMenuTests {
    private func describe(_ state: MenuBarState) -> String {
        state.describe(timeText: { _ in "15:40" })
    }

    @Test func theSwitchShowsOnlyWithAPairedMac() {
        #expect(!describe(MenuBarState()).contains("Nobody at this Mac"))
        let paired = MenuBarState(unmanned: MenuBarState.UnmannedMenu(setting: nil, idleAfter: 120))
        #expect(describe(paired).contains("Pause stew ▸ {"))
        #expect(describe(paired).contains("| Nobody at this Mac |"))
    }

    @Test func aClickTurnsItOnOrBackToAutomatic() throws {
        let automatic = MenuBarState(unmanned: MenuBarState.UnmannedMenu(setting: nil, idleAfter: 120))
        let entry = try #require(automatic.entries(timeText: { _ in "" }).first { $0.title == "Nobody at this Mac" })
        #expect(!entry.checked)
        #expect(entry.action == .unmanned(.on))
        #expect(entry.toolTip?.contains("after 2 min without input") == true)

        let on = MenuBarState(unmanned: MenuBarState.UnmannedMenu(setting: .on, idleAfter: 120))
        let checked = try #require(on.entries(timeText: { _ in "" }).first { $0.title == "Nobody at this Mac" })
        #expect(checked.checked)
        #expect(checked.action == .unmanned(nil))
        #expect(describe(on).contains("| ✓ Nobody at this Mac |"))

        // Off from the command line shows unchecked; a click turns it on.
        let off = MenuBarState(unmanned: MenuBarState.UnmannedMenu(setting: .off, idleAfter: 120))
        let unchecked = try #require(off.entries(timeText: { _ in "" }).first { $0.title == "Nobody at this Mac" })
        #expect(!unchecked.checked)
        #expect(unchecked.action == .unmanned(.on))
    }
}
