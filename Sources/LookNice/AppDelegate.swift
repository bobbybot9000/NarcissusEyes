import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var faceWindow: FaceWindow!
    private var cameraController: CameraController!
    private var deviceCoordinator: DeviceCoordinator!
    private var toggleItem: NSMenuItem!
    private var faceItem: NSMenuItem!
    private var eyesItem: NSMenuItem!
    private var transparentItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        deviceCoordinator = DeviceCoordinator()
        cameraController = CameraController()
        faceWindow = FaceWindow(cameraController: cameraController)

        deviceCoordinator.onCameraChange = { [weak self] device in
            self?.cameraController.reconfigure(device: device)
            self?.faceWindow.beginTransitionBlur()
        }
        deviceCoordinator.onScreenChange = { [weak self] screen in
            self?.faceWindow.setPreferredScreen(screen)
        }
        faceWindow.onUserRelocatedToScreen = { [weak self] screen in
            self?.deviceCoordinator.userRelocated(to: screen)
        }
        cameraController.onFeedStateChange = { [weak self] state in
            self?.faceWindow.setFeedState(state)
        }
        deviceCoordinator.resolveInitial()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            // "eyes" is the 👀 glyph and matches the app icon, but it only
            // exists on macOS 13+; fall back to a single eye on Monterey.
            button.image = NSImage(systemSymbolName: "eyes", accessibilityDescription: "LookNice")
                ?? NSImage(systemSymbolName: "eye.fill", accessibilityDescription: "LookNice")
        }
        let menu = buildMenu()
        statusItem.menu = menu
        faceWindow.contextMenu = menu

        cameraController.start()
        faceWindow.showWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronous so the camera indicator light never outlives the app.
        cameraController.stopSync()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        toggleItem = addItem("Hide Mirror", #selector(toggleWindow), to: menu)
        menu.addItem(.separator())

        faceItem = addItem("Full Face", #selector(showFace), symbol: "person.crop.square", to: menu)
        eyesItem = addItem("Eyes Only", #selector(showEyes), symbol: "eyes", to: menu)
        transparentItem = addItem("Transparent", #selector(toggleTransparent), symbol: "circle.lefthalf.filled", to: menu)
        menu.addItem(.separator())

        addItem("Reset Position", #selector(resetPosition), to: menu)
        menu.addItem(.separator())

        addItem("About LookNice", #selector(showAbout), to: menu)
        addItem("Quit LookNice", #selector(quit), key: "q", to: menu)
        return menu
    }

    @discardableResult
    private func addItem(
        _ title: String, _ action: Selector, symbol: String? = nil, key: String = "", to menu: NSMenu
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        menu.addItem(item)
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        toggleItem.title = faceWindow.isMirrorVisible ? "Hide Mirror" : "Show Mirror"
        faceItem.state = faceWindow.cropMode == .face ? .on : .off
        eyesItem.state = faceWindow.cropMode == .eyes ? .on : .off
        transparentItem.state = faceWindow.isTransparent ? .on : .off
    }

    /// Choosing a look while the Mirror is hidden means "show me that".
    private func ensureVisible() {
        if !faceWindow.isMirrorVisible { toggleWindow() }
    }

    @objc private func showFace() {
        ensureVisible()
        faceWindow.cropMode = .face
    }

    @objc private func showEyes() {
        ensureVisible()
        faceWindow.cropMode = .eyes
    }

    @objc private func toggleTransparent() {
        ensureVisible()
        faceWindow.isTransparent.toggle()
    }

    @objc private func toggleWindow() {
        // Stop the capture session while hidden: no camera indicator light and no
        // CPU spent detecting/rendering frames nobody can see.
        if faceWindow.isMirrorVisible {
            faceWindow.hideWindow()
            cameraController.stop()
        } else {
            cameraController.start()
            faceWindow.showWindow()
            faceWindow.beginTransitionBlur()
        }
        // A dimmed icon says at a glance that the camera is off.
        statusItem.button?.appearsDisabled = !faceWindow.isMirrorVisible
    }

    @objc private func resetPosition() {
        faceWindow.resetPosition()
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
