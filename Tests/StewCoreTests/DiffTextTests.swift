import StewCore
import Testing

struct DiffTextTests {
    @Test func aCommandWithoutADiffIsOneText() {
        #expect(DiffText.segments("git push --force origin main") == [.text("git push --force origin main")])
    }

    @Test func aGitDiffInAHeredocSplitsOutOfTheCommand() {
        let command = """
            git apply <<'EOF'
            diff --git a/src/app.ts b/src/app.ts
            index 3b18e51..a9c2f07 100644
            --- a/src/app.ts
            +++ b/src/app.ts
            @@ -1,3 +1,3 @@ export function main()
             const a = 1
            -const b = 2
            +const b = 3
             const c = 4
            EOF
            """
        #expect(DiffText.segments(command) == [
            .text("git apply <<'EOF'"),
            .diff([
                .file(verb: "Update", path: "src/app.ts"),
                .hunk("export function main()"),
                .context("const a = 1"),
                .removed("const b = 2"),
                .added("const b = 3"),
                .context("const c = 4"),
            ]),
            .text("EOF"),
        ])
    }

    @Test func aTextSegmentIsASliceOfTheWholeText() throws {
        let command = "cat <<EOF\n@@ -1 +1 @@\n-a\n+b\nEOF"
        guard case .text(let tail) = try #require(DiffText.segments(command).last) else {
            Issue.record("the last segment is not text")
            return
        }
        #expect(command[tail.startIndex...] == "EOF")
    }

    @Test func namesAddedDeletedAndRenamedFiles() {
        let diff = """
            diff --git a/new.txt b/new.txt
            new file mode 100644
            --- /dev/null
            +++ b/new.txt
            @@ -0,0 +1 @@
            +hello
            diff --git a/old.txt b/old.txt
            deleted file mode 100644
            --- a/old.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye
            diff --git a/a.txt b/b.txt
            similarity index 100%
            rename from a.txt
            rename to b.txt
            """
        #expect(DiffText.segments(diff) == [.diff([
            .file(verb: "Add", path: "new.txt"),
            .added("hello"),
            .file(verb: "Delete", path: "old.txt"),
            .removed("bye"),
            .file(verb: "Update", path: "a.txt"),
            .file(verb: "Move to", path: "b.txt"),
        ])])
    }

    @Test func readsDiffUWithTimestamps() {
        let diff = "--- notes.txt\t2026-12-03 10:00:00\n+++ notes.txt\t2026-12-03 10:05:00\n@@ -1,2 +1,2 @@\n-old\n+new\n same\n\\ No newline at end of file"
        #expect(DiffText.segments(diff) == [.diff([
            .file(verb: "Update", path: "notes.txt"),
            .removed("old"),
            .added("new"),
            .context("same"),
        ])])
    }

    @Test func aHunkEndsAfterTheLinesItCounts() {
        // The "-x" after the hunk is an argument of the next command, not a removed line.
        let command = "patch -p1 <<EOF\n@@ -1 +1 @@\n-a\n+b\nEOF\nls\n-x"
        #expect(DiffText.segments(command) == [
            .text("patch -p1 <<EOF"),
            .diff([.removed("a"), .added("b")]),
            .text("EOF\nls\n-x"),
        ])
    }

    @Test func anEmptyLineInsideAHunkIsContext() {
        #expect(DiffText.segments("@@ -1,3 +1,3 @@\n a\n\n-b\n+c") == [.diff([.context("a"), .context(""), .removed("b"), .added("c")])])
    }

    @Test func dashesWithoutAHunkStayText() {
        let text = "--- \n+++ more\nnot a hunk"
        #expect(DiffText.segments(text) == [.text(text[...])])
    }

    @Test func aCodexPatchReadsAsBefore() {
        let patch = "*** Begin Patch\n*** Update File: a.txt\n-old\n+new\n*** End Patch"
        #expect(DiffText.segments(patch) == [.diff(PatchLine.parse(patch)!)])
    }

    @Test func aCodexPatchInAHeredoc() {
        let command = "apply_patch <<'EOF'\n*** Begin Patch\n*** Add File: b.txt\n+hi\n*** End Patch\nEOF"
        #expect(DiffText.segments(command) == [
            .text("apply_patch <<'EOF'"),
            .diff([.file(verb: "Add", path: "b.txt"), .added("hi")]),
            .text("EOF"),
        ])
    }
}
