import Foundation
import ThingsyncCore

/// Plan/refusal lines to stdout, "State error: …"/"Reminders error: …" to
/// stderr -- the same stream discipline `test_cli.py` pins via `capsys`.
///
/// Both are written unbuffered, so that a log taking both streams keeps the
/// lines in order. Error lines start with the time.
struct StandardOutput: Output {
    func out(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    func err(_ line: String) {
        FileHandle.standardError.write(Data("\(timestamp(Date()))  \(line)\n".utf8))
    }
}
