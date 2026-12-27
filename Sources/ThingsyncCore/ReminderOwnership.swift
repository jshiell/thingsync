/// Whose a reminder is, going by its link.
public enum ReminderOwner: Equatable, Sendable {
    case thingsync(uuid: String)
    /// Made by someone else. `plainLink` names the to-do an unstamped Things
    /// link points at.
    case someoneElse(plainLink: String?)
}

/// Only a stamped link makes an open reminder thingsync's. A completed one
/// counts with either link: it was finished before stamping and will never be
/// rewritten.
public func reminderOwner(link: String?, isCompleted: Bool) -> ReminderOwner {
    guard let uuid = uuidFromMarker(link) else { return .someoneElse(plainLink: nil) }
    guard isCompleted || isStampedLink(link) else { return .someoneElse(plainLink: uuid) }
    return .thingsync(uuid: uuid)
}
