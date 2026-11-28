// Compile with Monitor.swift. Cover the hand-off from full discovery to file events.
import Foundation

let fm = FileManager.default
let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temp) }
let monitor = SessionMonitor(root: temp)
let a = temp.appendingPathComponent("rollout-a.jsonl").standardizedFileURL
let b = temp.appendingPathComponent("rollout-b.jsonl").standardizedFileURL
let meta = Data("{\"type\":\"session_meta\",\"payload\":{\"originator\":\"Codex Desktop\"}}\n".utf8)
func record(_ kind: String) -> Data {
    let date = ISO8601DateFormatter()
    date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return Data("{\"timestamp\":\"\(date.string(from: Date()))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"\(kind)\",\"turn_id\":\"a-b\"}}\n".utf8)
}
func append(_ bytes: Data, to file: URL) throws {
    let h = try FileHandle(forWritingTo: file)
    defer { try? h.close() }
    try h.seekToEnd()
    try h.write(contentsOf: bytes)
}
func expect(_ count: Int, _ changed: Set<URL>? = nil, _ end: TurnKind? = nil, began: Bool = false) {
    let state = monitor.poll(host: .distantPast, changed: changed)
    precondition(state.count == count && state.ending == end && state.began == began)
}
try (meta + record("task_started")).write(to: a)
expect(1)
try (meta + record("task_started")).write(to: b)
expect(2, [b])
try append(record("task_complete"), to: a)
expect(1, [a])
let abort = record("turn_aborted")
try append(abort.dropLast(), to: b)
expect(1, [b])
try append(Data([10]), to: b)
expect(0, [b], .aborted)
try append(record("task_started"), to: b)
expect(1, [b], began: true)
try fm.removeItem(at: b)
expect(0, [b])
print("Passed incremental monitoring and reconciliation.")

func emit(_ category: String, _ fields: String) throws {
    let date = ISO8601DateFormatter()
    date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let data = Data("{\"timestamp\":\"\(date.string(from: Date()))\",\"type\":\"\(category)\",\"payload\":{\(fields)}}\n".utf8)
    try append(data, to: a)
}
func phase(_ clip: String) {
    let state = monitor.poll(host: .distantPast, changed: [a])
    precondition(state.clip == clip, "Expected \(clip), got \(state.clip)")
    precondition(SessionMonitor(root: temp).poll(host: .distantPast).clip == clip, "Cold-start state mismatch")
}
try append(record("task_started"), to: a)
phase("typing")
try emit("response_item", #""type":"function_call","name":"request_user_input","call_id":"q1""#)
phase("thinking-wait")
try emit("response_item", #""type":"function_call_output","call_id":"unrelated","output":"done""#)
phase("thinking-wait")
try emit("response_item", #""type":"function_call","name":"request_user_input","call_id":"second-question""#)
try emit("retained_context", #""type":"verified_answer","call_id":"q1""#)
phase("thinking-wait")
try emit("response_item", #""type":"function_call_output","call_id":"second-question","output":"answer""#)
try emit("response_item", #""type":"function_call_output","call_id":"q1","output":"answer""#)
phase("typing")
try emit("response_item", #""type":"function_call","name":"request_user_input_async","call_id":"q2""#)
try emit("response_item", #""type":"function_call_output","call_id":"q2","output":"ack""#)
try emit("event_msg", #""type":"item_completed","item":{"type":"CommandExecution"}"#)
phase("thinking-wait")
try emit("event_msg", #""type":"item_completed","item":{"type":"UserMessage"}"#)
phase("typing")
// Normal response items may put the call ID after the serialized arguments.
let longArgument = String(repeating: #"x\"y\\z"#, count: 65000)
try emit("response_item", #""type":"function_call","name":"exec","arguments":""# + longArgument + #"","call_id":"first""#)
phase("typing")
try emit("response_item", #""type":"custom_tool_call","call_id":"second","name":"exec","input":"ls""#)
phase("typing")
try emit("event_msg", #""type":"item_completed","item":{"type":"CommandExecution","id":"exec-other"}"#)
phase("typing")
try emit("response_item", #""type":"function_call_output","call_id":"first","output":"done""#)
phase("typing")
try emit("response_item", #""type":"function_call_output","call_id":"first","output":"duplicate""#)
phase("typing")
try emit("response_item", #""type":"function_call","name":"exec","call_id":"late-id""#)
try emit("response_item", #""type":"function_call_output","output":""# + String(repeating: "y", count: 90000) + #"","call_id":"late-id""#)
phase("typing")
try emit("response_item", #""type":"custom_tool_call_output","call_id":"second","output":""# + String(repeating: "x", count: 75000) + #"""#)
phase("typing")
try emit("response_item", #""type":"custom_tool_call","call_id":"third","name":"exec""#)
phase("typing")
try emit("event_msg", #""type":"entered_review_mode""#)
phase("typing")
try emit("response_item", #""type":"custom_tool_call_output","call_id":"third","output":"ok""#)
phase("typing")
try emit("event_msg", #""type":"exited_review_mode""#)
phase("typing")
try append(record("task_complete"), to: a)
phase("idle")
print("Passed waiting, reply, review, long records and cold recovery.")
try append(record("task_started"), to: a)
try emit("response_item", #""type":"function_call","name":"request_user_input","call_id":"priority""#)
try (meta + record("task_started")).write(to: b)
try append(Data(#"{"timestamp":"2026-01-01T00:00:00.000Z","type":"event_msg","payload":{"type":"entered_review_mode"}}"#.utf8) + Data([10]), to: b)
let parallel = monitor.poll(host: .distantPast, changed: [a,b])
precondition(parallel.count == 2 && parallel.clip == "thinking-wait")
try append(record("task_complete"), to: a)
precondition(monitor.poll(host: .distantPast, changed: [a]).clip == "typing")
print("Passed concurrent waiting and review priority.")

try emit("response_item", #""type":"function_call","call_id":"orphan","name":"exec""#)
try append(record("task_started"), to: a)
phase("typing") // The other session is still in explicit review.
try emit("response_item", #""type":"function_call","call_id":"fresh","name":"exec""#)
phase("typing")
try emit("response_item", #""type":"function_call","call_id":"ask","name":"request_user_input""#)
phase("thinking-wait")
try append(record("turn_aborted"), to: a)
phase("typing")
try append(record("task_complete"), to: b)
expect(0, [b], .completed)
try append(record("task_started"), to: a)
phase("typing")
print("Passed tool ID matching, parallel operations, abort cleanup and restart replay.")
