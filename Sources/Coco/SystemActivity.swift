import CoreAudio
import CoreMediaIO
import Foundation

/// A signal that has to hold for a while before it is believed, in either direction.
struct Sustained {
    let onAfter: Double
    let offAfter: Double
    private(set) var isOn = false
    /// When the raw signal began to disagree with `isOn`.
    private var changedAt: Double?

    init(onAfter: Double, offAfter: Double) {
        self.onAfter = onAfter
        self.offAfter = offAfter
    }

    mutating func update(_ raw: Bool, at time: Double) {
        guard raw != isOn else {
            changedAt = nil
            return
        }
        let since = changedAt ?? time
        changedAt = since
        if time - since >= (raw ? onAfter : offAfter) {
            isOn = raw
            changedAt = nil
        }
    }
}

/// What the Mac is doing that Coco reacts to: playing sound, or using a camera.
///
/// Only asks whether devices are in use, never for what passes through them, so macOS
/// has no permission to ask for.
@MainActor
final class SystemActivity {
    /// Long enough to let alerts and notification sounds go by.
    private var music = Sustained(onAfter: 3, offAfter: 0)
    /// Applications switch the camera off and on again as a call begins.
    private var camera = Sustained(onAfter: 2, offAfter: 5)
    private var isReading = false
    private var watchesMusic = false
    private var watchesCamera = false

    var isMusicPlaying: Bool { watchesMusic && music.isOn }
    var isCameraOn: Bool { watchesCamera && camera.isOn }

    /// Off the main thread: the first question to CoreMediaIO loads every camera driver.
    private let queue = DispatchQueue(label: "coco.system-activity", qos: .utility)

    /// Meant to be called about once a second. The answer is there by the next call.
    /// What is not watched is not asked about at all.
    func refresh(watchMusic: Bool, watchCamera: Bool) {
        if !watchMusic { music = Sustained(onAfter: music.onAfter, offAfter: music.offAfter) }
        if !watchCamera { camera = Sustained(onAfter: camera.onAfter, offAfter: camera.offAfter) }
        watchesMusic = watchMusic
        watchesCamera = watchCamera
        guard watchMusic || watchCamera, !isReading else { return }
        isReading = true
        queue.async {
            let playing = watchMusic && Self.isSoundPlaying()
            let filming = watchCamera && Self.isAnyCameraRunning()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let time = ProcessInfo.processInfo.systemUptime
                    self.isReading = false
                    if self.watchesMusic { self.music.update(playing, at: time) }
                    if self.watchesCamera { self.camera.update(filming, at: time) }
                }
            }
        }
    }

    // MARK: - CoreAudio

    struct AudioProcess: Sendable {
        let records: Bool
        let plays: Bool
        let bundleID: String?

        init(records: Bool, plays: Bool, bundleID: String? = nil) {
            self.records = records
            self.plays = plays
            self.bundleID = bundleID
        }
    }

    /// Processes that keep a CoreAudio output stream open in silence, so they do not
    /// count as music on their own.
    nonisolated static let ignoredOutputBundleIDs: Set<String> = [
        // iOS Simulator's system sound daemon holds output open while idle.
        "systemsoundserver-simd",
    ]

    /// Sound is going out and it is not a call: an application that is recording and playing
    /// at once is somebody talking, and she does not dance to that.
    nonisolated private static func isSoundPlaying() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let output = audioValue(system, kAudioHardwarePropertyDefaultOutputDevice),
              output != kAudioObjectUnknown,
              audioValue(output, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
        else { return false }
        return isMusic(audioProcesses().map { process in
            let records = audioValue(process, kAudioProcessPropertyIsRunningInput) == 1
            let plays = audioValue(process, kAudioProcessPropertyIsRunningOutput) == 1
            let bundleID = plays ? audioString(process, kAudioProcessPropertyBundleID) : nil
            return AudioProcess(records: records, plays: plays, bundleID: bundleID)
        })
    }

    /// Somebody has to be playing: a headset is one device both ways, and runs while it only
    /// records.
    nonisolated static func isMusic(_ processes: [AudioProcess]) -> Bool {
        let playsMusic = processes.contains { process in
            guard process.plays else { return false }
            guard let id = process.bundleID else { return true }
            return !ignoredOutputBundleIDs.contains(id)
        }
        return playsMusic && !processes.contains { $0.records && $0.plays }
    }

    nonisolated private static func audioAddress(
        _ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated private static func audioValue(_ object: AudioObjectID,
                                               _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = audioAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
        else { return nil }
        return value
    }

    nonisolated private static func audioString(_ object: AudioObjectID,
                                                _ selector: AudioObjectPropertySelector) -> String? {
        var address = audioAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let value
        else { return nil }
        return value.takeRetainedValue() as String
    }

    nonisolated private static func audioProcesses() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = audioAddress(kAudioHardwarePropertyProcessObjectList)
        let stride = MemoryLayout<AudioObjectID>.size
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
        else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr
        else { return [] }
        return Array(processes.prefix(Int(size) / stride))
    }

    // MARK: - CoreMediaIO

    nonisolated private static func isAnyCameraRunning() -> Bool {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = cameraAddress(kCMIOHardwarePropertyDevices)
        let stride = MemoryLayout<CMIOObjectID>.size
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
        else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / stride)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr
        else { return false }
        return devices.prefix(Int(used) / stride).contains { device in
            var address = cameraAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
            var running: UInt32 = 0
            var used: UInt32 = 0
            return CMIOObjectGetPropertyData(device, &address, 0, nil,
                                             UInt32(MemoryLayout<UInt32>.size),
                                             &used, &running) == noErr && running != 0
        }
    }

    nonisolated private static func cameraAddress(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
}
