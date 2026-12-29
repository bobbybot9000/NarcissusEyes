import AppKit
import AVFoundation
import ScreenCaptureKit
setvbuf(stdout, nil, _IONBF, 0)
var fails = 0
func ok(_ n: String, _ c: Bool, _ d: String = "") {
    if !c { fails += 1 }
    print("::\(c ? "notice" : "error") title=\(c ? "ok" : "FAIL")::\(n) \(d)")
}
func info(_ s: String) { print("::notice title=info::\(s)") }
func spin(_ t: Double) {
    let end = Date().addingTimeInterval(t)
    while Date() < end {
        if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
    }
}
func shot(_ n: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "shots/\(n).png"]
    try? p.run(); p.waitUntilExit()
}
func dark(_ on: Bool) { NSApp.appearance = NSAppearance(named: on ? .darkAqua : .aqua) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
info("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), screen \(NSScreen.main!.frame), camera auth \(AVCaptureDevice.authorizationStatus(for: .video).rawValue)")

// Shortcut: the part that could not be checked off a Mac
ok("key name for M", Shortcut.standard.keyName.lowercased() == "m", "'\(Shortcut.standard.keyName)'")
ok("display name", Shortcut.standard.displayName == "⌃⌘M", Shortcut.standard.displayName)
ok("arrow key refused", !Shortcut(keyCode: 123, modifiers: [.command]).isUsable, "'\(Shortcut(keyCode: 123, modifiers: [.command]).keyName)'")
let gs = GlobalShortcut()
ok("hot key registers", gs.set(.standard))

// Welcome, every step, light and dark
let w = WelcomeWindow(globalShortcut: gs)
for d in [false, true] {
    dark(d); let t = d ? "dark" : "light"
    w.go(to: .intro); w.show(); spin(2); shot("welcome-intro-\(t)"); info("intro \(w.window.frame.size)")
    w.go(to: .ready); spin(0.6); shot("welcome-ready-\(t)"); info("ready \(w.window.frame.size)")
    w.go(to: .denied); spin(0.6); shot("welcome-denied-\(t)"); info("denied \(w.window.frame.size)")
}
w.window.close()
let sw = ShortcutWindow(globalShortcut: gs); sw.show(); spin(0.6); shot("shortcut-window"); sw.window.close()

// The mirror itself, on real windows
let cam = CameraController(); let f = FaceWindow(cameraController: cam); let s = NSScreen.main!
f.panel.sharingType = .readOnly; f.showWindow(); spin(1.5)
ok("mirror docks top centre", abs(f.panel.frame.maxY - s.frame.maxY) < 0.5 && abs(f.panel.frame.midX - s.frame.midX) < 0.5 && f.panel.frame.size == NSSize(width: 140, height: 140), "\(f.panel.frame)")
f.setFeedState(.starting); f.faceView.setHovering(true); spin(0.6); shot("mirror-starting")
f.setFeedState(.accessDenied); f.faceView.setHovering(false); spin(0.6); shot("mirror-denied")
f.setFeedState(.stalled); spin(0.6); shot("mirror-stalled")
f.setFeedState(.running)
let ctx = CGContext(data: nil, width: 280, height: 280, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
for i in 0..<14 { ctx.setFillColor(NSColor(hue: CGFloat(i) / 14, saturation: 0.5, brightness: 0.9, alpha: 1).cgColor); ctx.fill(CGRect(x: i * 20, y: 0, width: 20, height: 280)) }
f.faceView.displayLayer.contents = ctx.makeImage()
f.faceView.setHovering(true); spin(0.6); shot("mirror-face-hover")
f.cropMode = .eyes; spin(1.5); shot("mirror-eyes-hover")
ok("eyes tray opens", f.panel.frame.height == 78, "\(f.panel.frame)")
f.faceView.setHovering(false); spin(1); ok("tray closes", f.panel.frame.height == 40, "\(f.panel.frame)"); shot("mirror-eyes")
f.setFeedState(.accessDenied); spin(0.5); shot("mirror-eyes-denied"); ok("fits a 185pt notch", f.faceView.statusView.stack.frame.width <= 170, "\(f.faceView.statusView.stack.frame.width)"); f.setFeedState(.running); f.faceView.displayLayer.contents = ctx.makeImage()
f.isTransparent = true; f.cropMode = .face; spin(1.5); shot("mirror-clear")
f.hideWindow(); spin(1.5); ok("hides", !f.panel.isVisible)
f.showWindow(); f.isTransparent = false; spin(1.5); ok("shows again", f.panel.isVisible && f.panel.frame.height == 140)

// Does macOS honour the "never in a screen share" flag here?
f.faceView.displayLayer.contents = ctx.makeImage()
f.panel.sharingType = .readOnly; spin(0.6); shot("share-allowed")
f.panel.sharingType = .none; spin(0.6); shot("share-hidden")
func pixel(_ n: String) -> NSColor? {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: "shots/\(n).png")), let r = NSBitmapImageRep(data: d) else { return nil }
    return r.colorAt(x: r.pixelsWide / 2 + 30, y: 60)?.usingColorSpace(.sRGB)
}
info("share pixel, allowed: \(String(describing: pixel("share-allowed"))) hidden: \(String(describing: pixel("share-hidden")))")
// The same question through ScreenCaptureKit, which call apps use
func sck(_ sharing: NSWindow.SharingType) -> String {
    f.panel.sharingType = sharing; spin(0.6)
    var out: String?
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, e in
        guard let c, let d = c.displays.first else { out = "no access: \(String(describing: e))"; return }
        let conf = SCStreamConfiguration(); conf.width = d.width; conf.height = d.height
        SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: conf) { i, e in
            guard let i else { out = "failed: \(String(describing: e))"; return }
            let r = NSBitmapImageRep(cgImage: i); let col = r.colorAt(x: r.pixelsWide / 2 + 30, y: 60)!.usingColorSpace(.sRGB)!
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "shots/sck-\(sharing == .none ? "hidden" : "allowed").png"))
            out = String(format: "rgb %.2f %.2f %.2f", col.redComponent, col.greenComponent, col.blueComponent)
        }
    }
    let end = Date().addingTimeInterval(8); while out == nil && Date() < end { spin(0.1) }
    return out ?? "timed out"
}
info("SCK allowed: \(sck(.readOnly))"); info("SCK hidden: \(sck(.none))")
print(fails == 0 ? "::notice title=RESULT::ALL PASS" : "::error title=RESULT::\(fails) failed")
exit(fails == 0 ? 0 : 1)
