import Foundation
import StewCore
import Testing

/// Hooks written while Stew.app lived somewhere else, such as /Applications for the
/// Homebrew cask, point at the app that runs now once it moves.
@Suite struct HookRetargetTests {
    let oldTool = "/Applications/Stew.app/Contents/MacOS/stew"
    let newTool = "/Users/abby/Applications/Stew.app/Contents/MacOS/stew"
    var claudeHooks: [StewHook] { CodingAgent.claudeCode.stewHooks(waitTimeout: 1800) }

    private func commands(_ data: Data) throws -> [String] {
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(object["hooks"] as? [String: [[String: Any]]])
        return hooks.keys.sorted().flatMap { event in
            (hooks[event] ?? []).flatMap { entry in
                (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
            }
        }
    }

    @Test func findsTheStewsThatHooksCall() throws {
        let data = Data(#"""
        {"hooks": {
          "Stop": [{"hooks": [{"type": "command", "command": "/Applications/Stew.app/Contents/MacOS/stew hook stop"}]}],
          "PreToolUse": [
            {"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 ~/hooks/policy.py"}]},
            {"matcher": "*", "hooks": [{"type": "command", "command": "/u/.local/bin/stew hook pre"}]},
            {"matcher": "*", "hooks": [{"type": "command", "command": "/Applications/Stew.app/Contents/MacOS/stew hook pre"}]},
            {"matcher": "*", "hooks": [{"type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/stew hook pre"}]},
            {"matcher": "*", "hooks": [{"type": "command", "command": "/opt/tools/other hook pre"}]}
          ]
        }}
        """#.utf8)
        #expect(HookFile.stewExecutables(in: data) == ["/u/.local/bin/stew", oldTool])
        #expect(HookFile.stewExecutables(in: nil).isEmpty)
        #expect(HookFile.stewExecutables(in: Data("not json".utf8)).isEmpty)
    }

    @Test func staleMeansGoneOrAnotherCopyOfTheApp() throws {
        let otherCopy = "/Volumes/Backup/Stew.app/Contents/MacOS/stew"
        let link = "/u/.local/bin/stew"
        let gone = "/u/old-bin/stew"
        var data = try HookFile.installing(claudeHooks, executable: newTool, into: nil)
        for executable in [oldTool, otherCopy, link, gone] {
            data = try HookFile.installing([StewHook(event: "Notification", matcher: nil, arguments: "stop", timeout: 5)], executable: executable, into: data)
        }
        let existing: [String: String] = [
            newTool: newTool,
            oldTool: oldTool,
            otherCopy: otherCopy,
            link: newTool,
        ]
        let stale = HookFile.staleExecutables(in: data, current: newTool) { existing[$0] }
        #expect(Set(stale) == [oldTool, otherCopy, gone], "the link leads to this app, so its hooks stay")

        // Called through the link, the app's own tool is not stale either.
        let throughLink = HookFile.staleExecutables(in: data, current: link) { existing[$0] }
        #expect(Set(throughLink) == [oldTool, otherCopy, gone])
    }

    @Test func retargetingKeepsEverythingButThePath() throws {
        let installed = try HookFile.installing(claudeHooks, executable: oldTool, into: Data(#"""
        {"model": "opus", "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 ~/hooks/policy.py"}]}]}}
        """#.utf8))
        let moved = try #require(try HookFile.retargeting(from: oldTool, to: newTool, in: installed))
        #expect(HookFile.state(of: claudeHooks, executable: newTool, in: moved) == .complete)
        #expect(HookFile.state(of: claudeHooks, executable: oldTool, in: moved) == .none)
        #expect(try commands(moved).contains("python3 ~/hooks/policy.py"))
        #expect(try !commands(moved).contains { $0.hasPrefix(oldTool) })
        let object = try #require(try JSONSerialization.jsonObject(with: moved) as? [String: Any])
        #expect(object["model"] as? String == "opus")

        #expect(try HookFile.retargeting(from: oldTool, to: newTool, in: moved) == nil, "nothing left to move")
        #expect(try HookFile.retargeting(from: oldTool, to: newTool, in: nil) == nil)
    }

    @Test func retargetingNeverLeavesAHookTwice() throws {
        let both = try HookFile.installing(claudeHooks, executable: newTool, into: try HookFile.installing(claudeHooks, executable: oldTool, into: nil))
        let moved = try #require(try HookFile.retargeting(from: oldTool, to: newTool, in: both))
        let list = try commands(moved)
        #expect(list.count == claudeHooks.count)
        #expect(Set(list).count == list.count)
        #expect(HookFile.state(of: claudeHooks, executable: newTool, in: moved) == .complete)
    }
}
