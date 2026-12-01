import Testing
@testable import TMacsCore

@Suite struct PathReferenceTests {
    @Test func parsesSelections() {
        #expect(PathReference.parse("src/main.swift:42:7") == PathReference(path: "src/main.swift", line: 42, column: 7))
        #expect(PathReference.parse("  \"~/notes.md\"  ") == PathReference(path: "~/notes.md", line: nil, column: nil))
        #expect(PathReference.parse("/etc/hosts:3") == PathReference(path: "/etc/hosts", line: 3, column: nil))
        #expect(PathReference.parse("see ./a b.txt,") == PathReference(path: "see ./a b.txt", line: nil, column: nil))
        #expect(PathReference.parse("(README.md)") == PathReference(path: "README.md", line: nil, column: nil))
        #expect(PathReference.parse("host:path") == PathReference(path: "host:path", line: nil, column: nil))   // not numeric: stays a path
        #expect(PathReference.parse("a.txt:12:") == PathReference(path: "a.txt:12:", line: nil, column: nil) || PathReference.parse("a.txt:12:")?.path == "a.txt")
        #expect(PathReference.parse("") == nil && PathReference.parse("   ") == nil && PathReference.parse("two\nlines") == nil)
    }

    @Test func resolvesAgainstWorkingDirectory() {
        func r(_ s: String, _ cwd: String?) -> String { PathReference.parse(s)!.resolved(in: cwd) }
        #expect(r("src/a.swift", "/home/me/proj") == "/home/me/proj/src/a.swift")
        #expect(r("../b.md", "/home/me/proj") == "/home/me/b.md")
        #expect(r("./x//y.txt", "/tmp/") == "/tmp/x/y.txt")
        #expect(r("/abs/../etc/hosts", "/anywhere") == "/etc/hosts")
        #expect(r("~/notes.md", "/anywhere") == "~/notes.md")
        #expect(r("rel.txt", nil) == "rel.txt")
        #expect(r("../../../../x", "/a") == "/x")
    }
}
