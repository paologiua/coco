import AppKit
import Testing
@testable import Coco

@MainActor
@Suite struct PacketTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("coco-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("contents of \(name)".utf8).write(to: url)
        return url
    }

    private func canonical(_ urls: [URL]) -> [String] { urls.map { $0.resolvingSymlinksInPath().path } }

    @Test func sheKeepsOnlyAReferenceAndFindsAFileThatWasRenamed() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try file("report.txt", in: folder)
        let packet = try #require(Packet(files: [original]))
        #expect(packet.items.map(\.name) == ["report.txt"])
        #expect(try Data(contentsOf: original) == Data("contents of report.txt".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["report.txt"])

        let moved = folder.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: original, to: moved)
        #expect(canonical(packet.locate()) == canonical([moved]))

        try FileManager.default.removeItem(at: moved)
        #expect(packet.locate().isEmpty)
    }

    @Test func onlyADeletedFileIsGoneNotOneOnAnAbsentDisk() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try file("a.txt", in: folder)
        let deleted = try #require(Packet(files: [a]))
        #expect(!deleted.isGone)
        try FileManager.default.removeItem(at: a)
        #expect(deleted.isGone)

        func saved(_ item: [String: Any]) throws -> Packet {
            let json = try JSONSerialization.data(withJSONObject: ["items": [item]])
            return try JSONDecoder().decode(Packet.self, from: json)
        }
        let absent = "/Volumes/coco-\(UUID().uuidString)/a.txt"
        #expect(try !saved(["path": absent]).isGone)
        #expect(try !saved(["path": absent, "identity": ["volume": UUID().uuidString, "number": 5]]).isGone)
        #expect(try saved(["path": a.path]).isGone)
    }

    @Test func filesArePassedOnOnlyFromFoldersSheMayRead() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = try file("a.txt", in: folder)
        #expect(FolderAccess().allows([kept], within: 5) == [true])
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #expect(FolderAccess().allows([kept], within: 5) == [false])
    }

    @Test func aFolderSheMayNotReadDoesNotHoldBackTheOthers() throws {
        let open = try folder(), closed = try folder()
        defer { for url in [open, closed] { try? FileManager.default.removeItem(at: url) } }
        let a = try file("a.txt", in: open), b = try file("b.txt", in: closed)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }
        let access = FolderAccess()
        #expect(access.allows([b, a, b], within: 5) == [false, true, false])
        #expect(access.allows([a], within: 5) == [true], "and she can be asked again")
    }

    @Test func aFileInTheTrashIsNoLongerInThePacket() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let trash = folder.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let a = try file("a.txt", in: folder), b = try file("b.txt", in: folder)
        let packet = try #require(Packet(files: [a, b]))
        try FileManager.default.moveItem(at: a, to: trash.appendingPathComponent("a.txt"))
        #expect(canonical(packet.locate()) == canonical([b]))
        #expect(!packet.isGone)
        try FileManager.default.moveItem(at: b, to: trash.appendingPathComponent("b.txt"))
        #expect(packet.isGone)
    }

    /// It used to take time with the square of their number: seconds for a few hundred.
    @Test func manyFilesAtOnceAreTakenQuickly() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try (0..<500).map { try file("\($0).txt", in: folder) }
        var packet: Packet?
        let time = ContinuousClock().measure {
            packet = Packet(files: files)
            packet?.add(files)
        }
        #expect(packet?.items.count == 500)
        #expect(time < .seconds(2), "\(time)")
    }

    @Test func theSameFileTwiceIsOneAndSomethingThatIsNoFileIsNone() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try file("a.txt", in: folder), b = try file("b.txt", in: folder)
        var packet = try #require(Packet(files: [a, a]))
        #expect(packet.items.count == 1)
        packet.add([b, a])
        #expect(packet.items.map(\.name) == ["a.txt", "b.txt"])
        #expect(packet.items.count == 2)
        #expect(Packet(files: [URL(string: "https://example.com")!]) == nil)
        // One of them goes missing: the other is still handed over.
        try FileManager.default.removeItem(at: a)
        #expect(canonical(packet.locate()) == canonical([b]))
    }

    @Test func aNewFileUnderAnOldNameIsAnotherFile() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = try file("report.txt", in: folder)
        var packet = try #require(Packet(files: [report]))
        let old = folder.appendingPathComponent("old.txt")
        try FileManager.default.moveItem(at: report, to: old)
        _ = try file("report.txt", in: folder)
        #expect(canonical(packet.locate()) == canonical([old]), "not the one that took its name")

        packet.add([old])
        #expect(packet.items.count == 1, "the same file, renamed")
        packet.add([report])
        #expect(canonical(packet.locate()) == canonical([old, report]))
    }

    @Test func aFileSavedOverIsStillTheSameOne() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = try file("report.txt", in: folder)
        var packet = try #require(Packet(files: [report]))
        try Data("a new version".utf8).write(to: report, options: .atomic)
        #expect(canonical(packet.locate()) == canonical([report]))
        packet.add([report])
        #expect(packet.items.count == 1)
    }

    @Test func aPacketSavedWithoutIdentitiesStillLoads() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = try file("report.txt", in: folder)
        let json = try JSONSerialization.data(withJSONObject: ["items": [["path": report.path]]])
        var packet = try JSONDecoder().decode(Packet.self, from: json)
        #expect(canonical(packet.locate()) == canonical([report]))
        packet.add([report])
        #expect(packet.items.count == 1)
    }

    @Test func onlyWhatWasCarriedLeavesThePacket() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try file("a.txt", in: folder), b = try file("b.txt", in: folder)
        let packet = try #require(Packet(files: [a, b]))
        try FileManager.default.removeItem(at: b)
        let carried = packet.find().map(\.item)
        #expect(carried.map(\.name) == ["a.txt"])
        #expect(packet.removing(carried)?.items.map(\.name) == ["b.txt"])
        #expect(packet.removing(packet.items) == nil)
    }

    @Test func aFileIsTakenOnlyOverHer() {
        let catcher = FileCatcher(), bird = CGRect(x: -5000, y: -5000, width: 170, height: 150)
        defer { catcher.hide() }
        catcher.canTake = { true }
        let near = CGPoint(x: bird.maxX + 100, y: bird.midY), over = CGPoint(x: bird.midX, y: bird.midY)
        for x in [0.0, 10, 10] {
            catcher.update(buttonDown: true, mouse: CGPoint(x: near.x + x, y: near.y), bird: bird,
                           reach: 320, mine: false)
        }
        #expect(catcher.sensor.phase == .moving)
        for _ in 0..<3 { #expect(catcher.answer(ofFiles: true, at: near, allowed: .every) == []) }
        #expect(catcher.isFileComing)
        #expect(catcher.answer(ofFiles: true, at: over, allowed: .every) == .copy)
        catcher.canTake = { false }
        #expect(catcher.answer(ofFiles: true, at: over, allowed: .every) == [])
    }

    @Test func thePacketSurvivesARestartAndAnOlderStateFileStillLoads() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Store(directory: folder)
        var state = SavedState.fresh()
        store.save(state)
        #expect(try !String(contentsOf: store.url, encoding: .utf8).contains("packet"))
        #expect(store.load().packet == nil)

        state.packet = Packet(files: [try file("a.txt", in: folder)])
        store.save(state)
        #expect(store.load().packet == state.packet)
        #expect(state.startedOver().packet == nil)
    }

    @Test func onlyAFileBeingDraggedIsAFile() {
        var sensor = FileDragSensor()
        func see(_ down: Bool, _ x: Double, mine: Bool = false) -> FileDragSensor.Phase {
            sensor.update(buttonDown: down, mouse: CGPoint(x: x, y: 0), mine: mine)
            return sensor.phase
        }
        #expect(see(true, 0) == .pressed(at: .zero))
        #expect(see(true, 3) == .pressed(at: .zero), "a click that wobbles")
        #expect(see(true, 9) == .moving)
        sensor.sawDrag(ofFiles: true)
        #expect(see(true, 50) == .file)
        #expect(see(false, 50) == .idle)

        _ = see(true, 0); _ = see(true, 9)
        sensor.sawDrag(ofFiles: false)
        #expect(see(true, 50) == .dismissed, "text")
        #expect(see(false, 50) == .idle)

        // Carrying Coco herself, or taking the packet from her.
        #expect(see(true, 0, mine: true) == .dismissed)
        #expect(see(true, 50) == .dismissed)
        sensor.sawDrag(ofFiles: true)
        #expect(sensor.phase == .dismissed)
    }

    @Test func droppingOnHerNeverMovesTheOriginal() {
        #expect(FileCatcher.operation(allowedBy: .every) == .copy)
        #expect(FileCatcher.operation(allowedBy: [.link, .generic, .move]) == .generic)
        #expect(FileCatcher.operation(allowedBy: [.move, .delete]) == [])
    }

    @Test func thePacketHangsByHerHeadAndNeverGoesThroughTheGround() throws {
        let floor = Double(Canvas.height - Canvas.floorMargin)
        func hat(_ x: Double, _ y: Double, _ rotation: Double) -> HatTransform {
            HatTransform(visible: true, layer: .above, x: x, y: y, rotation: rotation, flipX: false,
                         scaleX: 0.68, scaleY: 0.68, skewX: 0, clipBottom: 0)
        }
        let drawn = CGRect(x: 60, y: 70, width: 86, height: 72)
        let upright = PacketArt.rect(hat: hat(130, 78, -14), drawn: drawn, onGround: false)
        #expect(upright.minX > 130 && upright.minY > 90 && upright.maxY < floor)
        #expect(PacketArt.rect(hat: hat(130, 130, 90), drawn: drawn, onGround: false).maxY <= floor)
        #expect(PacketArt.rect(hat: nil, drawn: drawn, onGround: false).midX > 140)
        #expect(Double(PacketArt.rect(hat: nil, drawn: drawn, onGround: true).maxY) == floor)
        #expect(Set(PacketArt.rows.map(\.count)).count == 1)
    }

    /// The packet is hers to be taken from, on whichever side she faces, and only there.
    @Test func theViewFindsThePacketOnTheSideSheFaces() {
        let scale = 1.25
        let view = SpriteView(frame: CGRect(x: 0, y: 0, width: 260, height: 261))
        view.scale = scale
        #expect(!view.isOnPacket(NSPoint(x: 200, y: 180)))
        view.packetRect = CGRect(x: 140, y: 100, width: 22, height: 20)
        let y = (110.0 + Double(Canvas.particleHeadroom)) * scale
        let right = NSPoint(x: 151 * scale, y: y), left = NSPoint(x: (208 - 151) * scale, y: y)
        #expect(view.isOnPacket(right) && !view.isOnPacket(left))
        view.facingRight = false
        #expect(view.isOnPacket(left) && !view.isOnPacket(right))
    }

    /// The packet is not in the way: a click is a pet, and a press that lasts picks her up.
    @Test func aShortPressIsAClickAndALongOnePicksHerUp() async throws {
        let view = SpriteView(frame: CGRect(x: 0, y: 0, width: 260, height: 261))
        var carried = 0, releases: [Bool] = []
        view.onDragTo = { _ in carried += 1 }
        view.onRelease = { releases.append($0) }
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: 0, context: nil, eventNumber: 0,
                                            clickCount: 1, pressure: 1))
        }
        let pastHold = Duration.seconds(SpriteView.holdDelay + 0.2)
        view.mouseDown(with: try mouse(.leftMouseDown))
        view.mouseUp(with: try mouse(.leftMouseUp))
        try await Task.sleep(for: pastHold)
        #expect(carried == 0 && releases == [true])

        view.mouseDown(with: try mouse(.leftMouseDown))
        try await Task.sleep(for: pastHold)
        #expect(carried == 1, "picked up without moving the pointer")
        view.mouseUp(with: try mouse(.leftMouseUp))
        #expect(releases == [true, false])

        // Released where the app could not see it: a late `mouseUp` means nothing any more.
        view.mouseDown(with: try mouse(.leftMouseDown))
        #expect(!view.abandonPress())
        view.mouseUp(with: try mouse(.leftMouseUp))
        try await Task.sleep(for: pastHold)
        #expect(carried == 1 && releases.count == 2)
    }

    @MainActor
    @Test func aDoubleOrRightClickDismissesThePacketAndASingleOneShowsIt() async throws {
        let view = SpriteView(frame: CGRect(x: 0, y: 0, width: 260, height: 261))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.scale = 1
        view.packetRect = CGRect(x: 40, y: 40, width: 22, height: 20)
        var shown = 0, dismissed = 0
        view.onPacketClick = { shown += 1 }
        view.onPacketDismissed = { dismissed += 1 }
        let x = view.facingRight ? 50.0 : Double(Canvas.width) - 50
        let place = view.convert(CGPoint(x: x, y: 50 + Double(Canvas.particleHeadroom)), to: nil)
        func event(_ type: NSEvent.EventType, _ count: Int, at point: CGPoint? = nil) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point ?? place, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: count, pressure: 1))
        }
        func click(_ count: Int) throws {
            view.mouseDown(with: try event(.leftMouseDown, count))
            view.mouseUp(with: try event(.leftMouseUp, count))
        }
        let wait = Duration.seconds(NSEvent.doubleClickInterval + 0.2)

        try click(1)
        try click(2)
        try await Task.sleep(for: wait)
        #expect(shown == 0 && dismissed == 1)

        try click(1)
        try await Task.sleep(for: wait)
        #expect(shown == 1 && dismissed == 1)

        view.rightMouseDown(with: try event(.rightMouseDown, 1))
        #expect(shown == 1 && dismissed == 2)
    }

    /// Dropped back on her, the drag ends as accepted, and yet the packet stays.
    @MainActor
    @Test func aPacketDroppedBackOnHerStays() {
        let view = SpriteView(frame: CGRect(x: 0, y: 0, width: 260, height: 261))
        let item = Packet.Item(url: URL(fileURLWithPath: "/tmp/a"))
        var taken: [[Packet.Item]] = []
        view.onHandedOver = { taken.append($0) }
        let session = NSDraggingSession()
        #expect(view.draggingSession(session, sourceOperationMaskFor: .withinApplication) == .copy)
        view.carry([item], in: session)
        view.cameBack = true
        view.draggingSession(session, endedAt: .zero, operation: .copy)
        view.cameBack = false
        view.carry([item], in: session)
        view.draggingSession(session, endedAt: .zero, operation: .move)
        view.carry([item], in: session)
        view.draggingSession(session, endedAt: .zero, operation: [])
        #expect(taken == [[], [item], []])

        let catcher = FileCatcher(), bird = CGRect(x: -5000, y: -5000, width: 170, height: 150)
        catcher.update(buttonDown: true, mouse: .zero, bird: bird, reach: 320, mine: true, returning: true)
        #expect(catcher.isReturning && !catcher.isFileComing)
        catcher.update(buttonDown: false, mouse: .zero, bird: bird, reach: 320, mine: false)
        #expect(!catcher.isReturning)
        catcher.hide()
    }

    @MainActor
    @Test func aHandedOverFileCarriesFindersOwnMark() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = try file("a b.txt", in: folder)
        let item = SpriteView.pasteboardItem(for: kept)
        #expect(item.string(forType: .fileURL) == kept.absoluteString)
        #expect(item.string(forType: SpriteView.finderNode)?.hasPrefix("file:///.file/id=") == true)
    }
}
