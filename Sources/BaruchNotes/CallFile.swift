import AppKit
import NaturalLanguage
import PDFKit
import UniformTypeIdentifiers

/// A file the user gave for a call. Its text is read here, on this Mac, and kept in memory only.
public struct CallFile: Identifiable, Equatable, Sendable {
    /// Bigger files are refused, not cut: a part that is silently missing would look like "it isn't in there".
    public static let maximumBytes = 50_000_000
    /// About 700 full pages.
    public static let maximumCharacters = 2_000_000
    /// At once, for one call.
    public static let maximumCount = 10

    public enum Failure: Error, Equatable, Sendable {
        case missing, unreadable, folder, unsupported, tooBig, noText
        /// A PDF of pictures of pages.
        case scanned
        case locked
        /// In a folder with keys or passwords, which Baruch never reads.
        case keys
    }

    /// A piece short enough to send with others.
    struct Part: Sendable {
        var page: Int?
        var heading: String?
        var line: Int?
        let text: String
        /// Counted once: for a long file in Hebrew it takes a while, and every answer needs it.
        let length: Int

        init(page: Int?, heading: String?, line: Int?, text: String) {
            (self.page, self.heading, self.line, self.text, length) = (page, heading, line, text, text.count)
        }
    }

    public let id: UUID
    public let name: String
    /// Nil for a file without pages.
    public let pages: Int?
    /// Pages of a PDF that are only a picture, so nothing in them can be found.
    public let pagesWithoutText: Int
    /// In English, for the model: a query has to be in the language of the file.
    let language: String?
    let parts: [Part]
    let index: FileIndex

    public static func == (a: CallFile, b: CallFile) -> Bool { a.id == b.id }

    /// Takes up to a few seconds for a long one, so not on the main thread.
    public init(id: UUID = UUID(), reading link: URL) throws(Failure) {
        // What it is and where is asked of the file itself, not of a link to it.
        let url = link.resolvingSymlinksInPath()
        guard !Self.holdsKeys(link), !Self.holdsKeys(url) else { throw .keys }
        guard FileManager.default.fileExists(atPath: url.path) else { throw .missing }
        guard let facts = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey]) else { throw .unreadable }
        guard facts.isDirectory != true else { throw .folder }
        guard facts.isRegularFile == true, let size = facts.fileSize else { throw .unreadable }
        guard let type = Self.type(of: url) else { throw .unsupported }
        guard size <= Self.maximumBytes else { throw .tooBig }
        guard let data = try? Data(contentsOf: url) else { throw .unreadable }

        var blocks: [Block], pages: Int?, empty = 0
        switch type {
        case .pdf:
            guard let document = PDFDocument(data: data) else { throw .unreadable }
            guard !document.isLocked else { throw .locked }
            (blocks, pages) = ([], document.pageCount)
            var length = 0
            for number in 0..<document.pageCount {
                let text = autoreleasepool { document.page(at: number)?.string ?? "" }.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { empty += 1 }
                length += text.count
                guard length <= Self.maximumCharacters else { throw .tooBig }
                blocks.append(Block(page: number + 1, text: text))
            }
            // A scan often has a page number or a stamp as text.
            guard length >= 20 || empty == 0 && length > 0 else { throw .scanned }
        case .rich(let kind):
            // The type is named, never guessed: HTML, for one, could load things from the web.
            guard let text = try? NSAttributedString(data: data, options: [.documentType: kind], documentAttributes: nil) else { throw .unreadable }
            guard text.length <= Self.maximumCharacters else { throw .tooBig }
            blocks = Self.blocks(text)
        case .plain:
            guard let text = Self.decode(data) else { throw .unreadable }
            guard text.count <= Self.maximumCharacters else { throw .tooBig }
            blocks = Self.blocks(text, isMarkdown: ["md", "markdown"].contains(url.pathExtension.lowercased()))
        }

        let parts = blocks.flatMap(Self.split)
        guard !parts.isEmpty else { throw .noText }
        self.id = id
        // It is shown, sent and saved, so it stays one short line.
        name = String(link.lastPathComponent.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(120))
        self.pages = pages
        pagesWithoutText = empty
        self.parts = parts
        index = FileIndex(parts.map { [$0.heading, $0.text].compactMap { $0 }.joined(separator: " ") })
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(parts.prefix(8).map(\.text).joined(separator: "\n").prefix(4_000)))
        language = recognizer.dominantLanguage.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0.rawValue) }
    }

    /// The same places that a lookup in the user's files may not read (`LookUp.deniedReads`).
    static func holdsKeys(_ url: URL, home: String = NSHomeDirectory()) -> Bool {
        var path = url.standardizedFileURL.path
        // Another way to write the same place.
        if path.hasPrefix("/System/Volumes/Data/") { path.removeFirst("/System/Volumes/Data".count) }
        let homes = Set([home, URL(filePath: home).resolvingSymlinksInPath().path])
        return ClaudeCLI.LookUp.deniedReads.contains { rule in
            let pattern = rule.dropFirst("Read(".count).dropLast()
            let patterns = pattern.hasPrefix("~") ? homes.map { $0 + pattern.dropFirst() } : [String(pattern.dropFirst())]
            // `*` matches slashes too here. The Mac's disk doesn't tell capitals apart.
            return patterns.contains { fnmatch($0, path, FNM_CASEFOLD) == 0 }
        }
    }

    // MARK: Kinds of files

    private enum Kind { case pdf, rich(NSAttributedString.DocumentType), plain }
    private static let word = "org.openxmlformats.wordprocessingml.document"

    /// What the picker offers.
    public static let types: [UTType] = [.pdf, .rtf, UTType(word), .plainText, .commaSeparatedText, .json].compactMap { $0 }

    /// Whether the ending is one of a file that can be read.
    public static func isSupported(_ url: URL) -> Bool { type(of: url) != nil }

    private static func type(of url: URL) -> Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .rtf) { return .rich(.rtf) }
        if type.identifier == word { return .rich(.officeOpenXML) }
        return type.conforms(to: .plainText) || type.conforms(to: .commaSeparatedText) || type.conforms(to: .json) ? .plain : nil
    }

    private static func decode(_ data: Data) -> String? {
        var text = String(data: data, encoding: .utf8)
        if text == nil {
            var found: NSString?
            let encoding = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false], convertedString: &found, usedLossyConversion: nil)
            text = encoding == 0 ? nil : found as String?
        }
        // Another kind of file with the wrong ending.
        guard let text, !text.unicodeScalars.prefix(4_000).contains("\0") else { return nil }
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    // MARK: Parts

    private struct Block { var page: Int? = nil, heading: String? = nil, line: Int? = nil, text: String }

    private static func blocks(_ text: String, isMarkdown: Bool) -> [Block] {
        var blocks: [Block] = [], heading: String?, lines: [Substring] = [], length = 0, start = 1, isCode = false
        func close() {
            blocks.append(Block(heading: heading, line: heading == nil ? start : nil, text: lines.joined(separator: "\n")))
            (lines, length) = ([], 0)
        }
        for (number, line) in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if isMarkdown, line.hasPrefix("```") { isCode.toggle() }
            let title = isMarkdown && !isCode ? line.firstMatch(of: /^#{1,6}\s+(.+?)\s*#*$/)?.1 : nil
            // Without headings, the line number is all that says where something is, so it has to be close.
            let isEnough = heading == nil && (lines.count >= 40 || length > 900 || length > 600 && line.allSatisfy(\.isWhitespace))
            if title != nil || isEnough {
                close()
                start = number + 1
            }
            if let title { heading = String(title.prefix(100)) } else { lines.append(line); length += line.count }
        }
        close()
        return blocks
    }

    /// A short line that is bold, or bigger than most of the text, is a heading.
    private static func blocks(_ text: NSAttributedString) -> [Block] {
        var sizes: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, range, _ in
            if let font = font as? NSFont { sizes[font.pointSize, default: 0] += range.length }
        }
        let usual = sizes.max { $0.value < $1.value }?.key ?? 12
        var blocks: [Block] = [], heading: String?, lines: [String] = []
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { line, range, _, _ in
            guard let line = line?.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{FFFC}"))), !line.isEmpty else { return }
            let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            let stands = font.map { $0.pointSize > usual + 0.5 || $0.fontDescriptor.symbolicTraits.contains(.bold) } ?? false
            if stands, line.count <= 100, !line.hasSuffix(".") {
                blocks.append(Block(heading: heading, text: lines.joined(separator: "\n")))
                (heading, lines) = (line, [])
            } else { lines.append(line) }
        }
        blocks.append(Block(heading: heading, text: lines.joined(separator: "\n")))
        return blocks
    }

    /// At most this long, cut between paragraphs, lines or words.
    static let partLength = 1_200

    private static func split(_ block: Block) -> [Part] {
        var rest = Substring(block.text.trimmingCharacters(in: .whitespacesAndNewlines)), parts: [Part] = []
        while !rest.isEmpty {
            var end = rest.index(rest.startIndex, offsetBy: partLength, limitedBy: rest.endIndex) ?? rest.endIndex
            if end < rest.endIndex {
                let half = rest.index(rest.startIndex, offsetBy: partLength / 2), later = rest[half..<end]
                end = ["\n\n", "\n", ". ", " "].lazy.compactMap { later.range(of: $0, options: .backwards)?.upperBound }.first ?? end
            }
            let text = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(Part(page: block.page, heading: block.heading, line: block.line, text: text)) }
            rest = rest[end...]
        }
        return parts
    }

    /// Where a part is, for the user: the file, and the page, heading or line.
    func source(of part: Int) -> String {
        let part = parts[part]
        if let page = part.page { return String(localized: "\(name), page \(page)") }
        if let heading = part.heading { return "\(name), \(heading)" }
        if let line = part.line, line > 1 { return String(localized: "\(name), from line \(line)") }
        return name
    }
}
