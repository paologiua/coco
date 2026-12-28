// Draws Assets/Changelog/source/changelog.html into Assets/Changelog/changelog.png, at two
// pixels per point. Run it from the repo root, on a Retina screen, after editing the page:
//
//     swift scripts/render-changelog.swift
//
// It also prints where the close button is, for `ChangelogCard.closeBox` in Changelog.swift.
import AppKit
import WebKit

@MainActor
final class Renderer: NSObject, WKNavigationDelegate {
    static let width = 980.0
    let folder = URL(fileURLWithPath: "Assets/Changelog", isDirectory: true)
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: Renderer.width, height: 860))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Renderer.width, height: 860),
                          styleMask: .borderless, backing: .buffered, defer: false)

    func start() {
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        window.contentView = web
        let source = folder.appendingPathComponent("source", isDirectory: true)
        web.loadFileURL(source.appendingPathComponent("changelog.html"), allowingReadAccessTo: source)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do { try await render() } catch { fail("\(error)") }
            exit(0)
        }
    }

    func render() async throws {
        let result = try await web.callAsyncJavaScript("""
            await document.fonts.load("20px VT323");
            await document.fonts.ready;
            await Promise.all([...document.images].map(i => i.decode()));
            const card = document.querySelector("main").getBoundingClientRect();
            const b = document.querySelector("button").getBoundingClientRect();
            return [card.width, card.height, b.x, b.y, b.width, b.height,
                    document.fonts.check("20px VT323") ? 1 : 0];
            """, contentWorld: .page)
        guard let n = result as? [Double], n.count == 7, n[6] == 1 else { fail("page not ready") }
        let height = n[1].rounded(.up)
        web.frame.size.height = height
        let shot = WKSnapshotConfiguration()
        shot.rect = NSRect(x: 0, y: 0, width: Self.width, height: height)
        let image = try await web.takeSnapshot(configuration: shot)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width == Int(Self.width) * 2,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else { fail("not drawn at 2x: is this a Retina screen?") }
        try png.write(to: folder.appendingPathComponent("changelog.png"))
        print("card \(n[0]) x \(n[1]), close button x \(n[2]) y \(n[3]) \(n[4]) x \(n[5])")
        print("image \(cg.width) x \(cg.height), \(png.count) bytes")
    }

    func fail(_ why: String) -> Never {
        FileHandle.standardError.write(Data("FATAL: \(why)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let renderer = MainActor.assumeIsolated { Renderer() }
MainActor.assumeIsolated { renderer.start() }
app.run()
