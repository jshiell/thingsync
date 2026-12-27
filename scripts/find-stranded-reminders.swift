#!/usr/bin/env swift
// Read-only. Lists open reminders with a Things link that are in no thingsync
// state file. Run it once before upgrading to stamped links: afterwards these
// count as hand-made, and thingsync never closes them.

import EventKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let override = ProcessInfo.processInfo.environment["THINGSYNC_STATE_DIR"] ?? ""
let root = override.isEmpty
    ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/thingsync")
    : URL(fileURLWithPath: override)

/// The IDs of the reminders one state file tracks.
func trackedIDs(in file: URL) -> [String] {
    guard let data = try? Data(contentsOf: file),
        let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = document["items"] as? [String: [String: String]]
    else { fail("cannot read \(file.path); sync once with the old version first") }
    return items.values.compactMap { $0["reminder_id"] }
}

// Sync only reads the files of the projects in the registry, and the Inbox's. A
// leftover file for any other project tracks nothing.
let registry = root.appendingPathComponent("_projects.json")
guard let data = try? Data(contentsOf: registry),
    let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let registered = document["projects"] as? [String: Any]
else { fail("cannot read \(registry.path); sync once with the old version first") }
let projectFiles = registered.keys.map { root.appendingPathComponent("projects/\($0).json") }
let inbox = root.appendingPathComponent("inbox.json")
let stateFiles = (projectFiles + [inbox]).filter { FileManager.default.fileExists(atPath: $0.path) }
if stateFiles.isEmpty { fail("no state files in \(root.path)") }
let tracked = Set(stateFiles.flatMap(trackedIDs))

let store = EKEventStore()
guard (try? await store.requestFullAccessToReminders()) == true else { fail("Reminders access was not granted") }

let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
let stranded: [String]? = await withCheckedContinuation { continuation in
    store.fetchReminders(matching: predicate) { reminders in
        continuation.resume(
            returning: reminders?
                .filter { ($0.url?.absoluteString.hasPrefix("things:///show?") ?? false) && !tracked.contains($0.calendarItemIdentifier) }
                .map { "\($0.calendar.title): \($0.title ?? "")" }
                .sorted())
    }
}
guard let stranded else { fail("Reminders returned no result") }

stranded.forEach { print($0) }
print("\(stranded.count) stranded")
