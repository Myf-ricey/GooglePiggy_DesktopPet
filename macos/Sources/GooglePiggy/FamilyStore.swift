import Foundation
import SQLite3

// Hook processes have separate address spaces. These values only scope their
// own state/permission checks; the UI consumes immutable event files.
var hookActorID = ""
var hookMetadata: [String: Any] = [:]
func actorStatusURL(_ id: String) -> URL {
    let key = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
    return defaultStateDirectory().appendingPathComponent("actors/\(key).json")
}
func familyEventDirectory() -> URL { defaultStateDirectory().appendingPathComponent("family-events") }

struct ThreadMetadata {
    var registered = false
    var title = ""
    var parent = ""
    var path = ""
    var rollout = ""
}
func lookupThreadMetadata(_ id: String) -> ThreadMetadata {
    guard !id.isEmpty else { return ThreadMetadata() }
    let home = codexDataHome()
    let databases = ((try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent.hasPrefix("state_") && $0.pathExtension == "sqlite" }
        .sorted { $0.lastPathComponent > $1.lastPathComponent }
    guard let database = databases.first else { return ThreadMetadata() }
    var connection: OpaquePointer?
    let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(connection) }
    guard opened == SQLITE_OK else { return ThreadMetadata() }

    var statement: OpaquePointer?
    let query = "SELECT COALESCE(NULLIF(name,''),title), source, rollout_path FROM threads WHERE id = ? LIMIT 1"
    guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else {
        return ThreadMetadata()
    }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_text(statement, 1, id, -1, transient) == SQLITE_OK,
          sqlite3_step(statement) == SQLITE_ROW else { return ThreadMetadata() }

    func column(_ index: Int32) -> String {
        guard let text = sqlite3_column_text(statement, index) else { return "" }
        let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, index)))
        return String(decoding: bytes, as: UTF8.self)
    }
    var result = ThreadMetadata(registered: true, title: column(0))
    result.rollout = column(2)
    if let bytes = column(1).data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
       let sub = json["subagent"] as? [String: Any], let spawn = sub["thread_spawn"] as? [String: Any] {
        result.parent = spawn["parent_thread_id"] as? String ?? ""
        result.path = spawn["agent_path"] as? String ?? ""
    }
    return result
}

final class FamilyNode {
    let id: String
    var parent: String
    var title: String
    var payload: [String: Any] = [:]
    var turn = ""
    var retiredTurns = Set<String>()
    var active = false
    var status = "idle"
    var changed = Date()
    var created = Date()
    var completion: Date?
    var lastEventAt = Date.distantPast
    var rollout = ""
    var unread = false
    var resultCompletedAt: Date?
    init(id: String, parent: String, title: String) { self.id = id; self.parent = parent; self.title = title }
}

final class FamilyStore {
    private struct DismissedResult {
        let turn: String
        let completedAt: Double
    }

    var nodes: [String: FamilyNode] = [:] { didSet { treeDirty = true } }
    var automaticSelectionDeferred = false
    private var cachedChildren: [String: [FamilyNode]] = [:]
    private var cachedRoots: [FamilyNode] = []
    private var nextChildExpiry = Date.distantPast
    private var treeDirty = true
    private let observer = FamilyLifecycleObserver()
    private let observationQueue = DispatchQueue(label: "GooglePiggy.family-lifecycle", qos: .utility)
    private var observationInFlight = false
    private var pendingAutoSelections: [String: Date] = [:]
    var selectedID = ""
    private let dismissedResultsURL: URL
    private var dismissedResults: [String: DismissedResult]
    init() {
        let stateDirectory = defaultStateDirectory()
        selectedID = readJSONDictionary(stateDirectory.appendingPathComponent("selected-family.json"))?["id"] as? String ?? ""
        dismissedResultsURL = stateDirectory.appendingPathComponent("dismissed-results.json")
        dismissedResults = readJSONDictionary(dismissedResultsURL)?.compactMapValues { value in
            guard let receipt = value as? [String: Any], let turn = receipt["turn"] as? String,
                  let completedAt = receipt["completed_at"] as? Double else { return nil }
            return DismissedResult(turn: turn, completedAt: completedAt)
        } ?? [:]
    }
    func select(_ id: String) {
        pendingAutoSelections.removeAll(keepingCapacity: true)
        selectedID = id
        try? writeJSONAtomic(["id": id], to: defaultStateDirectory().appendingPathComponent("selected-family.json"))
    }
    private var internalSessions = Set<String>()
    private var seen = Set<String>()
    private struct DirectoryStamp: Equatable {
        let modified: Date
        let inode: UInt64

        init?(_ directory: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path),
                  let modified = attributes[.modificationDate] as? Date,
                  let inode = attributes[.systemFileNumber] as? UInt64 else { return nil }
            self.modified = modified
            self.inode = inode
        }
    }
    private var scannedDirectory: DirectoryStamp?
    private var observationAt = Date.distantPast
    private var titleRefresh = Date.distantPast
    private func updateTree(at now: Date) {
        guard treeDirty || now >= nextChildExpiry else { return }
        treeDirty = false
        nextChildExpiry = .distantFuture
        cachedChildren.removeAll(keepingCapacity: true)
        for child in nodes.values where !child.parent.isEmpty {
            if child.active {
                cachedChildren[child.parent, default: []].append(child)
            } else if let completion = child.completion {
                let expiry = completion.addingTimeInterval(2.84)
                if now < expiry {
                    cachedChildren[child.parent, default: []].append(child)
                    nextChildExpiry = min(nextChildExpiry, expiry)
                }
            }
        }
        for parent in Array(cachedChildren.keys) {
            cachedChildren[parent]?.sort { $0.created < $1.created }
        }
        cachedRoots = nodes.values.filter {
            $0.parent.isEmpty && ($0.active || $0.unread || cachedChildren[$0.id] != nil)
        }.sorted { $0.created < $1.created }
    }

    var roots: [FamilyNode] {
        updateTree(at: Date())
        return cachedRoots
    }

    func children(_ root: String) -> [FamilyNode] {
        updateTree(at: Date())
        return cachedChildren[root] ?? []
    }
    var selected: FamilyNode? { nodes[selectedID] }
    func ingest(_ value: [String: Any], now: Date = Date()) {
        let session = value["session_id"] as? String ?? ""
        guard !session.isEmpty else { return }
        let event = value["event"] as? String ?? ""
        let explicitAgent = value["agent_id"] as? String ?? ""
        let actor = explicitAgent.isEmpty ? session : explicitAgent
        // Suggestions/titles require an explicit app marker and no registered
        // thread. Memory consolidation additionally requires its dedicated cwd,
        // and can be registered. Never suppress a real child relationship.
        if internalSessions.contains(actor) { return }
        let preview = value["prompt_preview"] as? String ?? ""
        // Observed ambient-suggestion review envelope. Require the dedicated
        // root cwd and hook source; title availability is never a classifier.
        let suggestionSafetyReview = value["source"] as? String == "codex-hook"
            && value["cwd"] as? String == "/"
            && preview.hasPrefix("You are an expert at upholding safety and compliance standards for Codex ambient suggestions.\n\n")
        let internalPrefixes = [
            "This is an app-generated request for a suggested next user message.",
            "# Overview\n\nGenerate 0 to 3 hyperpersonalized suggestions for what this user can do with Codex in "
        ]
        // Older hook logs only kept 100 characters. Accept the observed title
        // envelope only when its closing quote and instruction are visible.
        let titleRequest = value["internal_request_kind"] as? String == "conversation_title"
            || (preview.hasPrefix("User's request:\n\"\"\"\n") && preview.contains("\n\"\"\"\n\nGener"))
        let cwd = (value["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let memoryDirectory = codexDataHome().appendingPathComponent("memories").path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let memoryRequest = preview.replacingOccurrences(of: "\r\n", with: "\n").hasPrefix(
            "## Memory Writing Agent: Phase 2 (Consolidation)\nYou are a Memory Writing Agent.")
            && (cwd == memoryDirectory || cwd.hasSuffix("/.codex/memories"))
        let internalPrompt = event == "UserPromptSubmit"
            && explicitAgent.isEmpty
            && (value["parent_thread_id"] as? String ?? "").isEmpty
            && (suggestionSafetyReview || memoryRequest || titleRequest || internalPrefixes.contains(where: { preview.hasPrefix($0) }))
        let meta = nodes[actor] == nil || internalPrompt ? lookupThreadMetadata(actor) : ThreadMetadata()
        if internalPrompt && (!meta.registered || memoryRequest) && meta.parent.isEmpty && (nodes[actor]?.parent ?? "").isEmpty {
            internalSessions.insert(actor)
            nodes.removeValue(forKey: actor) // SessionStart may have made a shell.
            pendingAutoSelections.removeValue(forKey: actor)
            if selectedID == actor { select("") }
            return
        }
        let parent = explicitAgent.isEmpty ? meta.parent : session
        if nodes[actor] == nil {
            let fallback = value["thread_title"] as? String ?? value["prompt_preview"] as? String ?? ""
            nodes[actor] = FamilyNode(id: actor, parent: parent, title: meta.title.isEmpty ? (fallback.isEmpty ? "线程 \(actor.prefix(8))" : fallback) : meta.title)
            nodes[actor]?.created = now
            nodes[actor]?.rollout = meta.rollout
        }
        guard let node = nodes[actor] else { return }
        if !parent.isEmpty, nodes[parent] == nil {
            let m = lookupThreadMetadata(parent)
            nodes[parent] = FamilyNode(id: parent, parent: "", title: m.title.isEmpty ? "线程 \(parent.prefix(8))" : m.title)
        }
        let turn = explicitAgent.isEmpty ? (value["turn_id"] as? String ?? "") : ""
        let begins = ["UserPromptSubmit", "SubagentStart", "PreCompact", "ResumeDetected"].contains(event)
        let previousCompletion = node.completion
        if node.retiredTurns.contains(turn), !turn.isEmpty { return }
        if begins, !turn.isEmpty, turn != node.turn {
            if !node.turn.isEmpty { node.retiredTurns.insert(node.turn) }
            node.turn = turn; node.completion = nil
        } else if !turn.isEmpty, !node.turn.isEmpty, turn != node.turn { return }
        if node.turn.isEmpty { node.turn = turn }
        if event == "SessionStart", node.active { return }
        if node.status == "interrupted", ["PostToolUse", "Stop", "PostCompact", "TaskCompleteFallback"].contains(event) { return }
        if node.completion != nil, !begins, ["PreToolUse", "PostToolUse", "SubagentStop", "Stop", "TaskCompleteFallback"].contains(event) { return }
        if node.status == "compacting", ["PreToolUse", "PostToolUse"].contains(event) { return }
        if event == "PostCompact", node.status != "compacting" { return }
        let wasActive = node.active
        let wasUnread = node.unread
        let newStatus = value["status"] as? String ?? "idle"
        if newStatus != node.status || begins { node.changed = now }
        node.lastEventAt = now
        node.status = newStatus
        node.payload = value
        node.active = ["thinking", "working", "compacting", "permission", "interrupted"].contains(node.status)
        if ["Stop", "SubagentStop", "TaskCompleteFallback", "SessionEnd"].contains(event) {
            node.active = false; node.completion = now
        }
        if ["Stop", "TaskCompleteFallback"].contains(event), node.parent.isEmpty {
            node.resultCompletedAt = now
            node.unread = !isResultDismissed(node, completedAt: now)
        }
        if begins { node.active = true; node.completion = nil; node.unread = false; node.resultCompletedAt = nil }
        if wasActive != node.active || wasUnread != node.unread || previousCompletion != node.completion {
            treeDirty = true
        }
        if begins && ["UserPromptSubmit", "ResumeDetected", "PreCompact"].contains(event) && node.parent.isEmpty {
            pendingAutoSelections[actor] = max(pendingAutoSelections[actor] ?? .distantPast, now)
        }
        if selectedID.isEmpty, !automaticSelectionDeferred {
            selectedID = node.parent.isEmpty ? actor : node.parent
        }
    }
    func reconcileSelection(now: Date = Date()) {
        guard !automaticSelectionDeferred else { return }
        updateTree(at: now)
        let available = cachedRoots
        func working(_ node: FamilyNode) -> Bool {
            guard node.status != "interrupted" else { return false }
            return node.active || cachedChildren[node.id]?.contains { $0.active && $0.status != "interrupted" } == true
        }
        let running = available.filter(working)
        let newest = { (nodes: [FamilyNode]) in nodes.max { $0.lastEventAt < $1.lastEventAt } }
        var target = selectedID
        let requested = running.compactMap { node in
            pendingAutoSelections[node.id].map { (id: node.id, at: $0) }
        }
        if let wanted = requested.max(by: { $0.at < $1.at }) {
            target = wanted.id
        } else if !running.contains(where: { $0.id == selectedID }) {
            if let active = newest(running) { target = active.id }
            else if !available.contains(where: { $0.id == selectedID && $0.active }) {
                if let paused = newest(available.filter { $0.active }) { target = paused.id }
                else if let node = selected, let done = node.completion, now.timeIntervalSince(done) < 2.84 { target = node.id }
                else { target = "" }
            }
        }
        pendingAutoSelections.removeAll(keepingCapacity: true)
        if target != selectedID { select(target) }
    }
    func dismissResult(_ id: String, completedAt: Date) {
        guard let node = nodes[id], node.parent.isEmpty, node.unread,
              node.resultCompletedAt == completedAt else { return }
        node.unread = false
        treeDirty = true
        dismissedResults[id] = DismissedResult(turn: node.turn, completedAt: completedAt.timeIntervalSince1970)
        try? writeJSONAtomic(dismissedResults.mapValues { ["turn": $0.turn, "completed_at": $0.completedAt] },
                             to: dismissedResultsURL)
    }

    private func isResultDismissed(_ node: FamilyNode, completedAt: Date) -> Bool {
        guard let result = dismissedResults[node.id] else { return false }
        // A hook Stop and its observed fallback can represent the same turn at different times.
        return (!node.turn.isEmpty && node.turn == result.turn)
            || result.completedAt >= completedAt.timeIntervalSince1970
    }
    func childIsPaused(_ node: FamilyNode) -> Bool {
        node.status == "interrupted" || nodes[node.parent]?.status == "interrupted"
    }
    private func observationInput(at now: Date) -> [FamilyLifecycleObserver.Thread]? {
        guard now.timeIntervalSince(observationAt) >= 1 else { return nil }
        observationAt = now
        return nodes.values.filter { $0.active || $0.parent.isEmpty }.map {
            FamilyLifecycleObserver.Thread(id: $0.id, rollout: $0.rollout)
        }
    }

    private func applyObservations(_ batch: FamilyLifecycleObserver.Batch) {
        for (id, rollout) in batch.rollouts where nodes[id]?.rollout.isEmpty == true {
            nodes[id]?.rollout = rollout
        }
        for (id, observed) in batch.lifecycle.sorted(by: { $0.value.date < $1.value.date }) {
            guard let node = nodes[id], observed.date > node.lastEventAt else { continue }
            // PostCompact finishes its own visual cycle; don't replay its earlier task start.
            let event = observed.kind == "task_started" ? "ResumeDetected" : (observed.kind == "turn_aborted" ? "Interrupt" : "TaskCompleteFallback")
            if event == "ResumeDetected", observed.turn == node.turn, node.status != "interrupted" { continue }
            if observed.turn != node.turn && event != "ResumeDetected" {
                ingest(["session_id":node.id,"event":"ResumeDetected","status":"working","turn_id":observed.turn,"token":"observed-start-"+observed.turn],now:observed.date.addingTimeInterval(-0.001))
            }
            ingest(["session_id":node.id,"event":event,"status":event == "ResumeDetected" ? "working" : (event == "Interrupt" ? "interrupted" : "success"),
                    "turn_id":observed.turn,"token":"observed-"+observed.kind+observed.turn,"received_at":observed.date.timeIntervalSince1970],now:observed.date)
        }
        guard let unread = batch.unread else { return }
        for node in nodes.values where node.parent.isEmpty {
            guard let completedAt = node.resultCompletedAt, completedAt <= batch.startedAt else { continue }
            let nextUnread = unread.contains(node.id) ? !isResultDismissed(node, completedAt: completedAt)
                : (batch.startedAt.timeIntervalSince(node.completion ?? .distantPast) <= 3 && node.unread)
            if nextUnread != node.unread {
                node.unread = nextUnread
                treeDirty = true
            }
        }
    }

    func observeInBackground(onUpdate: @escaping () -> Void) {
        let now = Date()
        guard !observationInFlight, let threads = observationInput(at: now) else { return }
        observationInFlight = true
        observationQueue.async { [weak self, observer] in
            let batch = observer.read(threads, at: now)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.observationInFlight = false
                // Apply hook events first so a background result cannot overwrite a newer event.
                self.replayNewEvents()
                self.applyObservations(batch)
                onUpdate()
            }
        }
    }

    func pollEvents() {
        replayNewEvents()
        let now = Date()
        if now.timeIntervalSince(titleRefresh) > 15 {
            titleRefresh = now
            for node in roots {
                let meta = lookupThreadMetadata(node.id)
                if !meta.title.isEmpty { node.title = meta.title }
            }
        }
    }

    // Startup replay and standalone tests own the store until this returns.
    func poll() {
        pollEvents()
        let now = Date()
        if let threads = observationInput(at: now) {
            applyObservations(observer.read(threads, at: now))
        }
        reconcileSelection()
    }

    private func replayNewEvents() {
        let directory = familyEventDirectory()
        let stamp = DirectoryStamp(directory)
        if let stamp, stamp == scannedDirectory { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            scannedDirectory = nil
            return
        }
        // Sample before listing so an event published during the scan triggers another scan.
        scannedDirectory = stamp
        let files = names.filter { !seen.contains($0) && ($0 as NSString).pathExtension == "json" }.sorted()
        for name in files {
            seen.insert(name)
            guard let event = readJSONDictionary(directory.appendingPathComponent(name)) else { continue }
            let when = (event["received_at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
            // Never replay old celebration on application restart.
            ingest(event, now: when)
        }
    }
}

private final class FamilyLifecycleObserver {
    struct Thread {
        let id: String
        let rollout: String
    }

    struct Batch {
        let startedAt: Date
        var rollouts: [String: String] = [:]
        var lifecycle: [String: ObservedLifecycle] = [:]
        var unread: Set<String>?
    }

    private var metadataAttempts: [String: Date] = [:]
    private var rolloutModifications: [String: Date] = [:]

    func read(_ threads: [Thread], at now: Date) -> Batch {
        var batch = Batch(startedAt: now)
        for thread in threads {
            var rollout = thread.rollout
            if rollout.isEmpty {
                guard now.timeIntervalSince(metadataAttempts[thread.id] ?? .distantPast) > 15 else { continue }
                metadataAttempts[thread.id] = now
                rollout = lookupThreadMetadata(thread.id).rollout
                if !rollout.isEmpty { batch.rollouts[thread.id] = rollout }
            }
            guard !rollout.isEmpty,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: rollout),
                  let modified = attributes[.modificationDate] as? Date,
                  rolloutModifications[thread.id] != modified else { continue }
            rolloutModifications[thread.id] = modified
            if let lifecycle = latestLifecycle(at: rollout) { batch.lifecycle[thread.id] = lifecycle }
        }
        if let value = readJSONDictionary(codexDataHome().appendingPathComponent(".codex-global-state.json")) {
            batch.unread = codexUnreadIDs(from: value)
        }
        return batch
    }
}

func codexDataHome() -> URL {
    ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath:$0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
}
struct ObservedLifecycle {
    let turn: String
    let kind: String
    let date: Date
}
func latestLifecycle(at path: String) -> ObservedLifecycle? {
    guard !path.isEmpty, let handle = FileHandle(forReadingAtPath:path) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd() else { return nil }
    var span: UInt64 = 262144
    while true {
        let offset = size > span ? size-span : 0
        try? handle.seek(toOffset:offset)
        guard let data = try? handle.readToEnd() else { return nil }
        let text = String(decoding:data,as:UTF8.self)
        for line in text.split(separator:"\n").reversed() {
            guard let bytes = String(line).data(using:.utf8),
                let row = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                row["type"] as? String == "event_msg",
                let payload = row["payload"] as? [String:Any],
                let kind = payload["type"] as? String,
                ["task_started","task_complete","turn_aborted"].contains(kind),
                let turn = payload["turn_id"] as? String,
                let stamp = row["timestamp"] as? String, let date = parseTimestamp(stamp) else { continue }
            return ObservedLifecycle(turn:turn,kind:kind,date:date)
        }
        if offset == 0 || span >= 16777216 { return nil }; span *= 2
    }
}
// Fail closed for an ambiguous account/host schema. Never write Codex state.
func codexUnreadIDs(from value: [String:Any]) -> Set<String>? {
    guard let state = value["electron-thread-read-state-v1"] as? [String:Any],
        state["version"] as? Int == 1,
        let identities = state["unreadByIdentity"] as? [String:[String:[String]]],
        identities.count == 1, let hosts = identities.values.first else { return nil }
    let locals = hosts.filter { $0.key.hasPrefix("local:") }
    guard locals.count == 1, let ids = locals.values.first else { return nil }
    return Set(ids)
}
