import Testing
@testable import ThingsyncCore

private let cal = "C1"

private func todo(uuid: String = "U1", title: String = "Buy milk", projectUUID: String? = nil, startDate: String? = nil) -> ThingsTodo {
    ThingsTodo(uuid: uuid, title: title, projectUUID: projectUUID, startDate: startDate)
}

private struct Kind: Equatable {
    let kind: ActionKind
    let uuid: String
}

private func kinds(_ actions: [SyncAction]) -> [Kind] {
    actions.map { Kind(kind: $0.kind, uuid: $0.uuid) }
}

private func itemsFor(_ t: ThingsTodo, reminderID: String = "R1", stale: Bool = false) -> [String: StateEntry] {
    let digest = stale ? "stale" : toPayload(t).contentHash()
    return [t.uuid: StateEntry(reminderID: reminderID, hash: digest)]
}

@Test func anUnknownTodoWithNoMarkerIsCreated() {
    let actions = plan(todos: [todo()], items: [:], markers: [:], live: [:], calendarForProject: [.inbox: cal])

    #expect(kinds(actions).map(\.kind) == [.create])
    #expect(actions[0].payload?.title == "Buy milk")
    #expect(actions[0].calendarID == cal)
}

@Test func anUnknownTodoThatAlreadyHasAMarkerIsAdoptedNotDuplicated() {
    let actions = plan(
        todos: [todo()], items: [:], markers: ["U1": ReminderLocation(calendarID: cal, reminderID: "R1")],
        live: ["R1": cal], calendarForProject: [.inbox: cal]
    )

    #expect(kinds(actions) == [Kind(kind: .adopt, uuid: "U1")])
    #expect(actions[0].reminderID == "R1")
    #expect(actions[0].calendarID == cal)
}

@Test func aKnownUnchangedTodoIsSkipped() {
    let t = todo()
    let actions = plan(todos: [t], items: itemsFor(t), markers: [:], live: ["R1": cal], calendarForProject: [.inbox: cal])

    #expect(kinds(actions) == [Kind(kind: .skip, uuid: "U1")])
}

@Test func aKnownChangedTodoIsUpdatedInPlace() {
    let t = todo()
    let actions = plan(
        todos: [t], items: itemsFor(t, stale: true), markers: [:], live: ["R1": cal], calendarForProject: [.inbox: cal]
    )

    #expect(kinds(actions) == [Kind(kind: .update, uuid: "U1")])
    #expect(actions[0].reminderID == "R1")
}

@Test func aRotatedIdentifierIsRecoveredThroughTheMarkerNotRecreated() {
    let t = todo()
    let actions = plan(
        todos: [t], items: itemsFor(t), markers: ["U1": ReminderLocation(calendarID: cal, reminderID: "R2")],
        live: [:], calendarForProject: [.inbox: cal]
    )

    #expect(kinds(actions) == [Kind(kind: .adopt, uuid: "U1")])
    #expect(actions[0].reminderID == "R2")
}

@Test func aGenuinelyDeletedReminderIsRecreated() {
    let t = todo()
    let actions = plan(todos: [t], items: itemsFor(t), markers: [:], live: [:], calendarForProject: [.inbox: cal])

    #expect(kinds(actions) == [Kind(kind: .create, uuid: "U1")])
}

@Test func aTodoNoLongerOpenHasItsReminderCompleted() {
    let gone = todo()
    let actions = plan(
        todos: [ThingsTodo](), items: itemsFor(gone), markers: [:], live: ["R1": cal], calendarForProject: [.inbox: cal]
    )

    #expect(kinds(actions) == [Kind(kind: .complete, uuid: "U1")])
    #expect(actions[0].reminderID == "R1")
}

@Test func onDoneDeleteRemovesTheReminderInstead() {
    let gone = todo()
    let actions = plan(
        todos: [ThingsTodo](), items: itemsFor(gone), markers: [:], live: ["R1": cal],
        calendarForProject: [.inbox: cal], onDone: .delete
    )

    #expect(kinds(actions) == [Kind(kind: .delete, uuid: "U1")])
}

@Test func aVanishedTodoWhoseReminderIsAlsoGoneOnlyDropsTheMapping() {
    let gone = todo()
    let actions = plan(todos: [ThingsTodo](), items: itemsFor(gone), markers: [:], live: [:], calendarForProject: [.inbox: cal])

    #expect(kinds(actions) == [Kind(kind: .forget, uuid: "U1")])
    #expect(actions[0].reminderID == nil)
}

@Test func aStampedLeftoverWithNoStateEntryIsClosedWhereItIs() {
    let actions = plan(
        todos: [ThingsTodo](), items: [:], markers: ["GONE": ReminderLocation(calendarID: cal, reminderID: "R9")],
        live: ["R9": cal], calendarForProject: [.inbox: cal]
    )

    #expect(actions == [SyncAction(kind: .complete, uuid: "GONE", reminderID: "R9", calendarID: cal)])
}

@Test func remindersThingsyncCannotProveAreItsOwnAreNeverTouched() {
    // The cached identifier R1 no longer resolves (rotated or hand-deleted),
    // and no marker recovers it. A hand-made reminder is live on the list,
    // but thingsync has no evidence it owns it, so it must never be guessed
    // at -- the mapping must simply be forgotten.
    let items = ["U1": StateEntry(reminderID: "R1", hash: "h1")]

    let actions = plan(
        todos: [ThingsTodo](), items: items, markers: [:], live: ["R-HANDMADE": cal],
        calendarForProject: [.inbox: cal], onDone: .delete
    )

    #expect(kinds(actions) == [Kind(kind: .forget, uuid: "U1")])
    #expect(actions[0].reminderID == nil)
}

@Test func aTodoMovedBetweenProjectsProducesOneMoveNotCompleteAndCreate() {
    // A store-wide "does this identifier still resolve?" would say yes and
    // silently leave the reminder, in place, in the wrong list.
    // Calendar-aware resolution is what turns that into a MOVE instead.
    let moved = todo(projectUUID: "B")
    let items = ["U1": StateEntry(reminderID: "R1", hash: "whatever-it-was-before")]
    let live = ["R1": "CAL-A"] // still sitting in project A's old list

    let actions = plan(
        todos: [moved], items: items, markers: [:], live: live,
        calendarForProject: [.project("A"): "CAL-A", .project("B"): "CAL-B"]
    )

    #expect(kinds(actions) == [Kind(kind: .move, uuid: "U1")])
    #expect(actions[0].reminderID == "R1")
    #expect(actions[0].calendarID == "CAL-B")
    #expect(actions[0].payload != nil)
}

@Test func aMovedTodoRecoveredOnlyByMarkerIsAlsoAMoveNotAnAdopt() {
    // No cached identifier at all; the global scan finds the marker sitting
    // in A's calendar, which still disagrees with B's target calendar.
    let moved = todo(projectUUID: "B")
    let actions = plan(
        todos: [moved], items: [:], markers: ["U1": ReminderLocation(calendarID: "CAL-A", reminderID: "R1")],
        live: [:], calendarForProject: [.project("A"): "CAL-A", .project("B"): "CAL-B"]
    )

    #expect(kinds(actions) == [Kind(kind: .move, uuid: "U1")])
    #expect(actions[0].calendarID == "CAL-B")
}

@Test func resolvePrefersTheCachedIdentifierWhenItStillResolves() {
    let found = resolve(
        uuid: "U1", cached: StateEntry(reminderID: "R1", hash: "h"),
        markers: ["U1": ReminderLocation(calendarID: cal, reminderID: "R2")], live: ["R1": cal]
    )

    #expect(found == ReminderLocation(calendarID: cal, reminderID: "R1"))
}

@Test func resolveFallsBackToTheMarkerWhenTheCachedIdentifierIsGone() {
    let found = resolve(
        uuid: "U1", cached: StateEntry(reminderID: "R1", hash: "h"),
        markers: ["U1": ReminderLocation(calendarID: cal, reminderID: "R2")], live: [:]
    )

    #expect(found == ReminderLocation(calendarID: cal, reminderID: "R2"))
}

@Test func resolveFindsNothingForATrulyUnknownTodo() {
    #expect(resolve(uuid: "U1", cached: nil, markers: [:], live: [:]) == nil)
}

@Test func completionsAndDeletionsAreTheDestructiveOnes() {
    let actions = [
        SyncAction(kind: .create, uuid: "A"),
        SyncAction(kind: .update, uuid: "B"),
        SyncAction(kind: .skip, uuid: "C"),
        SyncAction(kind: .forget, uuid: "D"),
        SyncAction(kind: .complete, uuid: "E"),
        SyncAction(kind: .delete, uuid: "F"),
        SyncAction(kind: .move, uuid: "G"),
    ]

    #expect(destructiveActions(actions).map(\.uuid) == ["E", "F"])
}

private func asWritten(_ t: ThingsTodo, title: String? = nil) -> ReminderContents {
    ReminderContents(
        title: title ?? t.title, notes: toPayload(t).notes, url: toPayload(t).url, dueDate: nil, startDate: nil, repeats: false,
        isCompleted: false)
}

private func planTracked(_ t: ThingsTodo, contents: [String: ReminderContents]) -> [SyncAction] {
    plan(todos: [t], items: itemsFor(t), markers: [:], live: ["R1": cal], contents: contents, calendarForProject: [.inbox: cal])
}

@Test func anEditedReminderIsUpdatedAndTheActionNamesTheField() {
    let t = todo()
    let actions = planTracked(t, contents: ["R1": asWritten(t, title: "renamed")])

    #expect(kinds(actions) == [Kind(kind: .update, uuid: "U1")])
    #expect(actions[0].differences == ["title"])
}

@Test func aReminderWithNoContentsIsUpdated() {
    #expect(kinds(planTracked(todo(), contents: [:])) == [Kind(kind: .update, uuid: "U1")])
}

@Test func anUntouchedReminderIsSkipped() {
    let t = todo()

    #expect(kinds(planTracked(t, contents: ["R1": asWritten(t)])) == [Kind(kind: .skip, uuid: "U1")])
}

// The planner tests' today is `testToday`, 2026-12-27.

@Test func aTodoStartingTomorrowIsNotCreatedYet() {
    let actions = plan(todos: [todo(startDate: "2026-12-28")], items: [:], markers: [:], live: [:], calendarForProject: [.inbox: cal])

    #expect(actions == [])
}

@Test(arguments: ["2026-12-27", "2026-12-26", nil]) func aTodoStartingByTodayIsCreated(startDate: String?) {
    let actions = plan(todos: [todo(startDate: startDate)], items: [:], markers: [:], live: [:], calendarForProject: [.inbox: cal])

    #expect(kinds(actions) == [Kind(kind: .create, uuid: "U1")])
}

@Test func aMirroredTodoGivenAFutureDateIsNeverCompleted() {
    let held = todo(startDate: "2026-12-28")
    let actions = plan(
        todos: [held], items: itemsFor(held), markers: [:], live: ["R1": cal], calendarForProject: [.inbox: cal], onDone: .complete)

    #expect(!actions.contains { $0.kind == .complete })
}

@Test(arguments: [true, false]) func aMirroredTodoGivenAFutureDateHasItsReminderDeleted(isStillSavedByID: Bool) {
    let held = todo(projectUUID: "B", startDate: "2026-12-28")
    let items = isStillSavedByID ? itemsFor(held) : [:]
    let markers = isStillSavedByID ? [:] : ["U1": ReminderLocation(calendarID: "CAL-A", reminderID: "R1")]
    let live = isStillSavedByID ? ["R1": "CAL-A"] : [:]

    let actions = plan(
        todos: [held], items: items, markers: markers, live: live,
        calendarForProject: [.project("A"): "CAL-A", .project("B"): "CAL-B"], onDone: .complete)

    #expect(
        actions == [
            SyncAction(
                kind: .delete, uuid: "U1", payload: toPayload(held, inProjectList: true), reminderID: "R1", calendarID: "CAL-B")
        ])
}

@Test func aHeldTodoWhoseSavedReminderIsGoneIsForgotten() {
    let held = todo(startDate: "2026-12-28")
    let actions = plan(todos: [held], items: itemsFor(held), markers: [:], live: [:], calendarForProject: [.inbox: cal])

    #expect(actions == [SyncAction(kind: .forget, uuid: "U1")])
}
