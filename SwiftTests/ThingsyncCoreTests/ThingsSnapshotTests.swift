import Testing
@testable import ThingsyncCore

private final class Loads: @unchecked Sendable {
    var count = 0
}

private func snapshot(counting loads: Loads) -> ThingsSnapshot {
    ThingsSnapshot {
        loads.count += 1
        return (todos: [], projects: [ThingsProject(uuid: "P1", title: "Project", status: "incomplete")])
    }
}

@Test func askingForToDosAndProjectsReadsThingsOnce() throws {
    let loads = Loads()
    let things = snapshot(counting: loads)

    _ = try things.todos()
    let projects = try things.projects()

    #expect(loads.count == 1)
    #expect(projects.map(\.uuid) == ["P1"])
}

@Test func nothingIsReadUntilAskedFor() {
    let loads = Loads()

    _ = snapshot(counting: loads)

    #expect(loads.count == 0)
}
