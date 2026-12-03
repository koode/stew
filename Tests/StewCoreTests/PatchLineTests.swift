import StewCore
import Testing

struct PatchLineTests {
    @Test func readsFilesHunksAndChangedLines() {
        let patch = "*** Begin Patch\n*** Update File: src/auth/session.ts\n@@ export function ttl\n const a = 1\n-const ttl = 3600\n+const ttl = 900\n*** Add File: src/auth/refresh.ts\n+export const refresh = () => {}\n*** End Patch\n"
        #expect(PatchLine.parse(patch) == [
            .file(verb: "Update", path: "src/auth/session.ts"),
            .hunk("export function ttl"),
            .context("const a = 1"),
            .removed("const ttl = 3600"),
            .added("const ttl = 900"),
            .file(verb: "Add", path: "src/auth/refresh.ts"),
            .added("export const refresh = () => {}"),
        ])
    }

    @Test func namesDeletesAndMoves() {
        let patch = "*** Begin Patch\n*** Delete File: old.txt\n*** Update File: a.txt\n*** Move to: b.txt\n*** End Patch"
        #expect(PatchLine.parse(patch) == [
            .file(verb: "Delete", path: "old.txt"),
            .file(verb: "Update", path: "a.txt"),
            .file(verb: "Move to", path: "b.txt"),
        ])
    }

    @Test func leavesOtherCommandsAlone() {
        #expect(PatchLine.parse("git push --force origin main") == nil)
        #expect(PatchLine.parse("-rf\n+x") == nil)
    }
}
