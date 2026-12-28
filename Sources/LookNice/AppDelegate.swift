import AppKit
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var faceWindow: FaceWindow!
    private var cameraController: CameraController!
    private var deviceCoordinator: DeviceCoordinator!
    private var toggleItem: NSMenuItem!
    private var faceItem: NSMenuItem!
    private var eyesItem: NSMenuItem!
    private var transparentItem: NSMenuItem!

    private var cameraMenu: NSMenu!
    private var globalShortcut: GlobalShortcut!
    private var welcomeWindow: WelcomeWindow?
    private var shortcutWindow: ShortcutWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        deviceCoordinator = DeviceCoordinator()
        cameraController = CameraController()
        faceWindow = FaceWindow(cameraController: cameraController)
        globalShortcut = GlobalShortcut()
        globalShortcut.onPress = { [weak self] in self?.toggleWindow() }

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

        setMirrorVisible(true)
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

        cameraMenu = NSMenu()
        let cameraItem = NSMenuItem(title: "Camera", action: nil, keyEquivalent: "")
        cameraItem.submenu = cameraMenu
        menu.addItem(cameraItem)
        addItem("Reset Position", #selector(resetPosition), to: menu)
        menu.addItem(.separator())

        addItem("Keyboard Shortcut\u{2026}", #selector(showShortcutWindow), to: menu)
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

        // Shown beside the item, where people look for shortcuts.
        let shortcut = globalShortcut.shortcut
        let key = shortcut?.keyName ?? ""
        toggleItem.keyEquivalent = key == "Space" ? " " : key.lowercased()
        toggleItem.keyEquivalentModifierMask = shortcut?.modifiers ?? []

        rebuildCameraMenu()
    }

    /// Automatic, then every connected camera, then the picked one if it is
    /// currently unplugged, so the choice never silently disappears.
    private func rebuildCameraMenu() {
        cameraMenu.removeAllItems()
        let cameras = deviceCoordinator.cameras
        let pickedID = deviceCoordinator.pickedCameraID

        let automatic = addItem("Automatic", #selector(pickCamera(_:)), to: cameraMenu)
        if let name = deviceCoordinator.automaticCamera(from: cameras)?.localizedName {
            automatic.title = "Automatic (\(name))"
        }
        automatic.state = pickedID == nil ? .on : .off
        cameraMenu.addItem(.separator())

        for camera in cameras {
            let item = addItem(camera.localizedName, #selector(pickCamera(_:)), to: cameraMenu)
            item.representedObject = camera
            item.state = camera.uniqueID == pickedID ? .on : .off
        }
        if cameras.isEmpty {
            cameraMenu.addItem(NSMenuItem(title: "No Cameras Found", action: nil, keyEquivalent: ""))
        }
        if let pickedID, !cameras.contains(where: { $0.uniqueID == pickedID }) {
            let name = deviceCoordinator.pickedCameraName ?? "Chosen Camera"
            let item = NSMenuItem(title: "\(name) (Not Connected)", action: nil, keyEquivalent: "")
            item.state = .on
            cameraMenu.addItem(item)
        }
    }

    @objc private func pickCamera(_ sender: NSMenuItem) {
        deviceCoordinator.pickCamera(sender.representedObject as? AVCaptureDevice)
    }

    @objc private func showShortcutWindow() {
        let window = shortcutWindow ?? ShortcutWindow(globalShortcut: globalShortcut)
        shortcutWindow = window
        window.show()
    }

    private func showWelcome() {
        if welcomeWindow == nil {
            let welcome = WelcomeWindow(globalShortcut: globalShortcut)
            welcome.requestCamera = CameraController.requestAccess
            welcome.isCameraAllowed = { CameraController.isAllowed }
            welcome.onFinished = { [weak self] in
                // Allowed or not, the Mirror appears: it explains itself either way.
                self?.startMirror()
            }
            welcomeWindow = welcome
        }
        welcomeWindow?.show()
    }

    /// Choosing a look while the Mirror is hidden means "show me that".
    private func ensureVisible() {
        if !faceWindow.isMirrorVisible { setMirrorVisible(true) }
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
        setMirrorVisible(!faceWindow.isMirrorVisible)
    }

    private func setMirrorVisible(_ visible: Bool) {
        if !visible {
            // Stop the capture session while hidden: no camera indicator light and
            // no CPU spent detecting/rendering frames nobody can see.
            cameraController.stop()
            faceWindow.hideWindow()
        } else if CameraController.needsPermission {
            // However the Mirror is summoned, explain before macOS asks.
            showWelcome()
        } else {
            startMirror()
        }
        updateStatusIcon()
    }

    private func startMirror() {
        cameraController.start()
        faceWindow.showWindow()
        faceWindow.beginTransitionBlur()
        updateStatusIcon()
    }

    /// A dimmed icon says at a glance that the camera is off.
    private func updateStatusIcon() {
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
