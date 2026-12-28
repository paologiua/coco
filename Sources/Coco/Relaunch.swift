import Foundation

/// Opening Coco again once this one has quit.
enum Relaunch {
    /// Waits up to 15s for `$1` to quit, then opens `$2`. If it never does, nothing is opened:
    /// two of her would write over each other's state.
    static let script = """
    i=0
    while kill -0 "$1" 2>/dev/null; do
      [ "$i" -ge 75 ] && exit 1
      sleep 0.2
      i=$((i + 1))
    done
    "${3:-/usr/bin/open}" "$2"
    """

    /// Starts the helper that waits. The caller quits.
    static func afterQuitting() throws {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { throw CocoaError(.executableNotLoadable) }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "coco-relaunch",
                            String(ProcessInfo.processInfo.processIdentifier), app.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }
}
