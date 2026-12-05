import Foundation

/// Last thing the agent said (or the tool it is about to run), read from the tail of
/// its transcript. Cached by file size, so an unchanged file costs one stat.
final class PreviewReader {
    private var cache: [String: (size: UInt64, text: String?, loop: LoopInfo?)] = [:]
    private let tailBytes: UInt64 = 256 * 1024

    enum Format { case claude, codex }

    func preview(path: String, format: Format) -> String? {
        // One stat when nothing changed (attributesOfItem also read every extended attribute).
        guard let size = FastFile.size(path) else { return nil }
        if let c = cache[path], c.size == size { return c.text }

        var text: String?
        var loop: LoopInfo?
        if let data = FastFile.read(path, from: size > tailBytes ? size - tailBytes : 0) {
            text = lastMessage(in: data, format)
            if format == .claude {
                switch Self.loopState(in: data) {
                case let .looping(info): loop = info
                case .stopped: loop = nil
                // Nothing in this tail: a long turn may have pushed the schedule out of it.
                case .unknown: loop = cache[path]?.loop.flatMap { $0.isLive() ? $0 : nil }
                }
            }
        }
        cache[path] = (size, text, loop)
        return text
    }

    /// The loop state found by the last `preview(path:)` of this file.
    func loop(path: String) -> LoopInfo? { cache[path]?.loop }

    enum LoopState: Equatable { case looping(LoopInfo), stopped, unknown }

    private static let wakeMark = Data(#""name":"ScheduleWakeup""#.utf8)
    private static let cronMark = Data(#""name":"Cron"#.utf8)

    /// The newest scheduling call decides: ScheduleWakeup (with a delay) or CronCreate means
    /// looping; ScheduleWakeup with `stop` or CronDelete means it ended.
    static func loopState(in data: Data) -> LoopState {
        guard data.range(of: wakeMark) != nil || data.range(of: cronMark) != nil else { return .unknown }
        for line in data.split(separator: 0x0A).reversed() {
            guard line.count < 1_500_000,
                  line.range(of: wakeMark) != nil || line.range(of: cronMark) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  obj["type"] as? String == "assistant", obj["isSidechain"] as? Bool != true,
                  let msg = obj["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { continue }
            let at = (obj["timestamp"] as? String).flatMap(parseDate) ?? Date()
            for block in content.reversed() where block["type"] as? String == "tool_use" {
                let input = block["input"] as? [String: Any] ?? [:]
                switch block["name"] as? String {
                case "ScheduleWakeup":
                    if input["stop"] as? Bool == true { return .stopped }
                    guard let delay = (input["delaySeconds"] as? NSNumber)?.doubleValue else { continue }
                    return .looping(LoopInfo(nextAt: at.addingTimeInterval(delay), since: at,
                                             reason: (input["reason"] as? String).map(clean)))
                case "CronCreate":
                    return .looping(LoopInfo(nextAt: nil, since: at, reason: (input["prompt"] as? String).map(clean)))
                case "CronDelete":
                    return .stopped
                default: continue
                }
            }
        }
        return .unknown
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// Walks the lines from the last one back and stops at the first that has a message.
    /// (Splitting the whole tail into lines first cost more than the parsing.)
    private func lastMessage(in data: Data, _ format: Format) -> String? {
        let mark = format == .claude ? Self.claudeMark : Self.codexMark
        return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> String? in
            var end = buf.count                       // one past the current line's last byte
            while end > 0 {
                var start = end
                while start > 0 && buf[start - 1] != 0x0A { start -= 1 }
                // Look for the marker in place; only a candidate line is copied and parsed.
                if start < end, end - start < 1_500_000,
                   mark.withUnsafeBytes({ m in memmem(buf.baseAddress! + start, end - start, m.baseAddress!, m.count) }) != nil,
                   let t = extract(Data(buf[start..<end]), format) { return t }
                end = start - 1                       // skip the newline before this line
            }
            return nil
        }
    }

    /// The whole last thing the agent *said* (tool calls skipped), as it wrote it. Read on
    /// demand for the answer widget, not on the poll.
    static func fullAnswer(path: String, format: Format, limit: Int = 16000) -> String? {
        guard let size = FastFile.size(path),
              let data = FastFile.read(path, from: size > 4_194_304 ? size - 4_194_304 : 0) else { return nil }
        let mark = format == .claude ? claudeMark : codexMark
        for line in data.split(separator: 0x0A).reversed() {
            guard line.count < 1_500_000, line.range(of: mark) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let content: [[String: Any]]
            switch format {
            case .claude:
                guard obj["isSidechain"] as? Bool != true, let msg = obj["message"] as? [String: Any],
                      let c = msg["content"] as? [[String: Any]] else { continue }
                content = c
            case .codex:
                guard let p = obj["payload"] as? [String: Any], p["type"] as? String == "message",
                      let c = p["content"] as? [[String: Any]] else { continue }
                content = c
            }
            let text = content.compactMap { b -> String? in
                guard let t = b["type"] as? String, t == "text" || t == "output_text" else { return nil }
                return b["text"] as? String
            }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text.count > limit ? String(text.prefix(limit)) + " …" : text }
        }
        return nil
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
