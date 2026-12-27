import Foundation
func event(_ s: String, _ e: String, _ status: String, _ turn: String = "t1", agent: String = "") -> [String: Any] {
    ["session_id":s, "event":e, "status":status, "turn_id":turn, "agent_id":agent, "token":UUID().uuidString]
}
let f = FamilyStore()
f.ingest(event("test-a","UserPromptSubmit","thinking"))
f.ingest(event("test-b","UserPromptSubmit","thinking"))
f.ingest(event("test-b","PostToolUse","working"))
assert(f.nodes["test-a"]!.status == "thinking" && f.nodes["test-b"]!.status == "working")
assert(f.selectedID == "test-a")
for i in 1...3 { f.ingest(event("test-a","SubagentStart","working",agent:"child-\(i)")) }
assert(f.children("test-a").count == 3 && f.children("test-b").isEmpty)
f.ingest(event("test-a","SubagentStop","success",agent:"child-1"), now: Date().addingTimeInterval(-1))
assert(f.children("test-a").count == 3 && f.nodes["test-a"]!.active)
f.ingest(event("test-a","SubagentStop","success",agent:"child-2"), now: Date().addingTimeInterval(-4))
assert(f.children("test-a").map{$0.id} == ["child-1","child-3"])
f.ingest(event("test-a","Interrupt","interrupted"))
f.ingest(event("test-a","PostToolUse","working"));assert(f.nodes["test-a"]!.status == "interrupted")
f.ingest(event("test-a","UserPromptSubmit","thinking","t2"))
f.ingest(event("test-a","Stop","success","t1"));assert(f.nodes["test-a"]!.status == "thinking")
f.ingest(event("test-a","PreCompact","compacting","t2"))
f.ingest(event("test-a","PostToolUse","working","t2"));assert(f.nodes["test-a"]!.status == "compacting")
f.ingest(event("test-a","PostCompact","success","t2"));assert(f.nodes["test-a"]!.status == "success")
f.ingest(event("test-b","PermissionRequest","permission"));assert(f.nodes["test-a"]!.status == "success")
f.ingest(event("test-a","PreCompact","compacting","manual-compact"))
assert(f.nodes["test-a"]!.status == "compacting")
f.ingest(event("test-a","PostCompact","success","manual-compact"))
assert(f.nodes["test-a"]!.status == "success")
print("family_store_tests=passed: isolation, selection, 3 slots, celebration retention, removal, late tool, stale turn, compaction, permission ownership")
// Parent interruption pauses its children; verified resume releases the parent.
f.ingest(event("test-a","Interrupt","interrupted","manual-compact"))
assert(f.childIsPaused(f.nodes["child-3"]!))
f.ingest(event("test-a","ResumeDetected","working","resumed-turn"))
assert(f.nodes["test-a"]!.status == "working")
assert(!f.childIsPaused(f.nodes["child-3"]!))
f.ingest(event("test-a","PostToolUse","working","manual-compact"))
assert(f.nodes["test-a"]!.turn == "resumed-turn")
f.ingest(event("test-a","Stop","success","resumed-turn"))
assert(f.nodes["test-a"]!.unread && f.roots.contains { $0.id == "test-a" })
let readFixture: [String:Any] = ["electron-thread-read-state-v1":["version":1,"unreadByIdentity":["account":["local:host":["test-a"]]]]]
assert(codexUnreadIDs(from:readFixture) == ["test-a"])
assert(codexUnreadIDs(from:[:]) == nil)
let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".jsonl")
let stamp = ISO8601DateFormatter().string(from:Date())
try (String(repeating:"中文测试",count:40000)+"\n"+"{\"type\":\"event_msg\",\"timestamp\":\"\(stamp)\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"resume-proof\"}}\n").write(to:file,atomically:true,encoding:.utf8)
assert(latestLifecycle(at:file.path)?.turn == "resume-proof")
try FileManager.default.removeItem(at:file)
print("pause, verified resume, stale events, unread lifecycle and partial UTF-8 log tests passed")
let selection = FamilyStore()
selection.selectedID = "finished-old-thread"
selection.ingest(event("first","UserPromptSubmit","thinking"));selection.reconcileSelection()
assert(selection.selectedID == "first")
selection.ingest(event("second","UserPromptSubmit","thinking"));selection.reconcileSelection()
assert(selection.selectedID == "second")
selection.select("first")
selection.ingest(event("second","PostToolUse","working"));selection.reconcileSelection()
assert(selection.selectedID == "first")
selection.ingest(event("first","Stop","success"));selection.reconcileSelection()
assert(selection.selectedID == "second")
selection.ingest(event("second","Stop","success"),now:Date().addingTimeInterval(-5));selection.reconcileSelection()
assert(selection.selectedID.isEmpty)
print("auto-select new task, preserve manual selection on tool calls, fallback and empty selection passed")

let replayState = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: replayState, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: replayState) }
setenv("GOOGLEPIGGY_STATE_DIR", replayState.path, 1)
let replay = FamilyStore()
replay.poll() // The hook may create the event directory after the first poll.
let replayDirectory = familyEventDirectory()
let newEvent = replayDirectory.appendingPathComponent("002.json")
try writeJSONAtomic(event("replay-root", "UserPromptSubmit", "thinking"), to: newEvent)
replay.poll()
assert(replay.selectedID == "replay-root")
let initialToken = replay.selected?.payload["token"] as? String
replay.poll()
assert(replay.selected?.payload["token"] as? String == initialToken)

// A concurrent writer can publish a lower filename after a higher one was seen.
let lateEvent = replayDirectory.appendingPathComponent("001.json")
try writeJSONAtomic(event("replay-root", "SubagentStart", "working", agent: "replay-child"), to: lateEvent)
replay.poll()
assert(replay.children("replay-root").map(\.id) == ["replay-child"])
print("event replay handles directory creation, unchanged polls and late-published files")

// Hook replay must keep ingesting permissions and lifecycle events during a grab.
replay.automaticSelectionDeferred = true
try writeJSONAtomic(event("replay-new", "UserPromptSubmit", "thinking"),
                    to: replayDirectory.appendingPathComponent("003.json"))
try writeJSONAtomic(event("replay-new", "PermissionRequest", "permission"),
                    to: replayDirectory.appendingPathComponent("004.json"))
try writeJSONAtomic(event("replay-finished", "UserPromptSubmit", "thinking"),
                    to: replayDirectory.appendingPathComponent("005.json"))
try writeJSONAtomic(event("replay-finished", "SessionEnd", "idle"),
                    to: replayDirectory.appendingPathComponent("006.json"))
replay.poll()
replay.poll()
assert(replay.selectedID == "replay-root")
assert(replay.children("replay-root").map(\.id) == ["replay-child"])
assert(replay.nodes["replay-new"]?.status == "permission")
replay.automaticSelectionDeferred = false
replay.reconcileSelection()
assert(replay.selectedID == "replay-new")

let idleGrab = FamilyStore()
idleGrab.selectedID = ""
idleGrab.automaticSelectionDeferred = true
idleGrab.ingest(event("first-while-held", "UserPromptSubmit", "thinking"))
idleGrab.reconcileSelection()
assert(idleGrab.selectedID.isEmpty)
idleGrab.automaticSelectionDeferred = false
idleGrab.reconcileSelection()
assert(idleGrab.selectedID == "first-while-held")

let expiringFamily = FamilyStore()
let childEnd = Date()
expiringFamily.ingest(event("expiry-root", "SubagentStart", "working", agent: "last-child"),
                      now: childEnd.addingTimeInterval(-1))
expiringFamily.ingest(event("expiry-root", "SubagentStop", "success", agent: "last-child"), now: childEnd)
assert(expiringFamily.roots.map(\.id) == ["expiry-root"])
assert(expiringFamily.children("expiry-root").map(\.id) == ["last-child"])
expiringFamily.reconcileSelection(now: childEnd.addingTimeInterval(3))
assert(expiringFamily.children("expiry-root").isEmpty && expiringFamily.roots.isEmpty)
print("deferred selection retains permissions, ignores completed targets and expires cached children")

let codexHome = replayState.appendingPathComponent("codex")
setenv("CODEX_HOME", codexHome.path, 1)
let unreadURL = codexHome.appendingPathComponent(".codex-global-state.json")
let unreadState = ["electron-thread-read-state-v1": ["version": 1, "unreadByIdentity": [
    "account": ["local:host": ["dismiss-a", "dismiss-b"]]
]]]
try writeJSONAtomic(unreadState, to: unreadURL)
let originalUnreadData = try Data(contentsOf: unreadURL)
let completed = Date().addingTimeInterval(-10)
func publishCompletion(_ id: String, turn: String, index: Int, completedAt: Date) throws {
    var started = event(id, "UserPromptSubmit", "thinking", turn)
    started["received_at"] = completedAt.addingTimeInterval(-1).timeIntervalSince1970
    try writeJSONAtomic(started, to: replayDirectory.appendingPathComponent("01\(index).json"))
    var stopped = event(id, "Stop", "success", turn)
    stopped["received_at"] = completedAt.timeIntervalSince1970
    try writeJSONAtomic(stopped, to: replayDirectory.appendingPathComponent("01\(index + 1).json"))
}
try publishCompletion("dismiss-a", turn: "first", index: 0, completedAt: completed)
try publishCompletion("dismiss-b", turn: "first", index: 2, completedAt: completed)
let notifications = FamilyStore()
notifications.poll()
assert(notifications.nodes["dismiss-a"]?.unread == true)
assert(notifications.nodes["dismiss-b"]?.unread == true)
let displayedCompletion = notifications.nodes["dismiss-a"]!.resultCompletedAt!
notifications.dismissResult("dismiss-a", completedAt: displayedCompletion)
notifications.dismissResult("dismiss-a", completedAt: displayedCompletion)
assert(!notifications.roots.contains { $0.id == "dismiss-a" })
assert(notifications.nodes["dismiss-b"]?.unread == true)
// A fallback and a later Stop can represent the same completion on replay.
try publishCompletion("dismiss-a", turn: "first", index: 0, completedAt: completed.addingTimeInterval(2))
let restored = FamilyStore()
restored.poll()
assert(restored.nodes["dismiss-a"]?.unread == false)
assert(!restored.roots.contains { $0.id == "dismiss-a" })
assert(restored.nodes["dismiss-b"]?.unread == true)
try publishCompletion("dismiss-a", turn: "second", index: 4, completedAt: Date())
restored.poll()
assert(restored.nodes["dismiss-a"]?.unread == true)
restored.dismissResult("dismiss-a", completedAt: displayedCompletion)
assert(restored.nodes["dismiss-a"]?.unread == true)
let currentUnreadData = try Data(contentsOf: unreadURL)
assert(currentUnreadData == originalUnreadData)
print("notification dismissal targets a single result, survives replay and allows later completions")
