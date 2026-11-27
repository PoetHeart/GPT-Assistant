import Foundation

enum TurnKind: String {
    case ask, askAsync, answer, userMessage, work, result, enterReview, exitReview
    case started = "task_started", completed = "task_complete", aborted = "turn_aborted"
}

struct TurnEvent {
    let kind: TurnKind
    let id: String
    let time: Date
}

private let dateParser: ISO8601DateFormatter = {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return parser
}()

// Read the structured envelope only. A large message or tool result is never a status signal.
private let envelope = try! NSRegularExpression(pattern: #"^\{"timestamp":"([^"]+)",(?:"ordinal":\d+,)?"type":"event_msg","payload":\{"type":"(task_started|task_complete|turn_aborted)""#)
private let identifier = try! NSRegularExpression(pattern: #","turn_id":"([0-9a-zA-Z-]+)""#)

private let recordLimit = 32768

// Some encoders put call_id after a long arguments, input or output string.
// When the ID is still missing at the cap, skip that string and retain its suffix.
private struct RecordBuffer {
    var bytes = Data()
    private var skippedBody = false
    private var inBody = false
    private var escaped = false

    mutating func append(_ chunk: Data.SubSequence) {
        if inBody { appendAfterBody(chunk); return }
        let available = recordLimit - bytes.count
        bytes.append(chunk.prefix(available))
        guard chunk.count > available, !skippedBody else { return }
        skippedBody = true
        let header = String(decoding: bytes.prefix(256), as: UTF8.self)
        guard header.contains(#""type":"response_item""#), header.contains("_call"),
              let marker = [#","arguments":""#, #","input":""#, #","output":""#]
                .compactMap({ bytes.range(of: Data($0.utf8)) }).min(by: { $0.lowerBound < $1.lowerBound }),
              bytes[..<marker.lowerBound].range(of: Data(#","call_id":""#.utf8)) == nil else { return }
        let body = bytes[marker.upperBound...]
        bytes.removeSubrange(marker.upperBound...)
        inBody = true
        appendAfterBody(body)
        appendAfterBody(chunk.dropFirst(available))
    }

    private mutating func appendAfterBody(_ chunk: Data.SubSequence) {
        var suffix = chunk[...]
        if inBody {
            for i in chunk.indices {
                let byte = chunk[i]
                if !escaped && byte == 34 {
                    inBody = false
                    suffix = chunk[i...]
                    break
                }
                escaped = !escaped && byte == 92
            }
        }
        if !inBody { bytes.append(suffix.prefix(recordLimit - bytes.count)) }
    }
}

private func decodeEvent(_ bytes: Data) -> TurnEvent? {
    guard bytes.starts(with: "{\"timestamp\":".utf8) else { return nil }
    let head = String(decoding: bytes.prefix(256), as: UTF8.self)
    if head.contains(#""type":"event_msg""#) && (head.contains("task_started") || head.contains("task_complete") || head.contains("turn_aborted")) {
        let text = String(decoding: bytes.prefix(3072), as: UTF8.self) as NSString
        let range = NSRange(location: 0, length: text.length)
        if let match = envelope.firstMatch(in: text as String, range: range),
           let kind = TurnKind(rawValue: text.substring(with: match.range(at: 2))),
           let time = dateParser.date(from: text.substring(with: match.range(at: 1))),
           let id = identifier.firstMatch(in: text as String, range: range) {
            return TurnEvent(kind: kind, id: text.substring(with: id.range(at: 1)), time: time)
        }
    }
    // Unrelated records (including token counts and reasoning text) have no effect.
    let tags = ["function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output", "item_completed", "verified_answer", "entered_review_mode", "exited_review_mode", "user_message"]
    guard tags.contains(where: { head.contains(#""type":""# + $0 + #"""#) }) else { return nil }
    // Large tool results may contain images. Their envelope identifies the delivery
    // even when we keep only the bounded prefix of a multi-megabyte record.
    var json = bytes
    if bytes.count == recordLimit {
        // The identifying fields precede the large output/input or trailing metadata.
        // Finish just the envelope, keeping quoted tool content out of state detection.
        let fields = [#","output":"#, #","input":"#, #","internal_chat_message_metadata_passthrough":"#]
        if let cut = fields.compactMap({ bytes.range(of: Data($0.utf8))?.lowerBound }).first(where: {
            bytes[..<$0].range(of: Data(#","call_id":""#.utf8)) != nil
        }) {
            json = bytes.prefix(upTo: cut) + Data("}}".utf8)
        }
    }
    guard let record = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
          let q = record["payload"] as? [String: Any],
          let type = q["type"] as? String,
          let stamp = record["timestamp"] as? String,
          let time = dateParser.date(from: stamp) else { return nil }
    var id = q["call_id"] as? String ?? ""
    let kind: TurnKind
    switch (record["type"] as? String, type) {
    case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
        switch q["name"] as? String {
        case "request_user_input": kind = .ask
        case "request_user_input_async": kind = .askAsync
        default: kind = .work
        }
    case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"): kind = .result
    case ("retained_context", "verified_answer"): kind = .answer
    case ("event_msg", "user_message"): kind = .userMessage
    case ("event_msg", "entered_review_mode"): kind = .enterReview
    case ("event_msg", "exited_review_mode"): kind = .exitReview
    case ("event_msg", "item_completed"):
        guard let item = q["item"] as? [String: Any] else { return nil }
        switch item["type"] as? String {
        case "UserMessage": kind = .userMessage
        case "CommandExecution", "McpToolCall": kind = .result
        case "AgentMessage" where item["delivery"] as? String == "async" && item["questions"] != nil:
            kind = .askAsync
            id = item["id"] as? String ?? id
        default: return nil
        }
    default: return nil
    }
    return TurnEvent(kind: kind, id: id, time: time)
}

private struct Cursor {
    var offset: UInt64 = 0
    var partial = RecordBuffer()
    var desktop: Bool?
    var active: String?
    var workingCalls = Set<String>()
    var questions = Set<String>()
    var asyncQuestions = Set<String>()
    var answerOutput: String?
    var reviewUntil: Date?
    var reviewMode = false

    var inode: UInt64 = 0
    var modified = Date.distantPast
}

struct Activity {
    var clip = "idle"
    var count = 0
    var began = false
    var ending: TurnKind?
    var reviewDeadline: Date?
    var status = "等待 Codex"
}

final class SessionMonitor {
    private let root: URL
    private var files = [URL: Cursor]()
    private var previous: Date?
    private var hostLaunch: Date?
    private let manager = FileManager.default

    var filesToWatch: Set<URL> {
        let active = files.compactMap { $0.value.active == nil ? nil : $0.key }
        let recent = files.filter { $0.value.desktop == true && $0.value.active == nil }
            .sorted { $0.value.modified > $1.value.modified }.prefix(16).map(\.key)
        return Set(active).union(recent)
    }

    init(root: URL) { self.root = root }

    // Read backwards on attachment. A resumed chat can have a multi-gigabyte history.
    private func latestTurnOffset(_ handle: FileHandle, end: UInt64) throws -> UInt64 {
        var pos = end
        var suffix = Data()
        var trailing = true
        while pos > 0 {
            let count = Int(min(pos, 65536))
            pos -= UInt64(count)
            try handle.seek(toOffset: pos)
            guard let chunk = try handle.read(upToCount: count), chunk.count == count else { break }
            let parts = chunk.split(separator: 10, omittingEmptySubsequences: false)
            for i in parts.indices.reversed() {
                var line = Data(parts[i].prefix(3072))
                if i == parts.count - 1 { line.append(suffix.prefix(3072 - line.count)) }
                if i == 0 && pos > 0 { suffix = line; break }
                if trailing { trailing = false; continue }
                if line.prefix(256).range(of: Data(#""type":"event_msg""#.utf8)) != nil,
                   let event = decodeEvent(line), [.started, .completed, .aborted].contains(event.kind) {
                    return pos + UInt64(parts[i].startIndex - chunk.startIndex)
                }
            }
        }
        return 0
    }

    private func desktopSource(_ handle: FileHandle) throws -> Bool? {
        try handle.seek(toOffset: 0)
        var first = Data()
        while first.count < 8 * 1024 * 1024, let chunk = try handle.read(upToCount: 32768), !chunk.isEmpty {
            if let end = chunk.firstIndex(of: 10) {
                first.append(chunk[..<end])
                guard let record = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
                      let meta = record["payload"] as? [String: Any] else { return false }
                return record["type"] as? String == "session_meta" && meta["originator"] as? String == "Codex Desktop"
            }
            first.append(chunk)
        }
        return nil
    }

    private func advance(_ handle: FileHandle, end: UInt64, cursor: inout Cursor, apply: (TurnEvent, inout Cursor) -> Void) throws {
        try handle.seek(toOffset: cursor.offset)
        while cursor.offset < end {
            let length = Int(min(end - cursor.offset, 262144))
            guard let chunk = try handle.read(upToCount: length), !chunk.isEmpty else { break }
            for (index, part) in chunk.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
                if index != 0 {
                    if let event = decodeEvent(cursor.partial.bytes) { apply(event, &cursor) }
                    cursor.partial = RecordBuffer()
                }
                cursor.partial.append(part)
            }
            cursor.offset += UInt64(chunk.count)
        }
    }

    func poll(host: Date?, now: Date = Date(), changed: Set<URL>? = nil) -> Activity {
        if host != hostLaunch { files.removeAll(); previous = nil; hostLaunch = host }
        guard let launch = host else { return Activity(status: "Codex 已退出 · 桌宠待机") }
        let wasWorking = files.values.contains { $0.active != nil }
        let cutoff = previous
        previous = now
        var latest: TurnEvent?
        var readError = false
        var seen = Set<URL>()
        var candidateURL = root
        func apply(_ event: TurnEvent, _ cursor: inout Cursor) {
            guard event.time >= launch else { return }
            if event.kind == .started {
                cursor.active = event.id
                cursor.workingCalls.removeAll()
                cursor.questions.removeAll()
                cursor.asyncQuestions.removeAll()
                cursor.answerOutput = nil
                cursor.reviewUntil = nil
                cursor.reviewMode = false
                return
            }
            switch event.kind {
            case .completed, .aborted: break
            default:
                guard cursor.active != nil else { return }
                switch event.kind {
                case .ask: cursor.questions.insert(event.id)
                case .askAsync: cursor.asyncQuestions.insert(event.id)
                case .answer:
                    // The matching synchronous function output follows the verified answer.
                    cursor.asyncQuestions.remove(event.id)
                    cursor.questions.remove(event.id)
                    cursor.answerOutput = event.id
                    cursor.reviewUntil = nil
                case .userMessage:
                    cursor.asyncQuestions.removeAll()
                    cursor.reviewUntil = nil
                case .result:
                    // An asynchronous question's immediate acknowledgement leaves it pending.
                    cursor.workingCalls.remove(event.id)
                    let answered = cursor.questions.remove(event.id) != nil || cursor.answerOutput == event.id
                    cursor.reviewUntil = answered || cursor.asyncQuestions.contains(event.id) ? nil : event.time.addingTimeInterval(1.5)
                    if cursor.answerOutput == event.id { cursor.answerOutput = nil }
                case .work:
                    if !event.id.isEmpty { cursor.workingCalls.insert(event.id) }
                    cursor.reviewUntil = nil
                case .enterReview: cursor.reviewMode = true
                case .exitReview: cursor.reviewMode = false; cursor.reviewUntil = nil
                default: break
                }
                return
            }
            if let current = cursor.active, current != event.id { return }
            cursor.active = nil
            if let cutoff, event.time >= cutoff || files[candidateURL]?.active == event.id,
               latest == nil || event.time > latest!.time { latest = event }
        }
        let candidates: [URL]
        if let changed {
            candidates = Array(changed)
        } else {
            // Full reconciliation is reserved for attachment and filesystem recovery.
            guard manager.isReadableFile(atPath: root.path),
                  let walker = manager.enumerator(at: root, includingPropertiesForKeys: [], options: [.skipsHiddenFiles], errorHandler: { _, _ in readError = true; return true }) else {
                files.removeAll()
                return Activity(status: "未能读取 Codex 会话 · 桌宠待机")
            }
            candidates = walker.compactMap { ($0 as? URL)?.standardizedFileURL }
        }
        for url in candidates where url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-") {
            candidateURL = url
            do {
                // File events can reuse a URL whose cached size predates the last write.
                let attributes = try manager.attributesOfItem(atPath: url.path)
                guard let modified = attributes[.modificationDate] as? Date, modified >= launch,
                      let size = attributes[.size] as? NSNumber else { continue }
                seen.insert(url)
                let end = size.uint64Value
                var cursor = files[url] ?? Cursor()
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                if cursor.inode != inode || end < cursor.offset { cursor = Cursor(); cursor.inode = inode }
                if cursor.desktop == false || (cursor.desktop == true && cursor.offset == end) { continue }
                cursor.modified = modified
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                if cursor.desktop == nil {
                    cursor.desktop = try desktopSource(handle)
                    if cursor.desktop == true {
                        cursor.offset = try latestTurnOffset(handle, end: end)
                    }
                }
                if cursor.desktop == true {
                    try advance(handle, end: end, cursor: &cursor, apply: apply)
                }
                files[url] = cursor
            } catch { files.removeValue(forKey: url); if manager.fileExists(atPath: url.path) { readError = true } }
        }
        if let changed {
            for missing in changed.subtracting(seen) { files.removeValue(forKey: missing) }
        } else {
            files = files.filter { seen.contains($0.key) }
        }
        var activity = currentActivity(at: now)
        activity.began = cutoff != nil && !wasWorking && activity.count > 0
        if activity.count == 0 {
            activity.ending = latest?.kind
            if readError { activity.status = "部分会话暂不可读" }
        }
        return activity
    }

    // A transient result expires even when Codex is thinking and emits no file events.
    func currentActivity(at now: Date = Date()) -> Activity {
        let active = files.values.filter { $0.active != nil }
        guard !active.isEmpty else { return Activity(status: "Codex 已连接 · 待机") }
        let count = active.count
        if active.contains(where: { !$0.questions.isEmpty || !$0.asyncQuestions.isEmpty }) {
            return Activity(clip: "thinking-wait", count: count, status: "Codex 等你回复 · \(count) 个任务")
        }
        if active.contains(where: { !$0.workingCalls.isEmpty }) {
            return Activity(clip: "typing", count: count, status: "Codex 执行操作 · \(count) 个任务")
        }
        if active.contains(where: { $0.reviewMode }) {
            return Activity(clip: "thinking-review", count: count, status: "Codex 检查结果 · \(count) 个任务")
        }
        if let deadline = active.compactMap(\.reviewUntil).max(), deadline > now {
            return Activity(clip: "thinking-review", count: count, reviewDeadline: deadline, status: "Codex 检查结果 · \(count) 个任务")
        }
        return Activity(clip: "thinking", count: count, status: "Codex 思考中 · \(count) 个任务")
    }
}
