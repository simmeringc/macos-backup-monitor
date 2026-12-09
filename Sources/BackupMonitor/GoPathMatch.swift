import Foundation

/// A port of Go's `path/filepath.Match` for Unix (the version restic's filter package calls for every
/// path component that has a wildcard), so the app judges a pattern the way restic does. Not
/// POSIX `fnmatch`: a class is negated with `^` (a `!` is an ordinary character), `?` and
/// classes read one UTF-8 character, `\` escapes the next character, and none of `*`, `?` or a
/// class ever matches a `/`.
///
/// A malformed pattern (restic refuses to run with one) never matches here.
enum GoPathMatch {
    private static let slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), question = UInt8(ascii: "?")
    private static let open = UInt8(ascii: "["), close = UInt8(ascii: "]"), caret = UInt8(ascii: "^")
    private static let backslash = UInt8(ascii: "\\"), dash = UInt8(ascii: "-")
    private static let runeError: UInt32 = 0xFFFD

    typealias Bytes = ArraySlice<UInt8>

    static func matches(_ pattern: String, _ name: String) -> Bool {
        match(Array(pattern.utf8)[...], Array(name.utf8)[...]) ?? false
    }

    /// nil when the pattern is malformed (Go's ErrBadPattern).
    static func match(_ pattern: Bytes, _ name: Bytes) -> Bool? {
        var pattern = pattern, name = name
        patterns: while !pattern.isEmpty {
            let scanned = scanChunk(pattern)
            pattern = scanned.rest
            let chunk = scanned.chunk
            if scanned.star && chunk.isEmpty {
                // A trailing * matches the rest of the name unless it has a /.
                return !name.contains(slash)
            }
            let here = matchChunk(chunk, name)
            // The last chunk must use up the name, or a later star could still make it match.
            if here.ok && (here.rest.isEmpty || !pattern.isEmpty) {
                name = here.rest
                continue
            }
            if here.bad { return nil }
            if scanned.star {
                // Look for a match skipping i + 1 bytes. A star never skips a /.
                var i = name.startIndex
                while i < name.endIndex && name[i] != slash {
                    let skipped = matchChunk(chunk, name[(i + 1)...])
                    if skipped.ok {
                        if pattern.isEmpty && !skipped.rest.isEmpty { i += 1; continue }
                        name = skipped.rest
                        continue patterns
                    }
                    if skipped.bad { return nil }
                    i += 1
                }
            }
            return false
        }
        return name.isEmpty
    }

    /// The next segment of the pattern: a string without stars, possibly after some stars.
    private static func scanChunk(_ pattern: Bytes) -> (star: Bool, chunk: Bytes, rest: Bytes) {
        var pattern = pattern
        var star = false
        while pattern.first == Self.star { pattern = pattern.dropFirst(); star = true }
        var inRange = false
        var i = pattern.startIndex
        while i < pattern.endIndex {
            switch pattern[i] {
            case backslash:
                if i + 1 < pattern.endIndex { i += 1 }
            case open: inRange = true
            case close: inRange = false
            case Self.star:
                if !inRange { return (star, pattern[..<i], pattern[i...]) }
            default: break
            }
            i += 1
        }
        return (star, pattern, [])
    }

    /// Whether the chunk (literals, classes and `?`) matches the start of `s`; returns what is left of `s`.
    private static func matchChunk(_ chunk: Bytes, _ s: Bytes) -> (rest: Bytes, ok: Bool, bad: Bool) {
        var chunk = chunk, s = s
        // After a failure the loop keeps reading the chunk, only to check that it is well formed.
        var failed = false
        while let head = chunk.first {
            failed = failed || s.isEmpty
            switch head {
            case open:
                var r: UInt32 = 0
                if !failed {
                    let decoded = decodeRune(s)
                    r = decoded.rune
                    s = s.dropFirst(decoded.size)
                }
                chunk = chunk.dropFirst()
                var negated = false
                if chunk.first == caret { negated = true; chunk = chunk.dropFirst() }
                var matched = false
                var ranges = 0
                while true {
                    if chunk.first == close && ranges > 0 { chunk = chunk.dropFirst(); break }
                    guard let low = getEsc(chunk) else { return ([], false, true) }
                    chunk = low.rest
                    var high = low.rune
                    if chunk.first == dash {
                        guard let upper = getEsc(chunk.dropFirst()) else { return ([], false, true) }
                        high = upper.rune
                        chunk = upper.rest
                    }
                    matched = matched || (low.rune <= r && r <= high)
                    ranges += 1
                }
                failed = failed || matched == negated
            case question:
                if !failed {
                    failed = s.first == slash
                    s = s.dropFirst(decodeRune(s).size)
                }
                chunk = chunk.dropFirst()
            case backslash:
                chunk = chunk.dropFirst()
                if chunk.isEmpty { return ([], false, true) }
                fallthrough
            default:
                if !failed {
                    failed = chunk.first != s.first
                    s = s.dropFirst()
                }
                chunk = chunk.dropFirst()
            }
        }
        return failed ? ([], false, false) : (s, true, false)
    }

    /// One possibly escaped character of a class; nil for a malformed class.
    private static func getEsc(_ chunk: Bytes) -> (rune: UInt32, rest: Bytes)? {
        var chunk = chunk
        guard let first = chunk.first, first != dash, first != close else { return nil }
        if first == backslash {
            chunk = chunk.dropFirst()
            if chunk.isEmpty { return nil }
        }
        let decoded = decodeRune(chunk)
        if decoded.rune == runeError && decoded.size == 1 { return nil }
        let rest = chunk.dropFirst(decoded.size)
        if rest.isEmpty { return nil }
        return (decoded.rune, rest)
    }

    /// Go's utf8.DecodeRune: an invalid or truncated sequence is one RuneError byte. `s` is not empty.
    private static func decodeRune(_ s: Bytes) -> (rune: UInt32, size: Int) {
        guard let b0 = s.first else { return (runeError, 0) }
        if b0 < 0x80 { return (UInt32(b0), 1) }
        func byte(_ n: Int) -> UInt8? { s.count > n ? s[s.startIndex + n] : nil }
        func continuation(_ n: Int, _ range: ClosedRange<UInt8> = 0x80...0xBF) -> UInt32? {
            guard let b = byte(n), range.contains(b) else { return nil }
            return UInt32(b & 0x3F)
        }
        switch b0 {
        case 0xC2...0xDF:
            if let c1 = continuation(1) { return (UInt32(b0 & 0x1F) << 6 | c1, 2) }
        case 0xE0...0xEF:
            let second: ClosedRange<UInt8> = b0 == 0xE0 ? 0xA0...0xBF : (b0 == 0xED ? 0x80...0x9F : 0x80...0xBF)
            if let c1 = continuation(1, second), let c2 = continuation(2) {
                return (UInt32(b0 & 0x0F) << 12 | c1 << 6 | c2, 3)
            }
        case 0xF0...0xF4:
            let second: ClosedRange<UInt8> = b0 == 0xF0 ? 0x90...0xBF : (b0 == 0xF4 ? 0x80...0x8F : 0x80...0xBF)
            if let c1 = continuation(1, second), let c2 = continuation(2), let c3 = continuation(3) {
                return (UInt32(b0 & 0x07) << 18 | c1 << 12 | c2 << 6 | c3, 4)
            }
        default: break
        }
        return (runeError, 1)
    }
}
