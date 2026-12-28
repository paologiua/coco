import AppKit
import CryptoKit
import Foundation

/// Semantic version (`major.minor.patch`) parsed from `CFBundleShortVersionString` or a
/// GitHub Release tag (e.g. `1.0.0`, `v1.1.0`, `1.0`).
struct AppVersion: Comparable, Equatable, Hashable, CustomStringConvertible, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    static let fallback = AppVersion(major: 1, minor: 0, patch: 0)

    var description: String { "\(major).\(minor).\(patch)" }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Reject pre-release / build metadata tags so only stable releases match.
        guard !trimmed.isEmpty, !trimmed.contains("-"), !trimmed.contains("+") else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0
        else { return nil }
        let patch: Int
        if parts.count == 3 {
            guard let p = Int(parts[2]), p >= 0 else { return nil }
            patch = p
        } else {
            patch = 0
        }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// Metadata for an installable GitHub Release.
struct ReleaseInfo: Equatable, Sendable {
    let version: AppVersion
    let tagName: String
    let notes: String
    let htmlURL: URL
    let assetName: String
    let downloadURL: URL
    /// Optional lowercase hex SHA-256 digest (from GitHub's `asset.digest` field).
    let sha256Digest: String?

    private struct GitHubReleasePayload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case digest
            }
        }

        let tagName: String
        let body: String?
        let htmlURL: URL
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case htmlURL = "html_url"
            case draft
            case prerelease
            case assets
        }
    }

    static func parse(githubReleaseJSON data: Data) throws -> ReleaseInfo {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateError.invalidReleasePayload
        }
        if payload.draft == true || payload.prerelease == true {
            throw UpdateError.invalidReleasePayload
        }
        guard let version = AppVersion(payload.tagName) else {
            throw UpdateError.invalidReleasePayload
        }
        let zipAssets = payload.assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        guard let asset = zipAssets.first(where: { $0.name.lowercased().contains("coco") })
                ?? zipAssets.first
        else {
            throw UpdateError.noZipAsset
        }

        let sha256: String?
        if let rawDigest = asset.digest?.trimmingCharacters(in: .whitespacesAndNewlines),
           rawDigest.lowercased().hasPrefix("sha256:") {
            let hex = String(rawDigest.dropFirst("sha256:".count)).lowercased()
            sha256 = hex.count == 64 ? hex : nil
        } else {
            sha256 = nil
        }

        return ReleaseInfo(version: version,
                           tagName: payload.tagName,
                           notes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                           htmlURL: payload.htmlURL,
                           assetName: asset.name,
                           downloadURL: asset.browserDownloadURL,
                           sha256Digest: sha256)
    }
}

enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: AppVersion)
    case updateAvailable(ReleaseInfo)
    case noReleasesPublished(current: AppVersion)
}

enum UpdateError: LocalizedError, Sendable {
    case invalidResponse
    case rateLimited
    case httpStatus(Int)
    case invalidReleasePayload
    case noZipAsset
    case checksumMismatch
    case extractionFailed
    case bundleNotFound
    case invalidBundleIdentifier(String)
    case invalidSignature
    case versionMismatch(found: String, expected: AppVersion)
    case needsNewerMacOS(String)
    case notRunningFromAppBundle
    case movedWhileOpen
    case mustMoveToApplications
    case applicationsNotWritable

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Could not read GitHub's response."
        case .rateLimited:
            return "GitHub rate limit reached. Try again later."
        case .httpStatus(let code):
            return "GitHub returned HTTP \(code)."
        case .invalidReleasePayload:
            return "The latest GitHub release metadata could not be read."
        case .noZipAsset:
            return "The latest release has no .zip app archive attached."
        case .checksumMismatch:
            return "The downloaded archive failed SHA-256 verification."
        case .extractionFailed:
            return "Could not unpack the downloaded update archive."
        case .bundleNotFound:
            return "No Coco.app bundle was found inside the downloaded archive."
        case .invalidBundleIdentifier(let found):
            return "Unexpected bundle identifier (\(found))."
        case .invalidSignature:
            return "The downloaded Coco.app failed signature verification."
        case .versionMismatch(let found, let expected):
            return "The downloaded Coco.app is version \(found), not \(expected)."
        case .needsNewerMacOS(let version):
            return "The new Coco needs macOS \(version)."
        case .notRunningFromAppBundle:
            return "Updates can only be installed when Coco is running as an .app bundle."
        case .movedWhileOpen:
            return "Coco was moved while she was open. Quit her and open her again."
        case .mustMoveToApplications:
            return "Quit Coco and move her to Applications."
        case .applicationsNotWritable:
            return "This account can't change Applications."
        }
    }
}

/// An update that could not be installed. Kept in the saved state, so that Settings can still
/// say so after a restart, until an update works or there is none left to install.
struct UpdateProblem: Codable, Equatable, Sendable {
    let version: String
    let message: String
    /// Until then background checks leave this version alone, or Coco would quit and fail
    /// again at every check. Nil when trying again costs nothing: the network dropped.
    let retryAfter: Date?

    init(version: AppVersion, message: String, retryAfter: Date?) {
        self.version = version.description
        self.message = message
        self.retryAfter = retryAfter
    }

    init(version: AppVersion, error: Error, now: Date = Date()) {
        self.init(version: version,
                  message: "Update failed: \(error.localizedDescription)",
                  retryAfter: error is URLError ? nil : now + AppUpdater.periodicCheckInterval)
    }

    func holdsBack(_ candidate: AppVersion, now: Date = Date()) -> Bool {
        guard let retryAfter, AppVersion(version) == candidate else { return false }
        return now < retryAfter
    }

    func isSettled(by current: AppVersion) -> Bool {
        guard let failed = AppVersion(version) else { return true }
        return failed <= current
    }
}

/// Native macOS updater backed by public GitHub Releases (`paologiua/coco`).
///
/// Zero third-party frameworks, compatible with ad-hoc and self-signed code:
/// - Queries `/releases/latest` over HTTPS via `URLSession`.
/// - Verifies SHA-256 (when provided by GitHub), `CFBundleIdentifier`, and `codesign --verify --strict`.
/// - Swaps the running `.app` via a detached helper script, which puts the old one back if the
///   new one does not start.
@MainActor
final class AppUpdater {
    static let repository = "paologiua/coco"
    static let expectedBundleID = "com.paologiua.coco"
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/paologiua/coco/releases/latest")!
    static let initialCheckDelay: TimeInterval = 15
    nonisolated static let periodicCheckInterval: TimeInterval = 12 * 3600
    /// How often it is asked whether a check is due. A check that failed or had to be skipped
    /// is still due the next time, and so is one whose hour passed while the Mac slept.
    static let retryInterval: TimeInterval = 5 * 60

    let currentVersion: AppVersion
    /// Prevents nagging repeatedly in `.askBeforeUpdating` mode after the user clicks "Later".
    var skippedVersionThisSession: AppVersion?

    private var initialTimer: Timer?
    private var periodicTimer: Timer?
    /// The background check or download in flight, cancelled when the schedule stops.
    /// Updates the human asked for are not tracked here: changing the mode is no reason
    /// to abandon those.
    private var activeTask: Task<Void, Never>?
    /// When a background check last ran to its end.
    private var lastCompletedCheck: Date?
    /// A version whose install failed just before this launch, handed over by the swap script.
    let failedVersion: AppVersion?
    nonisolated static let failedUpdateFlag = "--update-failed"
    /// Followed by a file the swap script waits for: until it exists, the old Coco is kept.
    /// The script belongs to the version being replaced, so every release must honour this.
    nonisolated static let startedFlag = "--update-started"
    private var startedFile: URL?

    init(bundle: Bundle = .main, arguments: [String] = CommandLine.arguments) {
        self.failedVersion = Self.failedVersion(in: arguments)
        self.startedFile = Self.startedFile(in: arguments)
        let raw = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        self.currentVersion = AppVersion(raw) ?? .fallback
    }

    // MARK: - Scheduling

    func configureSchedule(mode: UpdateMode,
                           onBackgroundCheck: @escaping @MainActor () -> Void) {
        stopSchedule()
        guard mode != .manual else { return }

        let initial = Timer(timeInterval: Self.initialCheckDelay, repeats: false) { _ in
            MainActor.assumeIsolated { onBackgroundCheck() }
        }
        RunLoop.main.add(initial, forMode: .common)
        initialTimer = initial

        let periodic = Timer(timeInterval: Self.retryInterval, repeats: true) { _ in
            MainActor.assumeIsolated { onBackgroundCheck() }
        }
        periodic.tolerance = 30
        RunLoop.main.add(periodic, forMode: .common)
        periodicTimer = periodic
    }

    func trackBackgroundTask(_ task: Task<Void, Never>) { activeTask = task }
    /// The human has asked for what was running in the background.
    func untrackBackgroundTask() { activeTask = nil }

    var isCheckDue: Bool { Self.isCheckDue(last: lastCompletedCheck, now: Date()) }
    func noteCompletedCheck() { lastCompletedCheck = Date() }

    /// By the clock on the wall, which goes on while the Mac sleeps. A date in the future
    /// means the clock was set back.
    nonisolated static func isCheckDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now < last || now.timeIntervalSince(last) >= periodicCheckInterval
    }

    nonisolated static func failedVersion(in arguments: [String]) -> AppVersion? {
        value(of: failedUpdateFlag, in: arguments).flatMap { AppVersion($0) }
    }

    nonisolated static func startedFile(in arguments: [String]) -> URL? {
        value(of: startedFlag, in: arguments).map { URL(fileURLWithPath: $0) }
    }

    nonisolated private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let flag = arguments.firstIndex(of: flag),
              arguments.indices.contains(flag + 1) else { return nil }
        return arguments[flag + 1]
    }

    /// Tells the swap script that this Coco works and the old one can go.
    func confirmStarted() {
        guard let file = startedFile else { return }
        startedFile = nil
        try? Data().write(to: file, options: .withoutOverwriting)
    }

    // MARK: - Location

    /// Why Coco cannot replace herself where she is, if she cannot. Asked before downloading.
    var locationProblem: UpdateError? { Self.locationProblem(of: Bundle.main.bundleURL) }

    nonisolated static func locationProblem(of app: URL) -> UpdateError? {
        guard app.pathExtension == "app" else { return .notRunningFromAppBundle }
        // Opened straight from a download, macOS runs her from a read-only copy.
        if app.path.contains("/AppTranslocation/") { return .mustMoveToApplications }
        guard FileManager.default.fileExists(atPath: app.path) else { return .movedWhileOpen }
        let folder = app.deletingLastPathComponent().path
        guard !FileManager.default.isWritableFile(atPath: folder) else { return nil }
        return folder == "/Applications" ? .applicationsNotWritable : .mustMoveToApplications
    }

    /// Replacing Coco with one this Mac cannot open would leave it with none.
    nonisolated static func verifyMinimumSystem(
        _ minimum: String?,
        running: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) throws {
        guard let minimum else { return }
        let needed = minimum.split(separator: ".").map { Int($0) ?? 0 }
        let present = [running.majorVersion, running.minorVersion, running.patchVersion]
        if present.lexicographicallyPrecedes(needed + Array(repeating: 0, count: max(0, 3 - needed.count))) {
            throw UpdateError.needsNewerMacOS(minimum)
        }
    }

    /// A zip holding a different version than its tag would be installed, still look
    /// outdated, and be installed again on every launch.
    nonisolated static func verifyVersion(_ found: String?, matches expected: AppVersion) throws {
        guard let found, AppVersion(found) == expected else {
            throw UpdateError.versionMismatch(found: found ?? "unknown", expected: expected)
        }
    }

    func stopSchedule() {
        initialTimer?.invalidate()
        initialTimer = nil
        periodicTimer?.invalidate()
        periodicTimer = nil
        activeTask?.cancel()
        activeTask = nil
        lastCompletedCheck = nil
    }

    // MARK: - Check

    func checkForUpdates() async throws -> UpdateCheckResult {
        var request = URLRequest(url: Self.latestReleaseURL)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Coco/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            let release = try ReleaseInfo.parse(githubReleaseJSON: data)
            if release.version > currentVersion {
                return .updateAvailable(release)
            }
            return .upToDate(current: currentVersion)
        case 404:
            return .noReleasesPublished(current: currentVersion)
        case 403, 429:
            throw UpdateError.rateLimited
        default:
            throw UpdateError.httpStatus(http.statusCode)
        }
    }

    // MARK: - Download, Verify & Stage

    func downloadAndVerify(_ release: ReleaseInfo) async throws -> (appURL: URL, stagingDir: URL) {
        var request = URLRequest(url: release.downloadURL)
        request.timeoutInterval = 120
        request.setValue("Coco/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (downloadedTmp, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateError.invalidResponse
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CocoUpdate-\(UUID().uuidString)", isDirectory: true)
        let zipURL = stagingDir.appendingPathComponent(release.assetName)
        let unpackDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)

        try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: downloadedTmp, to: zipURL)

        let expectedDigest = release.sha256Digest
        let expectedBundleID = Self.expectedBundleID
        let expectedVersion = release.version

        do {
            let appURL = try await Task.detached(priority: .userInitiated) {
                if let expectedDigest {
                    let actual = try Self.sha256Hex(of: zipURL)
                    guard actual == expectedDigest else {
                        throw UpdateError.checksumMismatch
                    }
                }

                // Unpack with ditto so resource forks, permissions and symlinks stay intact.
                guard Self.runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpackDir.path]) == 0 else {
                    throw UpdateError.extractionFailed
                }

                guard let extractedApp = Self.locateAppBundle(in: unpackDir) else {
                    throw UpdateError.bundleNotFound
                }

                guard let info = Bundle(url: extractedApp)?.infoDictionary,
                      let bundleID = info["CFBundleIdentifier"] as? String
                else {
                    throw UpdateError.invalidBundleIdentifier("missing")
                }
                guard bundleID == expectedBundleID else {
                    throw UpdateError.invalidBundleIdentifier(bundleID)
                }
                try Self.verifyVersion(info["CFBundleShortVersionString"] as? String,
                                       matches: expectedVersion)
                try Self.verifyMinimumSystem(info["LSMinimumSystemVersion"] as? String)

                guard Self.isSignedByUs(extractedApp) else {
                    throw UpdateError.invalidSignature
                }

                return extractedApp
            }.value

            return (appURL, stagingDir)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }
    }

    // MARK: - Atomic Install & Relaunch

    /// Waits for Coco to quit, swaps the bundle and opens the new one. The old one is kept
    /// until the new one says that it has started, and is put back and reopened if it does
    /// not: she has already quit, and nothing else would bring her back.
    ///
    /// `$6` and `$7` are how many fifths of a second to wait for the old one to quit and for
    /// the new one to start.
    nonisolated static let swapScript = """
    PID="$1"
    TARGET="$2"
    NEW_APP="$3"
    STAGING="$4"
    VERSION="$5"
    QUIT_TICKS="${6:-75}"
    START_TICKS="${7:-300}"
    # Hidden, and never the same twice: one that cannot be deleted must not be in the way of
    # the next update.
    OLD="$(dirname "$TARGET")/.$(basename "$TARGET").old-"
    BACKUP="${OLD}$$-$(date +%s)"
    STARTED="$STAGING/started"

    give_up() {
      rm -rf "$STAGING"
      open "$TARGET" --args \(failedUpdateFlag) "$VERSION"
      exit 1
    }

    put_back() {
      mv "$TARGET" "$STAGING/broken" 2>/dev/null || rm -rf "$TARGET"
      # Onto a folder that is still there, mv would put her inside it.
      [ -e "$TARGET" ] || mv "$BACKUP" "$TARGET"
      give_up
    }

    identity() { ps -p "$PID" -o lstart=,comm= 2>/dev/null; }

    wait_for_quit() {
      i=0
      while kill -0 "$PID" 2>/dev/null; do
        [ "$i" -ge "$1" ] && return 1
        sleep 0.2
        i=$((i + 1))
      done
    }

    # She has saved everything before this script was started, so one that hangs while quitting
    # can be killed. Not a process that has only taken over her number.
    COCO="$(identity)"
    if ! wait_for_quit "$QUIT_TICKS" && [ "$(identity)" = "$COCO" ]; then
      kill "$PID" 2>/dev/null
      if ! wait_for_quit 15; then
        kill -9 "$PID" 2>/dev/null
        # Two of her would write over each other's state.
        wait_for_quit 15 || { rm -rf "$STAGING"; exit 1; }
      fi
    fi

    mv "$TARGET" "$BACKUP" || give_up
    mv "$NEW_APP" "$TARGET" || put_back

    open -n "$TARGET" --args \(startedFlag) "$STARTED" || put_back
    i=0
    while [ ! -e "$STARTED" ]; do
      if [ "$i" -ge "$START_TICKS" ]; then
        # Slow is not broken.
        ps -axo comm= | grep -Fxq "$TARGET/Contents/MacOS/Coco" && break
        put_back
      fi
      sleep 0.2
      i=$((i + 1))
    done

    # Older leftovers too, among them the name that earlier versions used.
    rm -rf "$OLD"* "${TARGET}.old" "$STAGING"
    exit 0
    """

    func installAndRelaunch(stagedApp: URL,
                            stagingDir: URL,
                            version: AppVersion,
                            beforeTerminate: () -> Void) throws {
        let targetApp = Bundle.main.bundleURL
        // Asked again: the download took a while.
        if let problem = locationProblem {
            try? FileManager.default.removeItem(at: stagingDir)
            throw problem
        }

        // Persist Coco's state right before terminating so nothing is lost across the restart.
        beforeTerminate()

        let pid = ProcessInfo.processInfo.processIdentifier
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", Self.swapScript, "coco-updater",
                            String(pid), targetApp.path, stagedApp.path, stagingDir.path,
                            version.description]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()

        NSApp.terminate(nil)
    }

    // MARK: - Helpers (nonisolated for background verification)

    nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-1 of the certificate every release is signed with, the same as in `build-app.sh`.
    /// Whoever has this version accepts no other: a new certificate must first be let in by a
    /// release signed with this one.
    nonisolated static let signer = "3EDBB2BBB901C6108B3AF55844324993E63E9825"

    /// Intact, and signed by us. Intact alone is true of anybody's signature.
    nonisolated static func isSignedByUs(_ app: URL) -> Bool {
        runProcess("/usr/bin/codesign", ["--verify", "--strict",
                                         "-R=certificate leaf = H\"\(signer)\"", app.path]) == 0
    }

    nonisolated private static func runProcess(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    nonisolated private static func locateAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let top = try? fm.contentsOfDirectory(at: directory,
                                                    includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles]) else { return nil }
        if let direct = top.first(where: { $0.lastPathComponent == "Coco.app" }) {
            return direct
        }
        if let anyApp = top.first(where: { $0.pathExtension == "app" }) {
            return anyApp
        }
        // Also support archives that wrap Coco.app inside one top-level folder.
        for item in top {
            if let nested = try? fm.contentsOfDirectory(at: item,
                                                        includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]),
               let found = nested.first(where: { $0.lastPathComponent == "Coco.app" || $0.pathExtension == "app" }) {
                return found
            }
        }
        return nil
    }
}
