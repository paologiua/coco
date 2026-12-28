import Foundation
import os

/// Whether macOS lets Coco pass on files from where they are.
///
/// Dropping a file on her lets her read that one file, but not give it to another application:
/// for a file in Downloads, Desktop or Documents the drag would silently carry nothing, unless
/// she may use the folder. Reading the folder is what makes macOS ask, once, and the read waits
/// for the human to answer, so it never happens on the main thread.
final class FolderAccess: Sendable {
    private let isAsking = OSAllocatedUnfairLock(initialState: false)

    /// `nil` if there is no answer within `seconds`, which means macOS is asking the human.
    /// Nothing is remembered: the human can change their mind in System Settings.
    func allows(_ files: [URL], within seconds: Double) -> Bool? {
        let alreadyAsking = isAsking.withLock { asking in
            defer { asking = true }
            return asking
        }
        if alreadyAsking { return nil }
        let answer = OSAllocatedUnfairLock(initialState: Bool?.none)
        let answered = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { [isAsking] in
            let allowed = files.allSatisfy(Self.canRead)
            answer.withLock { $0 = allowed }
            isAsking.withLock { $0 = false }
            answered.signal()
        }
        _ = answered.wait(timeout: .now() + seconds)
        return answer.withLock { $0 }
    }

    /// The folder around the file, and the file itself when it is a folder: Downloads is
    /// protected, the home folder it sits in is not.
    private static func canRead(_ file: URL) -> Bool {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder)
        let folders = [file.deletingLastPathComponent().path] + (isFolder.boolValue ? [file.path] : [])
        return folders.allSatisfy { folder in
            guard let opened = opendir(folder) else { return false }
            closedir(opened)
            return true
        }
    }
}
