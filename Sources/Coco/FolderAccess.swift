import Foundation
import os

/// Whether macOS lets Coco pass on files from where they are.
///
/// Dropping a file on her lets her read that one file, but not give it to another application:
/// for a file in Downloads, Desktop or Documents the drag would silently carry nothing, unless
/// she may use the folder. Reading the folder is what makes macOS ask, once, and the read waits
/// for the human to answer, so it never happens on the main thread.
final class FolderAccess: Sendable {
    /// Folders still waiting for an answer. Only they are not asked again: a server that never
    /// answers must not hold up the files that are elsewhere.
    private let asking = OSAllocatedUnfairLock(initialState: Set<String>())

    /// One answer for each file: `nil` if there is none within `seconds`, which means macOS is
    /// asking the human, or a server is not responding.
    /// Nothing is remembered: the human can change their mind in System Settings.
    func allows(_ files: [URL], within seconds: Double) -> [Bool?] {
        let answers = OSAllocatedUnfairLock(initialState: [Bool?](repeating: nil, count: files.count))
        let answered = DispatchGroup()
        let folders = Dictionary(grouping: files.indices) { files[$0].deletingLastPathComponent().path }
        for (folder, indices) in folders where asking.withLock({ $0.insert(folder).inserted }) {
            DispatchQueue.global(qos: .userInitiated).async(group: answered) { [asking] in
                let isOpen = Self.canOpen(folder)
                for index in indices {
                    let allowed = isOpen && Self.canReadInside(files[index])
                    answers.withLock { $0[index] = allowed }
                }
                asking.withLock { _ = $0.remove(folder) }
            }
        }
        _ = answered.wait(timeout: .now() + seconds)
        return answers.withLock { $0 }
    }

    /// The file itself when it is a folder: Downloads is protected, the home folder it sits in
    /// is not.
    private static func canReadInside(_ file: URL) -> Bool {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder)
        return !isFolder.boolValue || canOpen(file.path)
    }

    private static func canOpen(_ folder: String) -> Bool {
        guard let opened = opendir(folder) else { return false }
        closedir(opened)
        return true
    }
}
