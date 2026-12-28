// Snap — Windows 11-style window snapping for macOS, on ⌥⌘ + arrows.
//
//   main.swift           shortcuts and the menu bar menu
//   Snapper.swift        what each shortcut does
//   Docking.swift        what happens when an external display comes and goes
//   Accessibility.swift  reading and moving other apps' windows
//   Geometry.swift       the arithmetic
//
// Needs permission to control other apps' windows:
//   macOS 27.3+: System Settings → Privacy & Security → System & App Protection Override
//   older macOS: System Settings → Privacy & Security → Accessibility

import Cocoa
import Carbon.HIToolbox
import ServiceManagement
import Sparkle
import UniformTypeIdentifiers

// MARK: - Global hotkeys (Carbon)

var hotKeyRefs: [EventHotKeyRef?] = []

func registerHotKeys() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                             eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
        var id = EventHotKeyID()
        GetEventParameter(event,
                          EventParamName(kEventParamDirectObject),
                          EventParamType(typeEventHotKeyID),
                          nil,
                          MemoryLayout<EventHotKeyID>.size,
                          nil,
                          &id)
        if let action = Action(rawValue: id.id) {
            snapper.perform(action)
        }
        return noErr
    }, 1, &spec, nil, nil)

    let snapKeys = UInt32(cmdKey | optionKey)
    let moveKeys = UInt32(cmdKey | optionKey | shiftKey)
    let keys: [(Int, UInt32, Action)] = [
        (kVK_LeftArrow, snapKeys, .left),
        (kVK_RightArrow, snapKeys, .right),
        (kVK_UpArrow, snapKeys, .up),
        (kVK_DownArrow, snapKeys, .down),
        (kVK_LeftArrow, moveKeys, .moveLeft),
        (kVK_RightArrow, moveKeys, .moveRight),
        (kVK_UpArrow, moveKeys, .moveUp),
        (kVK_DownArrow, moveKeys, .moveDown),
    ]
    for (keyCode, modifiers, action) in keys {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4150), id: action.rawValue) // 'SNAP'
        let status = RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Snap: couldn't register the shortcut for \(action) (\(status))") }
        hotKeyRefs.append(ref)
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem?
    var loginItem: NSMenuItem?
    var permissionItem: NSMenuItem?
    let dockedMenu = NSMenu()

    // Checks GitHub for new versions in the background (see SUFeedURL in Info.plist).
    let updater = SPUStandardUpdaterController(startingUpdater: true,
                                               updaterDelegate: nil,
                                               userDriverDelegate: nil)

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOtherCopies()
        AX.limitWaiting()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = menuBarIcon()

        let menu = NSMenu()
        menu.delegate = self

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        menu.addItem(NSMenuItem(title: "Snap \(version) — ⌥⌘ + arrows", action: nil, keyEquivalent: ""))

        // Only shown after macOS has refused to let Snap move a window.
        let permission = NSMenuItem(title: "Snap Isn't Allowed to Move Windows…",
                                    action: #selector(openPrivacySettings), keyEquivalent: "")
        permission.target = self
        permission.isHidden = true
        menu.addItem(permission)
        permissionItem = permission
        menu.addItem(.separator())

        let updates = NSMenuItem(title: "Check for Updates…",
                                 action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                 keyEquivalent: "")
        updates.target = updater
        menu.addItem(updates)

        let docked = NSMenuItem(title: "Docked Apps", action: nil, keyEquivalent: "")
        docked.submenu = dockedMenu
        menu.addItem(docked)

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        loginItem = login

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Snap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        item.menu = menu
        statusItem = item

        registerHotKeys()
        dockedApps.start()
    }

    // Two running copies (say a local build and the installed one) would both react to every
    // shortcut. The newest one wins.
    func quitOtherCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: id)
        where other.processIdentifier != getpid() {
            other.terminate()
        }
    }

    @objc func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(url)
        }
    }

    // Same shape as the app icon: a left half and two right quarters.
    // A template image, so macOS tints it for light/dark menu bars.
    func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let gap: CGFloat = 1.5, r: CGFloat = 1.5
            let x0: CGFloat = 2, y0: CGFloat = 2.5, x1: CGFloat = 16, y1: CGFloat = 15.5
            let mx = (x0 + x1) / 2, my = (y0 + y1) / 2

            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: x0, y: y0, width: mx - gap / 2 - x0, height: y1 - y0),
                         xRadius: r, yRadius: r).fill()
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: NSRect(x: mx + gap / 2, y: y0, width: x1 - mx - gap / 2, height: my - gap / 2 - y0),
                         xRadius: r, yRadius: r).fill()
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: mx + gap / 2, y: my + gap / 2, width: x1 - mx - gap / 2, height: y1 - my - gap / 2),
                         xRadius: r, yRadius: r).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Snap"
        return image
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        permissionItem?.isHidden = !snapper.permissionDenied
        rebuildDockedMenu()
    }

    // MARK: Docked Apps submenu

    func rebuildDockedMenu() {
        dockedMenu.removeAllItems()
        dockedMenu.addItem(NSMenuItem(title: "Open when an external display connects:", action: nil, keyEquivalent: ""))

        let apps = dockedApps.apps
        if apps.isEmpty {
            dockedMenu.addItem(NSMenuItem(title: "No apps yet", action: nil, keyEquivalent: ""))
        }
        for url in apps {
            let item = NSMenuItem(title: url.deletingPathExtension().lastPathComponent, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon

            let remove = NSMenuItem(title: "Remove", action: #selector(removeDockedApp(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = url
            item.submenu = NSMenu()
            item.submenu?.addItem(remove)
            dockedMenu.addItem(item)
        }

        dockedMenu.addItem(.separator())
        let add = NSMenuItem(title: "Add App…", action: #selector(addDockedApp), keyEquivalent: "")
        add.target = self
        dockedMenu.addItem(add)

        let openNow = NSMenuItem(title: "Open Them Now", action: #selector(openDockedAppsNow), keyEquivalent: "")
        openNow.target = self
        dockedMenu.addItem(openNow)

        let quit = NSMenuItem(title: "Quit Them When Undocked", action: #selector(toggleQuitWhenUndocked), keyEquivalent: "")
        quit.target = self
        quit.state = dockedApps.quitWhenUndocked ? .on : .off
        dockedMenu.addItem(quit)

        dockedMenu.addItem(.separator())
        let arrange = NSMenuItem(title: "Arrange Windows When Docking", action: #selector(toggleArrangeWindows), keyEquivalent: "")
        arrange.target = self
        arrange.state = windowLayout.enabled ? .on : .off
        dockedMenu.addItem(arrange)

        let scroll = NSMenuItem(title: "Natural Scrolling Off When Docked", action: #selector(toggleNaturalScrolling), keyEquivalent: "")
        scroll.target = self
        scroll.state = dockedApps.switchNaturalScrolling ? .on : .off
        dockedMenu.addItem(scroll)
    }

    @objc func toggleArrangeWindows() {
        windowLayout.enabled.toggle()
        if windowLayout.enabled && dockedApps.isDocked { windowLayout.record() }
    }

    @objc func toggleNaturalScrolling() {
        dockedApps.switchNaturalScrolling.toggle()
    }

    @objc func addDockedApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose apps to open when docked"
        panel.prompt = "Add"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)   // menu bar apps need this to show the panel in front
        if panel.runModal() == .OK {
            dockedApps.add(panel.urls)
        }
    }

    @objc func removeDockedApp(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            dockedApps.remove(url)
        }
    }

    @objc func openDockedAppsNow() {
        dockedApps.launchAll()
    }

    @objc func toggleQuitWhenUndocked() {
        dockedApps.quitWhenUndocked.toggle()
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()
