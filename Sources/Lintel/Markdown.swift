import SwiftUI

/// A small Markdown viewer for an agent's answer: headings, lists, tables, code blocks,
/// quotes and rules, with bold / italic / code inline. No dependencies. Links are drawn
/// as plain words: the text comes from an agent (possibly from a page it read), so
/// nothing in it may be clickable here.
struct MarkdownView: View {
    let blocks: [Block]

    init(_ text: String) { blocks = Self.parse(text) }

    enum Block: Hashable {
        case heading(Int, String)
        case paragraph(String)
        case list([Item])
        case code(String)
        case table([[String]])
        case quote(String)
        case rule
    }
    struct Item: Hashable { let indent: Int; let marker: String; let text: String }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in view(b) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ b: Block) -> some View {
        switch b {
        case let .heading(level, t):
            Text(Self.inline(t))
                .font(.system(size: level <= 1 ? 14 : level == 2 ? 13 : 12, weight: .semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        case let .paragraph(t):
            prose(t)
        case let .list(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(it.marker)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.4))
                        prose(it.text)
                    }
                    .padding(.leading, CGFloat(it.indent) * 12)
                }
            }
        case let .code(t):
            Text(t)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
        case let .table(rows):
            table(rows)
        case let .quote(t):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1, style: .continuous).fill(Color.white.opacity(0.25)).frame(width: 2)
                prose(t).opacity(0.8)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
        }
    }

    private func prose(_ t: String) -> some View {
        Text(Self.inline(t))
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.84))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func table(_ rows: [[String]]) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { c in
                        Text(Self.inline(c < row.count ? row[c] : ""))
                            .font(.system(size: 10.5, weight: r == 0 ? .semibold : .regular))
                            .foregroundStyle(.white.opacity(r == 0 ? 0.95 : 0.8))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                if r == 0 && rows.count > 1 {
                    Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1).gridCellColumns(max(columns, 1))
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 1))
    }

    /// Bold, italics, strikethrough and code; links lose their target and stay as words.
    static func inline(_ s: String) -> AttributedString {
        guard var out = try? AttributedString(markdown: s,
                                              options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(s) }
        for run in out.runs where run.link != nil { out[run.range].link = nil }
        return out
    }

    // MARK: Parsing

    static func parse(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [Block] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] }
        }
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                let fence = String(line.prefix(3))
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i]); i += 1
                }
                i += 1                                   // the closing fence (or the end)
                out.append(.code(body.joined(separator: "\n")))
                continue
            }
            if line.isEmpty { flush(); i += 1; continue }

            if let m = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let level = line[m].filter { $0 == "#" }.count
                out.append(.heading(level, String(line[m.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
                i += 1; continue
            }
            if line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil {
                flush(); out.append(.rule); i += 1; continue
            }
            if line.hasPrefix("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                flush()
                var rows: [[String]] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    if !isSeparator(lines[i]) { rows.append(cells(lines[i])) }
                    i += 1
                }
                out.append(.table(rows))
                continue
            }
            if line.hasPrefix(">") {
                flush()
                var body: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    body.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                out.append(.quote(body.joined(separator: " ")))
                continue
            }
            if item(raw) != nil {
                flush()
                var items: [Item] = []
                while i < lines.count {
                    if let it = item(lines[i]) { items.append(it); i += 1; continue }
                    // An indented line that starts nothing new continues the item above.
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty, lines[i].hasPrefix("  "), let last = items.popLast(),
                       !t.hasPrefix("```"), !t.hasPrefix("|") {
                        items.append(Item(indent: last.indent, marker: last.marker, text: last.text + " " + t))
                        i += 1; continue
                    }
                    break
                }
                out.append(.list(items))
                continue
            }
            para.append(line)
            i += 1
        }
        flush()
        return out
    }

    private static func item(_ raw: String) -> Item? {
        guard let m = raw.range(of: #"^\s*([-*+•]|\d{1,3}[.)])\s+"#, options: .regularExpression) else { return nil }
        let lead = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let marker = raw[m].trimmingCharacters(in: .whitespaces)
        var text = String(raw[m.upperBound...])
        var shown = marker.first?.isNumber == true ? marker.replacingOccurrences(of: ")", with: ".") : "•"
        // Task lists: "- [ ] text" / "- [x] text".
        if text.hasPrefix("[ ] ") { shown = "☐"; text.removeFirst(4) }
        else if text.lowercased().hasPrefix("[x] ") { shown = "☑"; text.removeFirst(4) }
        return Item(indent: min(lead / 2, 3), marker: shown, text: text)
    }

    private static func isSeparator(_ raw: String) -> Bool {
        let c = cells(raw)
        return !c.isEmpty && c.allSatisfy { $0.range(of: #"^:?-{1,}:?$"#, options: .regularExpression) != nil }
    }

    private static func cells(_ raw: String) -> [String] {
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        return t.replacingOccurrences(of: "\\|", with: "\u{1}")
            .components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }
}
