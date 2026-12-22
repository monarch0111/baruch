import SwiftUI

/// Notes a host keeps as Markdown, read block by block: headings, points, numbered steps, tables, code and paragraphs.
/// Nothing in them becomes a link: they can repeat what a stranger said on the call.
public struct NotesMarkdown: Equatable, Sendable {
    enum Block: Equatable, Sendable {
        case heading(String), point(String, depth: Int), step(String, number: String, depth: Int), paragraph(String), code(String)
        case row([String], isHeader: Bool)

        var words: String {
            switch self {
            case .heading(let text), .point(let text, _), .step(let text, _, _), .paragraph(let text), .code(let text): text
            case .row(let cells, _): cells.joined(separator: " · ")
            }
        }
    }
    let blocks: [Block]

    public init(_ text: String) {
        var blocks: [Block] = [], code: [String]?
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            let words = line.trimmingCharacters(in: .whitespaces)
            if words.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))); code = nil } else { code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            guard !words.isEmpty, !words.allSatisfy({ "-*_ ".contains($0) }) else { continue }
            let depth = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
            if let match = words.wholeMatch(of: /#{1,6}\s+(.+?)\s*#*/) {
                blocks.append(.heading(Self.bare(String(match.1))))
            } else if let match = words.wholeMatch(of: /\*\*([^*]+)\*\*:?/) {
                blocks.append(.heading(String(match.1)))  // A line that is all bold is meant as one.
            } else if let match = words.wholeMatch(of: /[-*•+]\s+(.+)/) {
                blocks.append(.point(String(match.1).replacing(/^\[[ xX]\]\s*/, with: ""), depth: depth))
            } else if let match = words.wholeMatch(of: /(\d+)[.)]\s+(.+)/) {
                blocks.append(.step(String(match.2), number: String(match.1), depth: depth))
            } else if words.hasPrefix("|"), words.dropFirst().contains("|") {
                let cells = words.trimmingCharacters(in: ["|"]).split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }) { continue }
                let isHeader = index + 1 < lines.count && lines[index + 1].wholeMatch(of: /[\s|:]*-[\s|:\-]*/) != nil
                blocks.append(.row(cells, isHeader: isHeader))
            } else { blocks.append(.paragraph(words)) }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        self.blocks = blocks
    }

    private static func bare(_ text: String) -> String { text.replacingOccurrences(of: "**", with: "") }

    /// Bold, italic and code inside a line. A link keeps its words, and its address in brackets.
    static func inline(_ text: String) -> AttributedString {
        guard let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(text) }
        var result = AttributedString()
        for run in parsed.runs {
            var piece = AttributedString(parsed[run.range])
            piece.link = nil
            piece.imageURL = nil
            if let link = run.link?.absoluteString, link != String(piece.characters) { piece.append(AttributedString(" (\(link))")) }
            result.append(piece)
        }
        return result
    }

    // MARK: For other apps

    /// Without marks, for a message.
    public var plainText: String {
        var result = ""
        for (index, block) in blocks.enumerated() {
            func words(_ text: String) -> String { String(Self.inline(text).characters) }
            let line = switch block {
            case .heading(let text): words(text)
            case .point(let text, let depth): String(repeating: "  ", count: depth) + "• " + words(text)
            case .step(let text, let number, let depth): String(repeating: "  ", count: depth) + "\(number). " + words(text)
            case .paragraph(let text): words(text)
            case .code(let text): text
            case .row(let cells, _): cells.map(words).joined(separator: " · ")
            }
            var isApart = false
            switch block { case .heading, .paragraph, .code: isApart = true; default: break }
            if index > 0 {
                if case .heading = blocks[index - 1] { isApart = false }
                result += isApart ? "\n\n" : "\n"
            }
            result += line
        }
        return result
    }

    /// The same with headings and lists, for pasting into an email or document.
    public var html: String {
        var html = "", open: String?
        for block in blocks {
            let list: String? = switch block { case .point: "ul"; case .step: "ol"; case .row: "table"; default: nil }
            if list != open {
                if let open { html += "</\(open)>" }
                if let list { html += "<\(list)>" }
                open = list
            }
            let part = switch block {
            case .heading(let text): "<h3>\(Self.html(text))</h3>"
            case .point(let text, _): "<li>\(Self.html(text))</li>"
            case .step(let text, let number, _): "<li value=\"\(number)\">\(Self.html(text))</li>"
            case .paragraph(let text): "<p>\(Self.html(text))</p>"
            case .code(let text): "<pre>\(Self.safe(text))</pre>"
            case .row(let cells, let isHeader): "<tr>" + cells.map { isHeader ? "<th>\(Self.html($0))</th>" : "<td>\(Self.html($0))</td>" }.joined() + "</tr>"
            }
            html += part
        }
        return html + (open.map { "</\($0)>" } ?? "")
    }

    private static func html(_ text: String) -> String {
        let line = inline(text)
        return line.runs.map { run in
            var words = safe(String(line[run.range].characters))
            let style = run.inlinePresentationIntent ?? []
            if style.contains(.code) { words = "<code>\(words)</code>" }
            if style.contains(.emphasized) { words = "<i>\(words)</i>" }
            if style.contains(.stronglyEmphasized) { words = "<b>\(words)</b>" }
            return words
        }.joined()
    }

    public static func safe(_ text: some StringProtocol) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Notes in Markdown in the look of Baruch's own.
struct NotesMarkdownView: View {
    let notes: NotesMarkdown

    init(_ text: String) { notes = NotesMarkdown(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(notes.blocks.enumerated()), id: \.offset) { index, block in
                row(block, isFirst: index == 0).directed(by: block.words)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .environment(\.blockLanguage, CallTextDirection.language(of: notes.blocks.map(\.words)))
    }

    @ViewBuilder private func row(_ block: NotesMarkdown.Block, isFirst: Bool) -> some View {
        switch block {
        case .heading(let text):
            Text(NotesMarkdown.inline(text)).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
                .padding(.top, isFirst ? 0 : 12).accessibilityAddTraits(.isHeader)
        case .point(let text, let depth): item("•", text, depth)
        case .step(let text, let number, let depth): item("\(number).", text, depth)
        case .paragraph(let text): words(NotesMarkdown.inline(text)).padding(.bottom, 3)
        case .code(let text): Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
        case .row(let cells, let isHeader):
            // ponytail: a table's cells after each other, not in columns: rare in notes.
            words(NotesMarkdown.inline(cells.joined(separator: " · "))).fontWeight(isHeader ? .semibold : .regular)
        }
    }

    private func item(_ mark: String, _ text: String, _ depth: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: mark).foregroundStyle(Theme.brandText).accessibilityHidden(mark == "•")
            words(NotesMarkdown.inline(text))
        }
        .padding(.leading, CGFloat(min(depth, 4)) * 16)
    }

    private func words(_ text: AttributedString) -> some View {
        Text(text).lineSpacing(2.5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}
