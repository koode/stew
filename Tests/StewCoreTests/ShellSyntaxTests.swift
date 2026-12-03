import StewCore
import Testing

struct ShellSyntaxTests {
    /// Each token as its kind and text, in order.
    private func read(_ command: String) -> [String] {
        ShellSyntax.tokens(in: command).map { "\($0.kind) \(command[$0.range])" }
    }

    @Test func colorsTheProgramFlagsAndPaths() {
        #expect(read("rm -rf ~/build --verbose") == ["command rm", "flag -rf", "path ~/build", "flag --verbose"])
    }

    @Test func aFlagWithAValueColorsOnlyTheFlag() {
        #expect(read("swift run --out=/tmp/shots") == ["command swift", "flag --out"])
    }

    @Test func eachStageOfAPipelineHasItsOwnProgram() {
        #expect(read("cat log.txt | grep -c error && echo done; ls") == [
            "command cat", "operator |", "command grep", "flag -c", "operator &&", "command echo", "operator ;", "command ls",
        ])
    }

    @Test func stringsAndVariables() {
        #expect(read("echo \"hello $USER\" 'it''s' $HOME ${name} $1") == [
            "command echo", "string \"hello $USER\"", "string 'it'", "string 's'", "variable $HOME", "variable ${name}", "variable $1",
        ])
    }

    @Test func anEscapedQuoteStaysInsideItsString() {
        #expect(read(#"git commit -m "say \"hi\"""#) == ["command git", "flag -m", #"string "say \"hi\"""#])
    }

    @Test func assignmentsBeforeTheProgram() {
        #expect(read("NODE_ENV=production FLAG=\"a b\" node app.js") == [
            "variable NODE_ENV", "variable FLAG", "string \"a b\"", "command node",
        ])
    }

    @Test func redirectionsAndSubstitutions() {
        #expect(read("make 2>&1 > out.log") == ["command make", "operator 2>&1", "operator >"])
        #expect(read("cd $(git rev-parse --show-toplevel)") == [
            "command cd", "operator $(", "command git", "flag --show-toplevel", "operator )",
        ])
    }

    @Test func sudoAndXargsKeepTheProgramColored() {
        #expect(read("sudo rm /etc/hosts") == ["command sudo", "command rm", "path /etc/hosts"])
        #expect(read("find . | xargs wc -l") == ["command find", "operator |", "command xargs", "command wc", "flag -l"])
    }

    @Test func reservedWords() {
        #expect(read("for name in a b; do echo $name; done") == [
            "operator for", "operator in", "operator ;", "operator do", "command echo", "variable $name", "operator ;", "operator done",
        ])
        #expect(read("grep in notes.md") == ["command grep"])
    }

    @Test func commentsRunToTheEndOfTheLine() {
        #expect(read("ls # list it\npwd") == ["command ls", "comment # list it", "command pwd"])
    }

    @Test func aHeredocBodyStaysUncolored() {
        let command = "cat <<'EOF' > notes.txt\nrm -rf / | $HOME\nEOF\necho done"
        #expect(read(command) == ["command cat", "operator <<", "operator >", "command echo"])
    }

    @Test func aContinuedLineKeepsItsCommand() {
        #expect(read("docker run \\\n  --rm image") == ["command docker", "flag --rm"])
    }

    @Test func aURLIsNotAPath() {
        #expect(read("curl https://example.com/a") == ["command curl"])
    }

    @Test func unclosedQuotesDoNotFail() {
        #expect(read("echo \"open") == ["command echo", "string \"open"])
        #expect(read("echo $") == ["command echo"])
        #expect(read("") == [])
    }

    @Test func aToolLineIsNotShell() {
        #expect(PermissionRequest(action: "", command: "git status", reason: "").commandIsShell)
        #expect(!PermissionRequest(action: "", command: "WebFetch: https://example.com", reason: "").commandIsShell)
        #expect(!PermissionRequest(action: "", command: nil, reason: "").commandIsShell)
    }
}
