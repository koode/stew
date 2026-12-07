import Foundation
import Testing
@testable import StewCore

@Suite struct InlineMarkdownTests {
    private typealias Run = InlineMarkdown.Run

    @Test func plainTextIsOneRun() {
        #expect(InlineMarkdown.runs("Sign the contract") == [Run(text: "Sign the contract")])
        #expect(InlineMarkdown.runs("") == [])
    }

    @Test func aLinkWhoseTextHidesItsHostShowsTheHost() {
        let url = URL(string: "https://tracker.example.com/acme/issue/ENG-394")!
        #expect(InlineMarkdown.runs("answer [ENG-394](https://tracker.example.com/acme/issue/ENG-394) today") == [
            Run(text: "answer "),
            Run(text: "ENG-394", link: url),
            Run(text: " (tracker.example.com)", link: url, isHost: true),
            Run(text: " today"),
        ])
    }

    @Test func aLinkWhoseTextNamesItsHostShowsNoHost() {
        let url = URL(string: "https://www.npmjs.com/settings/tokens")!
        #expect(InlineMarkdown.runs("[npmjs.com/settings/tokens](https://www.npmjs.com/settings/tokens)") == [
            Run(text: "npmjs.com/settings/tokens", link: url),
        ])
        #expect(InlineMarkdown.runs("<https://tracker.example.com/x>") == [Run(text: "https://tracker.example.com/x", link: URL(string: "https://tracker.example.com/x")!)])
    }

    @Test func textThatLooksLikeAnotherHostStillShowsTheRealOne() {
        let runs = InlineMarkdown.runs("[github.com/koode](https://example.net/login)")
        #expect(runs.last == Run(text: " (example.net)", link: URL(string: "https://example.net/login")!, isHost: true))
    }

    @Test func onlyWebLinksOpen() {
        #expect(InlineMarkdown.runs("[open](file:///etc/passwd)") == [Run(text: "open")])
        #expect(InlineMarkdown.runs("[run](x-apple.systempreferences:com.apple.preference)") == [Run(text: "run")])
        #expect(InlineMarkdown.runs("[go](javascript:alert(1))") == [Run(text: "go")])
    }

    @Test func boldItalicAndCode() {
        #expect(InlineMarkdown.runs("run **now**, *then* `make test`") == [
            Run(text: "run "),
            Run(text: "now", bold: true),
            Run(text: ", "),
            Run(text: "then", italic: true),
            Run(text: " "),
            Run(text: "make test", code: true),
        ])
    }

    @Test func blockSyntaxStaysAsTyped() {
        #expect(InlineMarkdown.plain("# Heading") == "# Heading")
        #expect(InlineMarkdown.plain("- one\n- two") == "- one\n- two")
        #expect(InlineMarkdown.plain("> quoted") == "> quoted")
    }

    @Test func identifiersAndArithmeticKeepTheirCharacters() {
        #expect(InlineMarkdown.plain("set snake_case_name to 5 * 3") == "set snake_case_name to 5 * 3")
        #expect(InlineMarkdown.plain("an unpaired ` backtick") == "an unpaired ` backtick")
    }

    @Test func plainDropsTheMarkup() {
        #expect(InlineMarkdown.plain("answer [ENG-394](https://tracker.example.com/i/394) and **now**") == "answer ENG-394 (tracker.example.com) and now")
    }
}
