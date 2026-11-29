import Foundation

/// Last thing the agent said (or the tool it is about to run), read from the tail of
/// its transcript. Cached by file size, so an unchanged file costs one stat.
final class PreviewReader {
    private var cache: [String: (size: UInt64, text: String?)] = [:]
    private let tailBytes: UInt64 = 256 * 1024

    enum Format { case claude, codex }

    func preview(path: String, format: Format) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return nil }
        if let c = cache[path], c.size == size { return c.text }

        var text: String?
        if let fh = FileHandle(forReadingAtPath: path) {
            defer { try? fh.close() }
            try? fh.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
            if let data = try? fh.readToEnd() {
                let lines = data.split(separator: 0x0A)
                for line in lines.reversed() {
                    if let t = extract(Data(line), format) { text = t; break }
                }
            }
        }
        cache[path] = (size, text)
        return text
    }

    private static let claudeMark = Data(#""type":"assistant""#.utf8)
    private static let codexMark = Data(#""role":"assistant""#.utf8)

    private func extract(_ line: Data, _ format: Format) -> String? {
        guard line.count < 1_500_000,
              line.range(of: format == .claude ? Self.claudeMark : Self.codexMark) != nil,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        else { return nil }

        let content: [[String: Any]]
        switch format {
        case .claude:
            guard obj["isSidechain"] as? Bool != true,
                  let msg = obj["message"] as? [String: Any],
                  let c = msg["content"] as? [[String: Any]] else { return nil }
            content = c
        case .codex:
            guard let p = obj["payload"] as? [String: Any], p["type"] as? String == "message",
                  let c = p["content"] as? [[String: Any]] else { return nil }
            content = c
        }
        // Prefer the last block: a tool call reads "Bash · npm test", text reads as itself.
        for block in content.reversed() {
            switch block["type"] as? String {
            case "text", "output_text":
                if let t = block["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return Self.clean(t)
                }
            case "tool_use":
                let name = block["name"] as? String ?? "tool"
                return "\(name) · \(Self.summary(of: block["input"] as? [String: Any] ?? [:]))"
            default: continue
            }
        }
        return nil
    }

    static func summary(of input: [String: Any]) -> String {
        for key in ["command", "description", "file_path", "path", "url", "pattern", "query", "prompt"] {
            if let v = input[key] as? String, !v.isEmpty {
                return clean(key == "file_path" || key == "path" ? (v as NSString).lastPathComponent : v)
            }
        }
        return ""
    }

    static func clean(_ s: String) -> String {
        let flat = s
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression) // [text](url) -> text
            .replacingOccurrences(of: #"(?m)^\s*#+\s*"#, with: "", options: .regularExpression)            // headings
            .replacingOccurrences(of: #"[`*]+"#, with: "", options: .regularExpression)                     // code / bold marks
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return String(flat.prefix(160))
    }
}
