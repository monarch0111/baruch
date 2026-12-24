import BaruchNotes
import Foundation

/// The file paths in what the user wrote. Only looks at what is there; it opens nothing.
enum TypedPaths {
    struct Mention: Equatable {
        /// As it was written.
        let raw: String
        let url: URL
        let exists: Bool
    }

    static func find(in text: String, home: String = NSHomeDirectory()) -> [Mention] {
        text.split(whereSeparator: \.isNewline).flatMap { line -> [Mention] in
            var found: [Mention] = [], rest = line[...], before: Character?, earlier: Character?
            while let first = rest.first {
                if before.map({ !$0.isLetter && !$0.isNumber && !"/\\.~_-".contains($0) }) ?? true || isHebrewPrefix(earlier, before, of: rest), let mention = mention(at: rest, after: before, home: home) {
                    found.append(mention)
                    rest = rest.dropFirst(mention.raw.count)
                    (earlier, before) = (nil, " ")
                } else {
                    (earlier, before) = (before, first)
                    rest = rest.dropFirst()
                }
            }
            return found
        }
    }

    private static let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "`": "`", "«": "»", "„": "“"]

    private static func mention(at text: Substring, after before: Character?, home: String) -> Mention? {
        guard starts(text) else { return nil }
        // In quotes, all of it is the path. Without the closing one the user is still typing, or it is an apostrophe.
        if let close = before.flatMap({ quotes[$0] }), let end = text.firstIndex(of: close) {
            let raw = text[..<end]
            return read(raw, home: home, isWhole: true)
        }
        // A path may have spaces, so it is the longest piece from here that is a file.
        let line = text.prefix(1_024)
        var ends = line.indices.filter { line[$0].isWhitespace }
        ends.append(line.endIndex)
        for end in ends.reversed() {
            var raw = line[..<end]
            while true {
                if let mention = read(raw, home: home, isWhole: false), mention.exists { return mention }
                // At the end of a sentence.
                guard let last = raw.last, ".,;:!?)]}>\"'”’…".contains(last) else { break }
                raw = raw.dropLast()
            }
        }
        // Nothing is there. It was meant as a file if it ends like one.
        for end in ends {
            var raw = line[..<end]
            while let last = raw.last, ".,;:!?)]}>\"'”’…".contains(last) { raw = raw.dropLast() }
            if let mention = read(raw, home: home, isWhole: false), CallFile.isSupported(mention.url) { return mention }
        }
        return nil
    }

    /// "In", "to" and such are letters in front of the word: ב~/offer.pdf, or ב-~/offer.pdf.
    private static func isHebrewPrefix(_ earlier: Character?, _ before: Character?, of text: Substring) -> Bool {
        guard text.hasPrefix("~/") || text.lowercased().hasPrefix("file://"), let letter = before == "-" ? earlier : before else { return false }
        return ("\u{05D0}"..."\u{05EA}").contains(letter)
    }

    private static func starts(_ text: Substring) -> Bool {
        // Not "Tom / Dana".
        text.hasPrefix("~/") || text.lowercased().hasPrefix("file://") || text.hasPrefix("/") && !text.hasPrefix("//") && text.dropFirst().first?.isWhitespace != true
    }

    /// Nil for something that isn't a path to anything, such as "/" or "/month".
    private static func read(_ raw: Substring, home: String, isWhole: Bool) -> Mention? {
        var path = String(raw)
        if path.lowercased().hasPrefix("file://") {
            path = String(path.dropFirst("file://".count))
            if path.lowercased().hasPrefix("localhost/") { path = String(path.dropFirst("localhost".count)) }
            path = path.removingPercentEncoding ?? path
        } else if path.hasPrefix("~/") {
            guard path.count > 2 else { return nil }
            path = home + path.dropFirst()
        }
        guard path.hasPrefix("/"), path.count > 1 else { return nil }
        // As it is; as Terminal writes it; and without the invisible marks that come along when text with Hebrew is copied.
        let plain = path.replacing(/\\(.)/) { String($0.output.1) }
        let ways = [path, plain, String(String.UnicodeScalarView(plain.unicodeScalars.filter { !isMark($0) }))]
        var isFolder: ObjCBool = false
        for way in ways where FileManager.default.fileExists(atPath: way, isDirectory: &isFolder) {
            // "/tmp" in a sentence is more likely a word than a wish.
            if isFolder.boolValue, !isWhole, way.split(separator: "/").count < 3 { return nil }
            return Mention(raw: String(raw), url: URL(filePath: way), exists: true)
        }
        let url = URL(filePath: ways[2])
        return !isWhole || CallFile.isSupported(url) ? Mention(raw: String(raw), url: url, exists: false) : nil
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar { case "\u{200E}", "\u{200F}", "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}": true; default: false }
    }
}
