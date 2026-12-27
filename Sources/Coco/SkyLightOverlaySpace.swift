import AppKit
import CoreGraphics

/// Manages a shared private SkyLight overlay Space above normal/full-screen Spaces (and
/// below the macOS Lock Screen) so `CocoPanel` — along with any transient interaction
/// props (`InteractionWindow`, `BirthdayLetter`) that layer relative to her — stays
/// visually fixed on the glass while desktops slide underneath.
///
/// Keeping Coco and her auxiliary panels in the same overlay Space preserves relative
/// `NSWindow.Level` Z-ordering (food/berry clicks above Coco, hoop front/back depth,
/// birthday letter above Coco).
///
/// All symbols are resolved dynamically at runtime; if any symbol is unavailable on a
/// future macOS release, `attach(_:)` returns `false` and the caller falls back cleanly
/// to standard AppKit collection behaviour.
@MainActor
final class SkyLightOverlaySpace {
    static let shared = SkyLightOverlaySpace()

    /// Absolute Space level above user desktops (0) and full-screen transitions, while
    /// remaining strictly below SecurityAgent (200) and the Lock Screen (300).
    private static let overlayAbsoluteLevel: Int32 = 100
    /// `kCGSSpaceIncludesCurrent | kCGSSpaceIncludesOthers | kCGSSpaceIncludesUser`
    private static let allSpacesMask: Int32 = 7

    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias SpaceCreateFn = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SpaceSetLevelFn = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpacesFn = @convention(c) (Int32, CFArray) -> Void
    private typealias HideSpacesFn = @convention(c) (Int32, CFArray) -> Void
    private typealias MoveWindowsFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias RemoveWindowsFn = @convention(c) (Int32, CFArray, CFArray) -> Void
    private typealias SpaceDestroyFn = @convention(c) (Int32, UInt64) -> Int32

    private struct Symbols {
        let mainConn: MainConnFn
        let createSpace: SpaceCreateFn
        let setLevel: SpaceSetLevelFn
        let showSpaces: ShowSpacesFn
        let hideSpaces: HideSpacesFn
        let moveWindows: MoveWindowsFn
        let removeWindows: RemoveWindowsFn
        let destroySpace: SpaceDestroyFn
    }

    private static let symbols: Symbols? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let sMain = dlsym(handle, "SLSMainConnectionID"),
              let sCreate = dlsym(handle, "SLSSpaceCreate"),
              let sLevel = dlsym(handle, "SLSSpaceSetAbsoluteLevel"),
              let sShow = dlsym(handle, "SLSShowSpaces"),
              let sHide = dlsym(handle, "SLSHideSpaces"),
              let sMove = dlsym(handle, "SLSSpaceAddWindowsAndRemoveFromSpaces"),
              let sRemove = dlsym(handle, "SLSRemoveWindowsFromSpaces"),
              let sDestroy = dlsym(handle, "SLSSpaceDestroy") else {
            return nil
        }
        return Symbols(
            mainConn: unsafeBitCast(sMain, to: MainConnFn.self),
            createSpace: unsafeBitCast(sCreate, to: SpaceCreateFn.self),
            setLevel: unsafeBitCast(sLevel, to: SpaceSetLevelFn.self),
            showSpaces: unsafeBitCast(sShow, to: ShowSpacesFn.self),
            hideSpaces: unsafeBitCast(sHide, to: HideSpacesFn.self),
            moveWindows: unsafeBitCast(sMove, to: MoveWindowsFn.self),
            removeWindows: unsafeBitCast(sRemove, to: RemoveWindowsFn.self),
            destroySpace: unsafeBitCast(sDestroy, to: SpaceDestroyFn.self)
        )
    }()

    private var connectionID: Int32 = 0
    private var spaceID: UInt64?
    private var attachedWindowNumbers: Set<Int> = []

    var isActive: Bool { spaceID != nil }

    /// Attach `window` to the persistent overlay Space (creating it lazily if needed).
    /// Returns `true` when attached to the SkyLight overlay, or `false` if unavailable.
    @discardableResult
    func attach(_ window: NSWindow) -> Bool {
        guard let syms = Self.symbols, window.windowNumber > 0 else { return false }
        let cid = syms.mainConn()
        let sid: UInt64
        if let existing = spaceID {
            sid = existing
        } else {
            let created = syms.createSpace(cid, 1, nil)
            guard created != 0 else { return false }
            _ = syms.setLevel(cid, created, Self.overlayAbsoluteLevel)
            syms.showSpaces(cid, [NSNumber(value: created)] as CFArray)
            connectionID = cid
            spaceID = created
            sid = created
        }

        let num = window.windowNumber
        let windows = [NSNumber(value: num)] as CFArray
        syms.moveWindows(cid, sid, windows, Self.allSpacesMask)
        attachedWindowNumbers.insert(num)
        return true
    }

    /// Attach an auxiliary window (food, hoop, berry, birthday letter) ONLY while the
    /// overlay Space is active so its `NSWindow.Level` layers properly against `CocoPanel`.
    func attachIfActive(_ window: NSWindow) {
        guard isActive else { return }
        window.collectionBehavior = CocoPanel.pinnedOverlay
        _ = attach(window)
    }

    /// Detach a single window from the overlay Space. Tears down the Space automatically
    /// once no windows remain attached so no orphaned Space leaks in WindowServer.
    func detach(_ window: NSWindow?) {
        guard let syms = Self.symbols, let sid = spaceID else { return }
        let cid = connectionID != 0 ? connectionID : syms.mainConn()
        let spaces = [NSNumber(value: sid)] as CFArray
        if let window, window.windowNumber > 0 {
            let num = window.windowNumber
            let windows = [NSNumber(value: num)] as CFArray
            syms.removeWindows(cid, windows, spaces)
            attachedWindowNumbers.remove(num)
        }
        if attachedWindowNumbers.isEmpty {
            syms.hideSpaces(cid, spaces)
            _ = syms.destroySpace(cid, sid)
            spaceID = nil
        }
    }
}
