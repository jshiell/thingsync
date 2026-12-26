import Testing
@testable import ThingsyncCore

private func project(uuid: String = "P1", title: String = "Website", status: String = "incomplete") -> ThingsProject {
    ThingsProject(uuid: uuid, title: title, status: status)
}

private func calendar(
    calendarID: String = "C1",
    title: String = "Website",
    attested: Set<String> = [],
    foreign: Bool = false
) -> CalendarInfo {
    CalendarInfo(calendarID: calendarID, title: title, attestedProjectUUIDs: attested, hasForeignReminder: foreign)
}

private struct Kind: Equatable {
    let kind: ListActionKind
    let projectUUID: String
}

private func kinds(_ actions: [ListAction]) -> [Kind] {
    actions.map { Kind(kind: $0.kind, projectUUID: $0.projectUUID) }
}

@Test func aNewProjectWithNoListAndNoCacheCreatesOne() {
    let actions = planLists(projects: [project()], registry: Registry(), calendars: [])

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "P1")])
    #expect(actions[0].title == "Website")
}

@Test func emptyProjectsStillGetAList() {
    // Zero open to-dos is not a reason to withhold the list.
    let actions = planLists(projects: [project()], registry: Registry(), calendars: [])

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "P1")])
}

@Test func anUpToDateProjectIsKept() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Website")])

    let actions = planLists(projects: [project()], registry: reg, calendars: [calendar()])

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "P1")])
}

@Test func aRenamedProjectRenamesItsListInPlace() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Old Name")])
    let cal = calendar(title: "Old Name")

    let actions = planLists(projects: [project(title: "New Name")], registry: reg, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .renameList, projectUUID: "P1")])
    #expect(actions[0].title == "New Name")
    #expect(actions[0].calendarID == "C1")
}

@Test func recoveryByContentsWhenTheCachedIDIsStale() {
    // The registry's calendar id no longer resolves (e.g. after a full
    // iCloud resync), but a live calendar's markers still attest to this
    // project.
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "STALE-ID", title: "Website")])
    let cal = calendar(calendarID: "NEW-ID", attested: ["P1"])

    let actions = planLists(projects: [project()], registry: reg, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .adoptList, projectUUID: "P1")])
    #expect(actions[0].calendarID == "NEW-ID")
}

@Test func aHandMadeListAlreadyHoldingTheProjectsTitleIsAdopted() {
    // No marker, no cache: title is the only remaining signal for a
    // never-before-mirrored (or fully empty) project.
    let cal = calendar(calendarID: "HAND-MADE", title: "Website")

    let actions = planLists(projects: [project()], registry: Registry(), calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .adoptList, projectUUID: "P1")])
    #expect(actions[0].calendarID == "HAND-MADE")
}

@Test func duplicateProjectTitlesDoNotCrossAdoptTheSameList() {
    let cal = calendar(calendarID: "ONE-LIST", title: "Errands")
    let projects = [project(uuid: "P1", title: "Errands"), project(uuid: "P2", title: "Errands")]

    let actions = planLists(projects: projects, registry: Registry(), calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .adoptList, projectUUID: "P1"), Kind(kind: .createList, projectUUID: "P2")])
    #expect(actions[0].calendarID == "ONE-LIST")
}

@Test func aClosedProjectWithACleanListIsDeleted() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Website")])
    let cal = calendar(foreign: false)

    let actions = planLists(projects: [project(status: "completed")], registry: reg, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .deleteList, projectUUID: "P1")])
}

@Test func aForeignReminderRefusesTheDeletion() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Website")])
    let cal = calendar(foreign: true)

    let actions = planLists(projects: [project(status: "completed")], registry: reg, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "P1")])
    #expect(actions[0].reason?.lowercased().contains("foreign") == true)
}

@Test func aDeclinedDeletionIsReportedEveryRunNotJustTheFirst() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Website")])
    let cal = calendar(foreign: true)

    let firstRun = planLists(projects: [project(status: "completed")], registry: reg, calendars: [cal])
    let secondRun = planLists(projects: [project(status: "completed")], registry: reg, calendars: [cal])

    #expect(kinds(firstRun) == [Kind(kind: .keep, projectUUID: "P1")])
    #expect(kinds(secondRun) == [Kind(kind: .keep, projectUUID: "P1")])
    #expect(firstRun[0].reason == secondRun[0].reason)
}

@Test func anImplausibleProjectReadRefusesAllDeletions() {
    // The registry knows about several projects, but the read came back
    // with almost none of them at all: treat that as a bad read, not a
    // mass project closure.
    let reg = Registry(projects: [
        "P1": RegistryEntry(calendarID: "C1", title: "One"),
        "P2": RegistryEntry(calendarID: "C2", title: "Two"),
        "P3": RegistryEntry(calendarID: "C3", title: "Three"),
        "P4": RegistryEntry(calendarID: "C4", title: "Four"),
    ])
    let calendars = (1...4).map { calendar(calendarID: "C\($0)", title: "list \($0)") }

    let actions = planLists(projects: [], registry: reg, calendars: calendars)

    #expect(actions.count == 4)
    #expect(actions.allSatisfy { $0.kind == .keep })
    #expect(actions.allSatisfy { $0.reason?.lowercased().contains("implausib") == true })
}

@Test func aPlausiblePartialProjectReadStillDeletesTheRest() {
    let reg = Registry(projects: [
        "P1": RegistryEntry(calendarID: "C1", title: "One"),
        "P2": RegistryEntry(calendarID: "C2", title: "Two"),
    ])
    let calendars = [calendar(calendarID: "C1", title: "One"), calendar(calendarID: "C2", title: "Two")]

    let actions = planLists(projects: [project(uuid: "P1", title: "One")], registry: reg, calendars: calendars)

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "P1"), Kind(kind: .deleteList, projectUUID: "P2")])
}

@Test func aProjectKeepsItsOwnListWhenAnotherListHoldsItsTodo() {
    let reg = Registry(projects: [
        "ALPHA": RegistryEntry(calendarID: "C-ALPHA", title: "Alpha"),
        "BETA": RegistryEntry(calendarID: "C-BETA", title: "Beta"),
    ])
    let calendars = [
        calendar(calendarID: "C-ALPHA", title: "Alpha", attested: ["BETA"]),
        calendar(calendarID: "C-BETA", title: "Beta"),
    ]

    let actions = planLists(
        projects: [project(uuid: "ALPHA", title: "Alpha"), project(uuid: "BETA", title: "Beta")], registry: reg, calendars: calendars
    )

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "ALPHA"), Kind(kind: .keep, projectUUID: "BETA")])
    #expect(actions.map(\.calendarID) == ["C-ALPHA", "C-BETA"])
}

@Test func draggingAReminderIntoAPersonalListDoesNotClaimThatList() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Website")])
    let calendars = [
        calendar(),
        calendar(calendarID: "MINE", title: "Personal", attested: ["P1"], foreign: true),
    ]

    let actions = planLists(projects: [project()], registry: reg, calendars: calendars)

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "P1")])
    #expect(actions[0].calendarID == "C1")
}

private let staleWebsite = Registry(projects: ["P1": RegistryEntry(calendarID: "STALE-ID", title: "Website")])

@Test func aListWithTheWrongTitleIsNotRecoveredByContentsAlone() {
    let cal = calendar(calendarID: "OTHER", title: "Holiday", attested: ["P1"])

    let actions = planLists(projects: [project()], registry: staleWebsite, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "P1")])
}

@Test(arguments: ["incomplete", "completed"])
func aListRegisteredToAnotherProjectIsNotRecoveredEvenWithTheRightTitle(ownerStatus: String) {
    var reg = staleWebsite
    reg.projects["OWNER"] = RegistryEntry(calendarID: "OWNED", title: "Website")
    let cal = calendar(calendarID: "OWNED", attested: ["P1"])

    let actions = planLists(
        projects: [project(), project(uuid: "OWNER", status: ownerStatus)], registry: reg, calendars: [cal]
    )

    #expect(kinds(actions).first == Kind(kind: .createList, projectUUID: "P1"))
}

@Test func aHandMadeReminderBlocksRecoveryByTheLastRegisteredTitle() {
    let cal = calendar(calendarID: "MIXED", attested: ["P1"], foreign: true)

    let actions = planLists(projects: [project(title: "New Name")], registry: staleWebsite, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "P1")])
}

@Test func aRenamedProjectRecoversItsListByTheLastRegisteredTitle() {
    let cal = calendar(calendarID: "NEW-ID", attested: ["P1"])

    let actions = planLists(projects: [project(title: "New Name")], registry: staleWebsite, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .adoptList, projectUUID: "P1")])
    #expect(actions[0].calendarID == "NEW-ID")
}

@Test func aSharedListWithTheCurrentTitleIsStillRecovered() {
    // Another project's reminder and a hand-made one are both in it.
    let cal = calendar(calendarID: "NEW-ID", attested: ["P1", "P2"], foreign: true)

    let actions = planLists(projects: [project()], registry: staleWebsite, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .adoptList, projectUUID: "P1")])
    #expect(actions[0].calendarID == "NEW-ID")
}

@Test func aNewProjectCannotTakeASameTitledListHoldingAnotherProjectsReminders() {
    // The existing "Errands" lost its saved id, and the new one is listed first.
    let reg = Registry(projects: ["OLD": RegistryEntry(calendarID: "STALE-ID", title: "Errands")])
    let cal = calendar(calendarID: "ERRANDS", title: "Errands", attested: ["OLD"])

    let actions = planLists(
        projects: [project(uuid: "NEW", title: "Errands"), project(uuid: "OLD", title: "Errands")], registry: reg, calendars: [cal]
    )

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "NEW"), Kind(kind: .adoptList, projectUUID: "OLD")])
    #expect(actions[1].calendarID == "ERRANDS")
}

@Test func titleMatchingWaitsUntilEveryProjectHasBeenMatchedByContents() {
    // Both lists hold OLD's reminders or nothing; NEW must take the empty
    // one, wherever it comes in Things' order.
    let calendars = [
        calendar(calendarID: "A-HOLDS-OLD", title: "Errands", attested: ["OLD"]),
        calendar(calendarID: "B-EMPTY", title: "Errands"),
    ]

    let actions = planLists(
        projects: [project(uuid: "NEW", title: "Errands"), project(uuid: "OLD", title: "Errands")], registry: Registry(), calendars: calendars
    )

    #expect(actions.map(\.calendarID) == ["B-EMPTY", "A-HOLDS-OLD"])
}

private let alphaTookBetasList = Registry(projects: [
    "ALPHA": RegistryEntry(calendarID: "SHARED", title: "Alpha"),
    "BETA": RegistryEntry(calendarID: "SHARED", title: "Beta"),
])
private let alphaAndBeta = [project(uuid: "ALPHA", title: "Alpha"), project(uuid: "BETA", title: "Beta")]

@Test func twoProjectsRegisteredToOneListAreGivenOneEach() {
    let cal = calendar(calendarID: "SHARED", title: "Alpha", attested: ["ALPHA", "BETA"])

    let actions = planLists(projects: alphaAndBeta, registry: alphaTookBetasList, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "ALPHA"), Kind(kind: .createList, projectUUID: "BETA")])
}

@Test func theProjectThatLosesASharedListGoesBackToItsOriginalByTitle() {
    let calendars = [
        calendar(calendarID: "SHARED", title: "Alpha", attested: ["ALPHA", "BETA"]),
        calendar(calendarID: "ORIGINAL", title: "Beta"),
    ]

    let actions = planLists(projects: alphaAndBeta, registry: alphaTookBetasList, calendars: calendars)

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "ALPHA"), Kind(kind: .adoptList, projectUUID: "BETA")])
    #expect(actions.map(\.calendarID) == ["SHARED", "ORIGINAL"])
}

private func inboxList(attested: Set<String> = []) -> CalendarInfo {
    calendar(calendarID: "INBOX", title: fallbackListTitle, attested: attested)
}

@Test func aRegistryEntryPointingAtTheInboxListIsIgnored() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "INBOX", title: "Website")])

    let actions = planLists(projects: [project()], registry: reg, calendars: [inboxList(attested: ["P1"])])

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "P1")])
}

@Test func theInboxListIsNeverDeletedForAClosedProject() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "INBOX", title: "Website")])

    let actions = planLists(projects: [project(status: "completed")], registry: reg, calendars: [inboxList()])

    #expect(!actions.contains { $0.kind == .deleteList })
}

@Test func aProjectTitledLikeTheInboxGetsNoListAndSaysSo() {
    let actions = planLists(
        projects: [project(title: fallbackListTitle)], registry: Registry(), calendars: [inboxList(attested: ["P1"])]
    )

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "P1")])
    #expect(actions[0].calendarID == nil)
    #expect(actions[0].reason?.contains("Inbox") == true)
}

@Test func aProjectRenamedToTheInboxTitleStillCountsAsOpen() {
    // Its old list must not be deleted as though the project had closed.
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "C1", title: "Website")])

    let actions = planLists(projects: [project(title: fallbackListTitle)], registry: reg, calendars: [calendar(), inboxList()])

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "P1")])
    #expect(actions[0].calendarID == nil)
}

@Test func aClosedProjectSharingAnOpenProjectsListIsForgottenNotDeleted() {
    let cal = calendar(calendarID: "SHARED", title: "Beta")
    let projects = [project(uuid: "ALPHA", title: "Alpha", status: "completed"), project(uuid: "BETA", title: "Beta")]

    let actions = planLists(projects: projects, registry: alphaTookBetasList, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "BETA"), Kind(kind: .forgetList, projectUUID: "ALPHA")])
}

@Test func twoClosedProjectsSharingAListDeleteItOnce() {
    let cal = calendar(calendarID: "SHARED", title: "Beta")
    let projects = alphaAndBeta.map { project(uuid: $0.uuid, title: $0.title, status: "completed") }

    let actions = planLists(projects: projects, registry: alphaTookBetasList, calendars: [cal])

    #expect(kinds(actions) == [Kind(kind: .deleteList, projectUUID: "ALPHA"), Kind(kind: .forgetList, projectUUID: "BETA")])
}

@Test func aClosedProjectRegisteredToTheInboxListIsForgotten() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "INBOX", title: "Website")])

    let actions = planLists(projects: [project(status: "completed")], registry: reg, calendars: [inboxList()])

    #expect(kinds(actions) == [Kind(kind: .forgetList, projectUUID: "P1")])
}

@Test func anImplausibleReadNeitherDeletesNorForgets() {
    let actions = planLists(
        projects: [], registry: alphaTookBetasList, calendars: [calendar(calendarID: "SHARED", title: "Beta")]
    )

    #expect(kinds(actions) == [Kind(kind: .keep, projectUUID: "ALPHA"), Kind(kind: .keep, projectUUID: "BETA")])
}

@Test func anImplausibleReadDoesNotForgetAnInboxEntryEither() {
    let reg = Registry(projects: ["P1": RegistryEntry(calendarID: "INBOX", title: "Website")])

    let actions = planLists(projects: [], registry: reg, calendars: [inboxList()])

    #expect(!actions.contains { $0.kind == .forgetList })
}

@Test func aSameTitledListHoldingAnotherProjectsTodoIsNotTakenByTitle() {
    // The other project has its own list, so nothing else claims this one.
    let reg = Registry(projects: ["OTHER": RegistryEntry(calendarID: "C-OTHER", title: "Holiday")])
    let calendars = [
        calendar(calendarID: "C-OTHER", title: "Holiday"),
        calendar(calendarID: "ERRANDS", title: "Errands", attested: ["OTHER"]),
    ]

    let actions = planLists(
        projects: [project(uuid: "NEW", title: "Errands"), project(uuid: "OTHER", title: "Holiday")], registry: reg, calendars: calendars
    )

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "NEW"), Kind(kind: .keep, projectUUID: "OTHER")])
}

@Test func twoEmptyListsWithTheProjectsTitleAreTooAmbiguousToTake() {
    let calendars = [calendar(calendarID: "C1"), calendar(calendarID: "C2")]

    let actions = planLists(projects: [project()], registry: Registry(), calendars: calendars)

    #expect(kinds(actions) == [Kind(kind: .createList, projectUUID: "P1")])
}
