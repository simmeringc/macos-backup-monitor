import Foundation
import Testing
@testable import BackupMonitor

/// The app judges skip patterns the way restic does. These cases are ported from restic's own
/// filter tests (internal/filter/filter_test.go) and from Go's path/filepath tests
/// (path/filepath/match_test.go), which restic's matcher calls for every wildcard component.
@Suite struct ResticMatcher {
    /// Go's filepath.Match cases: pattern, name, expected match, and whether the pattern is malformed.
    private static let goCases: [(pattern: String, name: String, match: Bool, bad: Bool)] = [
        ("abc", "abc", true, false),
        ("*", "abc", true, false),
        ("*c", "abc", true, false),
        ("a*", "a", true, false),
        ("a*", "abc", true, false),
        ("a*", "ab/c", false, false),
        ("a*/b", "abc/b", true, false),
        ("a*/b", "a/c/b", false, false),
        ("a*b*c*d*e*/f", "axbxcxdxe/f", true, false),
        ("a*b*c*d*e*/f", "axbxcxdxexxx/f", true, false),
        ("a*b*c*d*e*/f", "axbxcxdxe/xxx/f", false, false),
        ("a*b*c*d*e*/f", "axbxcxdxexxx/fff", false, false),
        ("a*b?c*x", "abxbbxdbxebxczzx", true, false),
        ("a*b?c*x", "abxbbxdbxebxczzy", false, false),
        ("ab[c]", "abc", true, false),
        ("ab[b-d]", "abc", true, false),
        ("ab[e-g]", "abc", false, false),
        ("ab[^c]", "abc", false, false),
        ("ab[^b-d]", "abc", false, false),
        ("ab[^e-g]", "abc", true, false),
        ("a\\*b", "a*b", true, false),
        ("a\\*b", "ab", false, false),
        ("a?b", "a☺b", true, false),
        ("a[^a]b", "a☺b", true, false),
        ("a???b", "a☺b", false, false),
        ("a[^a][^a][^a]b", "a☺b", false, false),
        ("[a-ζ]*", "α", true, false),
        ("*[a-ζ]", "A", false, false),
        ("a?b", "a/b", false, false),
        ("a*b", "a/b", false, false),
        ("[\\]a]", "]", true, false),
        ("[\\-]", "-", true, false),
        ("[x\\-]", "x", true, false),
        ("[x\\-]", "-", true, false),
        ("[x\\-]", "z", false, false),
        ("[\\-x]", "x", true, false),
        ("[\\-x]", "-", true, false),
        ("[\\-x]", "a", false, false),
        ("[]a]", "]", false, true),
        ("[-]", "-", false, true),
        ("[x-]", "x", false, true),
        ("[x-]", "-", false, true),
        ("[x-]", "z", false, true),
        ("[-x]", "x", false, true),
        ("[-x]", "-", false, true),
        ("[-x]", "a", false, true),
        ("\\", "a", false, true),
        ("[a-b-c]", "a", false, true),
        ("[", "a", false, true),
        ("[^", "a", false, true),
        ("[^bc", "a", false, true),
        ("a[", "a", false, true),
        ("a[", "ab", false, true),
        ("a[", "x", false, true),
        ("a/b[", "x", false, true),
        ("*x", "xxx", true, false),
    ]

    @Test func goFilepathMatch() {
        for test in Self.goCases {
            let result = GoPathMatch.match(Array(test.pattern.utf8)[...], Array(test.name.utf8)[...])
            #expect(test.bad ? result == nil : result == test.match, "Match(\(test.pattern), \(test.name))")
        }
    }

    /// restic filter.Match cases: pattern, path, expected match.
    private static let resticCases: [(pattern: String, path: String, match: Bool)] = [
        ("", "", true),
        ("", "foo", true),
        ("", "/x/y/z/foo", true),
        ("*.go", "/foo/bar/test.go", true),
        ("*.c", "/foo/bar/test.go", false),
        ("*", "/foo/bar/test.go", true),
        ("**", "/foo/bar/test.go", true),
        ("foo*", "/foo/bar/test.go", true),
        ("bar*", "/foo/bar/test.go", true),
        ("/bar*", "/foo/bar/test.go", false),
        ("bar/*", "/foo/bar/test.go", true),
        ("baz/*", "/foo/bar/test.go", false),
        ("bar/test.go", "/foo/bar/test.go", true),
        ("bar/*.go", "/foo/bar/test.go", true),
        ("ba*/*.go", "/foo/bar/test.go", true),
        ("bb*/*.go", "/foo/bar/test.go", false),
        ("test.*", "/foo/bar/test.go", true),
        ("tesT.*", "/foo/bar/test.go", false),
        ("bar/*", "/foo/bar/baz", true),
        ("bar", "/foo/bar", true),
        ("/foo/bar", "/foo/bar", true),
        ("/foo/bar/", "/foo/bar", true),
        ("/foo/bar", "/foo/baz", false),
        ("/foo/bar", "/foo/baz/", false),
        ("/foo///bar", "/foo/bar", true),
        ("/foo/../bar", "/foo/bar", false),
        ("/foo/../bar", "/bar", true),
        ("/foo", "/foo/baz", true),
        ("/foo/", "/foo/baz", true),
        ("/foo/*", "/foo", false),
        ("/foo/*", "/foo/baz", true),
        ("bar", "/foo/bar/baz", true),
        ("bar", "/foo/bar/test.go", true),
        ("/foo/*test.*", "/foo/bar/test.go", false),
        ("/foo/*/test.*", "/foo/bar/test.go", true),
        ("/foo/*/bar/test.*", "/foo/bar/test.go", false),
        ("/*/*/bar/test.*", "/foo/bar/test.go", false),
        ("/*/*/bar/test.*", "/foo/bar/baz/test.go", false),
        ("/*/*/baz/test.*", "/foo/bar/baz/test.go", true),
        ("/*/foo/bar/test.*", "/foo/bar/baz/test.go", false),
        ("/*/foo/bar/test.*", "/foo/bar/baz/test.go", false),
        ("/foo/bar/test.*", "bar/baz/test.go", false),
        ("/x/y/bar/baz/test.*", "bar/baz/test.go", false),
        ("/x/y/bar/baz/test.c", "bar/baz/test.go", false),
        ("baz/test.*", "bar/baz/test.go", true),
        ("baz/tesT.*", "bar/baz/test.go", false),
        ("test.go", "bar/baz/test.go", true),
        ("*.go", "bar/baz/test.go", true),
        ("*.c", "bar/baz/test.go", false),
        ("sdk", "/foo/bar/sdk", true),
        ("sdk", "/foo/bar/sdk/test/sdk_foo.go", true),
        ("sdk/*/cpp/*/*vars*.html", "/usr/share/doc/libreoffice/sdk/docs/cpp/ref/a00517.html", false),
        ("foo/**/bar/*.go", "/home/user/foo/work/special/project/bar/test.go", true),
        ("foo/**/bar/*.go", "/home/user/foo/bar/test.go", true),
        ("foo/**/bar/*.go", "x/foo/bar/test.go", true),
        ("foo/**/bar/*.go", "foo/bar/test.go", true),
        ("foo/**/bar/*.go", "foo/bar/baz/bar/test.go", true),
        ("foo/**/bar/*.go", "/home/user/foo/test.c", false),
        ("foo/**/bar/*.go", "bar/foo/main.go", false),
        ("foo/**/bar/*.go", "/foo/bar/main.go", true),
        ("foo/**/bar/*.go", "bar/main.go", false),
        ("foo/**/bar", "/home/user/foo/x/y/bar", true),
        ("foo/**/bar", "/home/user/foo/x/y/bar/main.go", true),
        ("foo/**/bar/**/x", "/home/user/foo/bar/x", true),
        ("foo/**/bar/**/x", "/home/user/foo/blaaa/blaz/bar/shared/work/x", true),
        ("user/**/important*", "/home/user/work/x/y/hidden/x", false),
        ("user/**/hidden*/**/c", "/home/user/work/x/y/hidden/z/a/b/c", true),
        ("c:/foo/*test.*", "c:/foo/bar/test.go", false),
        ("c:/foo", "c:/foo/bar", true),
        ("c:/foo/", "c:/foo/bar", true),
        ("c:/foo/*/test.*", "c:/foo/bar/test.go", true),
        ("c:/foo/*/bar/test.*", "c:/foo/bar/test.go", false),
    ]

    @Test func resticFilterMatch() {
        for test in Self.resticCases {
            // An empty pattern matches everything (restic returns before splitting it).
            let matched = test.pattern.isEmpty
                || ExcludeRules.match(ExcludeRules.split(test.pattern), ExcludeRules.split(test.path))
            #expect(matched == test.match, "filter.Match(\(test.pattern), \(test.path))")
        }
    }

    /// restic filter.List cases: the patterns in order (a "!" one puts back), a path, and whether it is skipped.
    private static let listCases: [(patterns: [String], path: String, match: Bool)] = [
        ([], "/foo/bar/test.go", false),
        (["*.go"], "/foo/bar/test.go", true),
        (["*.go"], "/foo/bar", false),
        (["*.c"], "/foo/bar/test.go", false),
        (["*.go", "*.c"], "/foo/bar/test.go", true),
        (["*"], "/foo/bar/test.go", true),
        (["x"], "/foo/bar/test.go", false),
        (["?"], "/foo/bar/test.go", false),
        (["?", "x"], "/foo/bar/x", true),
        (["/*/*/bar/test.*"], "/foo/bar/test.go", false),
        (["/*/*/bar/test.*"], "/foo/bar/bar", false),
        (["/*/*/bar/test.*", "*.go"], "/foo/bar/test.go", true),
        (["", "*.c"], "/foo/bar/test.go", false),
        (["!**", "*.go"], "/foo/bar/test.go", true),
        (["!**", "*.c"], "/foo/bar/test.go", false),
        (["/foo/*/test.*", "!*.c"], "/foo/bar/test.c", false),
        (["/foo/*/test.*", "!*.c"], "/foo/bar/test.go", true),
        (["/foo/*/*", "!test.*", "*.c"], "/foo/bar/test.go", false),
        (["/foo/*/*", "!test.*", "*.c"], "/foo/bar/test.c", true),
        (["/foo/*/*", "!test.*", "*.c"], "/foo/bar/file.go", true),
        (["/**/*", "!/foo", "/foo/*", "!/foo/bar"], "/foo/other/test.go", true),
        (["/**/*", "!/foo", "/foo/*", "!/foo/bar"], "/foo/bar", false),
        (["/**/*", "!/foo", "/foo/*", "!/foo/bar"], "/foo/bar/test.go", false),
        (["/**/*", "!/foo", "/foo/*", "!/foo/bar"], "/foo/bar/test.go/child", false),
        (["/**/*", "!/foo", "/foo/*", "!/foo/bar", "/foo/bar/test*"], "/foo/bar/test.go/child", true),
        (["/foo/bar/*"], "/foo", false),
        (["/foo/bar/*", "!/foo/bar/[a-m]*"], "/foo", false),
        (["/foo/**/test.c"], "/foo/bar/foo/bar/test.c", true),
        (["/foo/*/test.c"], "/foo/bar/foo/bar/test.c", false),
    ]

    @Test func resticFilterList() {
        for test in Self.listCases {
            let rules = ExcludeRules(text: test.patterns.joined(separator: "\n"), home: "/home/alex")
            #expect((rules.decidingRule(forPath: test.path) != nil) == test.match, "filter.List(\(test.patterns), \(test.path))")
        }
    }

    @Test func negatedClassesUseCaretOnly() {
        // Shell-style [!a] is not negation in Go: the ! is a plain character.
        #expect(GoPathMatch.matches("[!a]bc", "!bc") && GoPathMatch.matches("[!a]bc", "abc"))
        #expect(!GoPathMatch.matches("[!a]bc", "xbc"))
        #expect(GoPathMatch.matches("[^a]bc", "xbc") && !GoPathMatch.matches("[^a]bc", "abc"))
    }

    @Test func wildcardsReadWholeCharacters() {
        #expect(GoPathMatch.matches("caf?", "caf\u{E9}"))
        #expect(!GoPathMatch.matches("caf??", "caf\u{E9}"))
        #expect(GoPathMatch.matches("caf[\u{E0}-\u{FF}]", "caf\u{E9}"))
        #expect(GoPathMatch.matches("caf[^a]", "caf\u{E9}"))
        // A decomposed e plus accent is two characters, and the byte-for-byte rule keeps NFC and NFD apart.
        #expect(!GoPathMatch.matches("caf?", "cafe\u{301}") && GoPathMatch.matches("caf??", "cafe\u{301}"))
        #expect(!ExcludeRules.match(ExcludeRules.split("/u/caf\u{E9}"), ExcludeRules.split("/u/cafe\u{301}")))
    }

    @Test func malformedPatternsNeverMatch() {
        #expect(!GoPathMatch.matches("[a", "a") && !GoPathMatch.matches("a\\", "a\\"))
        #expect(!ExcludeRules.match(ExcludeRules.split("/h/[a-"), ExcludeRules.split("/h/a")))
    }
}
