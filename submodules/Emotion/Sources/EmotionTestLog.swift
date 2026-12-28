import Foundation

/// Writes each test result as one line on the app's stderr, which `simctl launch --stderr` saves to a file.
/// The format is the Android app's: `EMOTION_TEST test=<name> status=<START|PASS|FAIL|DONE> | <details>`.
public enum EmotionTestLog {
    public enum Status: String {
        case start = "START"
        case pass = "PASS"
        case fail = "FAIL"
        case done = "DONE"
    }

    public static func result(test: String, status: Status, details: String) {
        let details = details.replacingOccurrences(of: "\n", with: " ")
        let line = "EMOTION_TEST test=\(test) status=\(status.rawValue) | \(details)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
