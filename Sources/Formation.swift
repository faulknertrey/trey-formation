// Formation — a menu bar window manager tuned for ultrawide (32:9) displays.
// Snap the frontmost window into thirds, focus-center, halves or quarter columns
// (each column also splits top/bottom), and save/restore named workspaces.
// Layouts are fractions of the screen, so they work on any Mac and any monitor.

import AppKit
import ApplicationServices
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Layout model (fractions of the screen's visible area, origin top-left)

struct Zone {
    let title: String
    let rect: CGRect
}

struct LayoutGroup {
    let title: String
    let sections: [[Zone]]
}

func column(_ name: String, x: CGFloat, w: CGFloat) -> [Zone] {
    [
        Zone(title: name, rect: CGRect(x: x, y: 0, width: w, height: 1)),
        Zone(title: "\(name) – Top", rect: CGRect(x: x, y: 0, width: w, height: 0.5)),
        Zone(title: "\(name) – Bottom", rect: CGRect(x: x, y: 0.5, width: w, height: 0.5)),
    ]
}

let layoutGroups: [LayoutGroup] = [
    LayoutGroup(title: "Thirds", sections: [
        column("Left Third", x: 0, w: 1.0 / 3),
        column("Center Third", x: 1.0 / 3, w: 1.0 / 3),
        column("Right Third", x: 2.0 / 3, w: 1.0 / 3),
        column("Left Two-Thirds", x: 0, w: 2.0 / 3),
        column("Right Two-Thirds", x: 1.0 / 3, w: 2.0 / 3),
    ]),
    LayoutGroup(title: "Focus Center (25 / 50 / 25)", sections: [
        column("Left Side", x: 0, w: 0.25),
        column("Center Focus", x: 0.25, w: 0.5),
        column("Right Side", x: 0.75, w: 0.25),
        column("Left Side + Center", x: 0, w: 0.75),
        column("Center + Right Side", x: 0.25, w: 0.75),
    ]),
    LayoutGroup(title: "Halves", sections: [
        column("Left Half", x: 0, w: 0.5),
        column("Right Half", x: 0.5, w: 0.5),
    ]),
    LayoutGroup(title: "Quarter Columns", sections: [
        column("Column 1", x: 0, w: 0.25),
        column("Column 2", x: 0.25, w: 0.25),
        column("Column 3", x: 0.5, w: 0.25),
        column("Column 4", x: 0.75, w: 0.25),
    ]),
]

let maximizeZone = CGRect(x: 0, y: 0, width: 1, height: 1)

// MARK: - Workspace model

struct SavedWindow: Codable {
    var bundleID: String
    var appName: String
    var title: String
    var screenName: String
    var frame: CGRect          // fractions of the screen's visible area, origin top-left
}

struct Workspace: Codable {
    var name: String
    var saved: Date
    var windows: [SavedWindow]
}

final class WorkspaceStore {
    private(set) var workspaces: [Workspace] = []
    private let url: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Formation", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("workspaces.json")
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Workspace].self, from: data) else { return }
        workspaces = list
    }

    func persist() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(workspaces) { try? data.write(to: url, options: .atomic) }
    }

    func upsert(_ ws: Workspace) {
        if let i = workspaces.firstIndex(where: { $0.name == ws.name }) {
            workspaces[i] = ws
        } else {
            workspaces.append(ws)
        }
        persist()
    }

    func remove(named name: String) {
        workspaces.removeAll { $0.name == name }
        persist()
    }

    func exportData() -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(workspaces)
    }

    func importData(_ data: Data) -> Int {
        guard let list = try? JSONDecoder().decode([Workspace].self, from: data) else { return 0 }
        list.forEach { upsert($0) }
        return list.count
    }
}

// MARK: - Accessibility helpers

enum AX {
    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = attr(el, kAXPositionAttribute), let s = attr(el, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// Size → position → size: some apps clamp size against the old position.
    static func setFrame(_ el: AXUIElement, _ f: CGRect) {
        var size = f.size
        var pos = f.origin
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &pos) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, s) }
    }

    static func standardWindows(pid: pid_t) -> [AXUIElement] {
        let appEl = AXUIElementCreateApplication(pid)
        guard let wins = attr(appEl, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return wins.filter { w in
            (attr(w, kAXSubroleAttribute) as? String) == (kAXStandardWindowSubrole)
                && (attr(w, kAXMinimizedAttribute) as? Bool) != true
        }
    }

    /// Chrome/Electron apps animate moves when this is on; turn it off while we move.
    static func withoutEnhancedUI(pid: pid_t, _ body: () -> Void) {
        let appEl = AXUIElementCreateApplication(pid)
        let key = "AXEnhancedUserInterface"
        let wasOn = (attr(appEl, key) as? Bool) == true
        if wasOn { AXUIElementSetAttributeValue(appEl, key as CFString, kCFBooleanFalse) }
        body()
        if wasOn { AXUIElementSetAttributeValue(appEl, key as CFString, kCFBooleanTrue) }
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    static func promptForTrust() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
}

// MARK: - Geometry (AX uses top-left origin; AppKit uses bottom-left)

@MainActor
enum Geo {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Converts between AX (top-left) and AppKit (bottom-left) global rects. The mapping is its own inverse.
    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func screen(containing cocoaRect: CGRect) -> NSScreen {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for s in NSScreen.screens {
            let i = s.frame.intersection(cocoaRect)
            let area = i.isNull ? 0 : i.width * i.height
            if area > bestArea { bestArea = area; best = s }
        }
        return best ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Fractional zone → AX frame on a screen, with an even gap between windows and at the edges.
    static func axFrame(zone: CGRect, screen: NSScreen, gap: CGFloat) -> CGRect {
        let vf = screen.visibleFrame.insetBy(dx: gap / 2, dy: gap / 2)
        let cocoa = CGRect(
            x: vf.minX + zone.minX * vf.width,
            y: vf.maxY - zone.maxY * vf.height,
            width: zone.width * vf.width,
            height: zone.height * vf.height
        ).insetBy(dx: gap / 2, dy: gap / 2)
        let ax = flip(cocoa)
        return CGRect(x: ax.minX.rounded(), y: ax.minY.rounded(),
                      width: ax.width.rounded(), height: ax.height.rounded())
    }

    static func fraction(ofAX axRect: CGRect, on screen: NSScreen) -> CGRect {
        let cocoa = flip(axRect)
        let vf = screen.visibleFrame
        return CGRect(
            x: (cocoa.minX - vf.minX) / vf.width,
            y: (vf.maxY - cocoa.maxY) / vf.height,
            width: cocoa.width / vf.width,
            height: cocoa.height / vf.height
        )
    }
}

// MARK: - Menu icons

@MainActor
func zoneIcon(_ r: CGRect) -> NSImage {
    let img = NSImage(size: NSSize(width: 34, height: 12), flipped: true) { bounds in
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        NSColor.black.withAlphaComponent(0.4).setStroke()
        let frame = NSBezierPath(roundedRect: outer, xRadius: 2, yRadius: 2)
        frame.lineWidth = 1
        frame.stroke()
        let z = CGRect(x: outer.minX + r.minX * outer.width,
                       y: outer.minY + r.minY * outer.height,
                       width: r.width * outer.width,
                       height: r.height * outer.height).insetBy(dx: 1.5, dy: 1.5)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: z, xRadius: 1, yRadius: 1).fill()
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - Updates (GitHub Releases)
// Checks the latest GitHub Release at launch, then daily. A newer release is downloaded, verified
// against this app's own code signature (same certificate), swapped in place and relaunched.

enum AppVersion {
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func parts(_ s: String) -> [Int] {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            .split(separator: ".")
            .map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    /// Network trouble is retried quietly; anything else is worth telling the owner about.
    let isNetwork: Bool
    init(_ message: String, network: Bool = false) {
        errorDescription = message
        isNetwork = network
    }
}

@MainActor
final class Updater {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/faulknertrey/trey-formation/releases/latest")!
    static let assetName = "Formation.zip"

    var notice: (String) -> Void = { _ in }              // brief, non-modal
    var alert: (String, String) -> Void = { _, _ in }    // modal, for failures and manual checks

    private var timer: Timer?
    private var busy = false
    private let defaults = UserDefaults.standard

    func start() {
        if let v = defaults.string(forKey: "updatedTo") {
            defaults.removeObject(forKey: "updatedTo")
            if v == AppVersion.current { notice("Updated to \(v)") }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            self?.checkIfDue()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
    }

    /// Automatic check: at most once a day; retried hourly after network failures.
    func checkIfDue() {
        if let last = defaults.object(forKey: "lastUpdateCheck") as? Date,
           Date().timeIntervalSince(last) < 23 * 3600 { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        guard !busy else {
            if userInitiated { alert("Already checking for updates", "Try again in a moment.") }
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let installing = try await checkAndInstall()
                defaults.set(Date(), forKey: "lastUpdateCheck")
                if !installing && userInitiated {
                    alert("Formation is up to date", "You have version \(AppVersion.current).")
                }
            } catch {
                let err = error as? UpdateError ?? UpdateError(error.localizedDescription, network: true)
                if userInitiated {
                    alert("Couldn’t update Formation", err.errorDescription ?? "Unknown error.")
                } else if !err.isNetwork {
                    // Tell the owner once per failure, not every day.
                    defaults.set(Date(), forKey: "lastUpdateCheck")
                    let message = err.errorDescription ?? "Unknown error."
                    if defaults.string(forKey: "lastUpdateFailure") != message {
                        defaults.set(message, forKey: "lastUpdateFailure")
                        alert("Formation couldn’t update itself", message + "\n\nUse Check for updates in the menu to try again.")
                    }
                }
            }
        }
    }

    // MARK: Steps

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: URL
        }
        let tagName: String
        let assets: [Asset]
    }

    /// Returns true when an update was installed and a relaunch is under way.
    private func checkAndInstall() async throws -> Bool {
        var req = URLRequest(url: Self.latestReleaseURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 30
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Formation/\(AppVersion.current)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw UpdateError("Couldn’t reach GitHub: \(error.localizedDescription)", network: true)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            throw UpdateError("No published release was found on GitHub. (If the repository is private, Formation can’t see its releases.)")
        }
        guard status == 200 else { throw UpdateError("GitHub answered with status \(status).", network: true) }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let release = try? decoder.decode(Release.self, from: data) else {
            throw UpdateError("GitHub’s release information couldn’t be read.")
        }
        let version = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        guard AppVersion.isNewer(version, than: AppVersion.current) else { return false }
        guard let asset = release.assets.first(where: { $0.name == Self.assetName }) else {
            throw UpdateError("Release \(version) has no \(Self.assetName) attached.")
        }
        try await install(version: version, from: asset.browserDownloadUrl)
        return true
    }

    private func install(version: String, from url: URL) async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("FormationUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // Download
        let downloaded: URL
        let response: URLResponse
        do {
            (downloaded, response) = try await URLSession.shared.download(from: url)
        } catch {
            throw UpdateError("Couldn’t download version \(version): \(error.localizedDescription)", network: true)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("Couldn’t download version \(version).", network: true)
        }
        let zip = work.appendingPathComponent(Self.assetName)
        try fm.moveItem(at: downloaded, to: zip)

        // Unzip
        let unzipped = work.appendingPathComponent("unzipped", isDirectory: true)
        guard try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unzipped.path]) == 0 else {
            throw UpdateError("The downloaded update couldn’t be unzipped.")
        }
        let newApp = unzipped.appendingPathComponent("Formation.app", isDirectory: true)
        guard fm.fileExists(atPath: newApp.path) else {
            throw UpdateError("The downloaded update doesn’t contain Formation.app.")
        }

        // Verify: same certificate and identity as the running app
        try verifySignature(of: newApp)
        _ = try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

        // Replace in place, keeping the old copy until the new one is in
        let dest = Bundle.main.bundleURL
        let backup = dest.deletingLastPathComponent()
            .appendingPathComponent(".Formation-previous-\(UUID().uuidString).app", isDirectory: true)
        do {
            try fm.moveItem(at: dest, to: backup)
        } catch {
            throw UpdateError("Couldn’t replace \(dest.path): \(error.localizedDescription)")
        }
        do {
            try fm.moveItem(at: newApp, to: dest)
        } catch {
            try? fm.moveItem(at: backup, to: dest)
            throw UpdateError("Couldn’t install the new version: \(error.localizedDescription)")
        }
        try? fm.removeItem(at: backup)
        _ = try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", dest.path])

        // Relaunch once this process has exited
        defaults.set(version, forKey: "updatedTo")
        defaults.removeObject(forKey: "lastUpdateFailure")
        let relauncher = Process()
        relauncher.executableURL = URL(fileURLWithPath: "/bin/sh")
        relauncher.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", dest.path]
        try relauncher.run()
        NSApp.terminate(nil)
    }

    private func verifySignature(of app: URL) throws {
        var selfCode: SecCode?
        var selfStatic: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let me = selfCode,
              SecCodeCopyStaticCode(me, [], &selfStatic) == errSecSuccess, let mine = selfStatic,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let req = requirement else {
            throw UpdateError("This copy of Formation isn’t signed, so updates can’t be verified. Install the latest release by hand once (see INSTALL.md).")
        }
        var text: CFString?
        if SecRequirementCopyString(req, [], &text) == errSecSuccess, let t = text as String?, t.contains("cdhash") {
            throw UpdateError("This copy of Formation is signed ad hoc, so updates can’t be verified. Install the latest release by hand once (see INSTALL.md).")
        }
        var newStatic: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &newStatic) == errSecSuccess, let candidate = newStatic else {
            throw UpdateError("The downloaded update’s signature couldn’t be read, so it wasn’t installed.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(candidate, flags, req)
        guard status == errSecSuccess else {
            throw UpdateError("The downloaded update isn’t signed with Formation’s certificate (code \(status)), so it wasn’t installed.")
        }
    }

    @discardableResult
    private func runTool(_ path: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
}

// MARK: - App

struct Target {
    let app: NSRunningApplication
    let window: AXUIElement
    let title: String
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let store = WorkspaceStore()
    private let updater = Updater()
    private var target: Target?

    private let gapOptions: [(String, CGFloat)] = [("None", 0), ("Small (6 pt)", 6), ("Medium (12 pt)", 12), ("Large (20 pt)", 20)]

    private var gap: CGFloat {
        get { CGFloat(UserDefaults.standard.double(forKey: "gap")) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "gap") }
    }

    private var launchMissingApps: Bool {
        get { UserDefaults.standard.object(forKey: "launchMissingApps") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "launchMissingApps") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "Formation")
            button.image?.isTemplate = true
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        if !AX.trusted { AX.promptForTrust() }
        updater.notice = { [weak self] text in self?.showNotice(text) }
        updater.alert = { [weak self] title, text in self?.info(title, text) }
        updater.start()
    }

    // Called each time the menu is about to open: capture the window the user was in, then rebuild.
    func menuNeedsUpdate(_ menu: NSMenu) {
        target = currentTarget()
        rebuild()
    }

    private func currentTarget() -> Target? {
        guard AX.trusted,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid() else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var win: AXUIElement?
        if let w = AX.attr(appEl, kAXFocusedWindowAttribute) {
            win = (w as! AXUIElement)
        } else if let w = AX.attr(appEl, kAXMainWindowAttribute) {
            win = (w as! AXUIElement)
        } else {
            win = AX.standardWindows(pid: app.processIdentifier).first
        }
        guard let window = win else { return nil }
        let title = AX.attr(window, kAXTitleAttribute) as? String ?? ""
        return Target(app: app, window: window, title: title)
    }

    // MARK: Menu construction

    private func rebuild() {
        menu.removeAllItems()

        if !AX.trusted {
            menu.addItem(item("⚠︎ Grant Accessibility Access…", #selector(openAccessibilitySettings)))
            menu.addItem(.separator())
        }

        let header: String
        if let t = target {
            let name = t.app.localizedName ?? "App"
            header = t.title.isEmpty ? "Window: \(name)" : "Window: \(name) — \(truncate(t.title, 40))"
        } else {
            header = "No window to move — click a window first"
        }
        let h = NSMenuItem(title: header, action: nil, keyEquivalent: "")
        h.isEnabled = false
        menu.addItem(h)
        menu.addItem(.separator())

        for group in layoutGroups {
            let parent = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
            parent.image = zoneIcon(group.sections.first?.first?.rect ?? maximizeZone)
            let sub = NSMenu()
            sub.autoenablesItems = false
            for (i, section) in group.sections.enumerated() {
                if i > 0 { sub.addItem(.separator()) }
                for zone in section {
                    let it = item(zone.title, #selector(snap(_:)))
                    it.representedObject = NSValue(rect: zone.rect)
                    it.image = zoneIcon(zone.rect)
                    it.isEnabled = target != nil
                    sub.addItem(it)
                }
            }
            parent.submenu = sub
            menu.addItem(parent)
        }

        let maxItem = item("Maximize", #selector(snap(_:)))
        maxItem.representedObject = NSValue(rect: maximizeZone)
        maxItem.image = zoneIcon(maximizeZone)
        maxItem.isEnabled = target != nil
        menu.addItem(maxItem)

        menu.addItem(.separator())
        menu.addItem(workspacesItem())
        menu.addItem(settingsItem())
        menu.addItem(.separator())
        menu.addItem(item("Check for updates…", #selector(checkForUpdates)))
        let version = NSMenuItem(title: "Version \(AppVersion.current)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(item("Quit Formation", #selector(quit)))
    }

    private func workspacesItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "Workspaces", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false

        if store.workspaces.isEmpty {
            let none = NSMenuItem(title: "No saved workspaces", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        } else {
            for ws in store.workspaces {
                let it = item("Restore “\(ws.name)”", #selector(restoreWorkspace(_:)))
                it.representedObject = ws.name
                it.toolTip = ws.windows.map { $0.appName }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
                sub.addItem(it)
            }
        }

        sub.addItem(.separator())
        sub.addItem(item("Save Current Arrangement…", #selector(saveWorkspace)))

        if !store.workspaces.isEmpty {
            let update = NSMenuItem(title: "Overwrite with Current Arrangement", action: nil, keyEquivalent: "")
            let upSub = NSMenu()
            let del = NSMenuItem(title: "Delete", action: nil, keyEquivalent: "")
            let delSub = NSMenu()
            for ws in store.workspaces {
                let u = item(ws.name, #selector(overwriteWorkspace(_:)))
                u.representedObject = ws.name
                upSub.addItem(u)
                let d = item(ws.name, #selector(deleteWorkspace(_:)))
                d.representedObject = ws.name
                delSub.addItem(d)
            }
            update.submenu = upSub
            del.submenu = delSub
            sub.addItem(update)
            sub.addItem(del)
        }

        sub.addItem(.separator())
        let launch = item("Launch Apps That Aren’t Running", #selector(toggleLaunchMissing))
        launch.state = launchMissingApps ? .on : .off
        sub.addItem(launch)
        sub.addItem(item("Export Workspaces…", #selector(exportWorkspaces)))
        sub.addItem(item("Import Workspaces…", #selector(importWorkspaces)))

        parent.submenu = sub
        return parent
    }

    private func settingsItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false

        let gapItem = NSMenuItem(title: "Gap Between Windows", action: nil, keyEquivalent: "")
        let gapSub = NSMenu()
        for (label, value) in gapOptions {
            let g = item(label, #selector(setGap(_:)))
            g.representedObject = NSNumber(value: Double(value))
            g.state = abs(gap - value) < 0.5 ? .on : .off
            gapSub.addItem(g)
        }
        gapItem.submenu = gapSub
        sub.addItem(gapItem)

        let login = item("Launch at Login", #selector(toggleLoginItem))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        sub.addItem(login)

        sub.addItem(item("Open Accessibility Settings…", #selector(openAccessibilitySettings)))
        parent.submenu = sub
        return parent
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        return it
    }

    private func truncate(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n - 1)) + "…" : s
    }

    // MARK: Snapping

    @objc private func snap(_ sender: NSMenuItem) {
        guard let zone = (sender.representedObject as? NSValue)?.rectValue else { return }
        guard AX.trusted else { return needAccess() }
        guard let t = target ?? currentTarget() else { return }
        let current = AX.frame(t.window) ?? .zero
        let screen = Geo.screen(containing: Geo.flip(current))
        let frame = Geo.axFrame(zone: zone, screen: screen, gap: gap)
        AX.withoutEnhancedUI(pid: t.app.processIdentifier) {
            AX.setFrame(t.window, frame)
        }
    }

    // MARK: Workspaces

    private func snapshot() -> [SavedWindow] {
        var out: [SavedWindow] = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != getpid() && !app.isHidden {
            guard let bid = app.bundleIdentifier else { continue }
            for w in AX.standardWindows(pid: app.processIdentifier) {
                guard let f = AX.frame(w), f.width > 50, f.height > 50 else { continue }
                let screen = Geo.screen(containing: Geo.flip(f))
                out.append(SavedWindow(
                    bundleID: bid,
                    appName: app.localizedName ?? bid,
                    title: AX.attr(w, kAXTitleAttribute) as? String ?? "",
                    screenName: screen.localizedName,
                    frame: Geo.fraction(ofAX: f, on: screen)
                ))
            }
        }
        return out
    }

    @objc private func saveWorkspace() {
        guard AX.trusted else { return needAccess() }
        let windows = snapshot()          // capture before our alert takes focus
        guard !windows.isEmpty else { return info("No windows found", "Open the apps you want in this workspace, arrange them, then save.") }
        let apps = Set(windows.map { $0.appName }).sorted().joined(separator: ", ")
        guard let name = promptName(windowCount: windows.count, apps: apps) else { return }
        if store.workspaces.contains(where: { $0.name == name }),
           !confirm("Replace “\(name)”?", "A workspace with this name already exists.", button: "Replace") { return }
        store.upsert(Workspace(name: name, saved: Date(), windows: windows))
    }

    @objc private func overwriteWorkspace(_ sender: NSMenuItem) {
        guard AX.trusted else { return needAccess() }
        guard let name = sender.representedObject as? String else { return }
        let windows = snapshot()
        guard !windows.isEmpty else { return }
        guard confirm("Overwrite “\(name)”?", "It will be replaced with the \(windows.count) windows open now.", button: "Overwrite") else { return }
        store.upsert(Workspace(name: name, saved: Date(), windows: windows))
    }

    @objc private func deleteWorkspace(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        guard confirm("Delete “\(name)”?", "This can’t be undone.", button: "Delete") else { return }
        store.remove(named: name)
    }

    @objc private func restoreWorkspace(_ sender: NSMenuItem) {
        guard AX.trusted else { return needAccess() }
        guard let name = sender.representedObject as? String,
              let ws = store.workspaces.first(where: { $0.name == name }) else { return }

        var launched = false
        if launchMissingApps {
            for bid in Set(ws.windows.map { $0.bundleID })
            where NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { continue }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
                launched = true
            }
        }

        place(ws)
        if launched {
            // Freshly launched apps take a moment to open their windows; re-run placement a few times.
            Task { @MainActor [weak self] in
                for delay: UInt64 in [2, 3, 3] {
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    self?.place(ws)
                }
            }
        }
    }

    private func place(_ ws: Workspace) {
        let byApp = Dictionary(grouping: ws.windows, by: { $0.bundleID })
        for (bid, saved) in byApp {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { continue }
            if app.isHidden { app.unhide() }
            var available = AX.standardWindows(pid: app.processIdentifier)
            guard !available.isEmpty else { continue }
            AX.withoutEnhancedUI(pid: app.processIdentifier) {
                for s in saved {
                    guard !available.isEmpty else { break }
                    var idx = available.firstIndex { (AX.attr($0, kAXTitleAttribute) as? String) == s.title && !s.title.isEmpty }
                    if idx == nil { idx = 0 }
                    let w = available.remove(at: idx!)
                    let screen = NSScreen.screens.first { $0.localizedName == s.screenName } ?? NSScreen.main ?? NSScreen.screens[0]
                    AX.setFrame(w, Geo.axFrame(zone: s.frame, screen: screen, gap: 0))
                }
            }
        }
    }

    @objc private func toggleLaunchMissing() { launchMissingApps.toggle() }

    @objc private func exportWorkspaces() {
        guard let data = store.exportData() else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Formation Workspaces.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url, options: .atomic)
        }
    }

    @objc private func importWorkspaces() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        let n = store.importData(data)
        info(n > 0 ? "Imported \(n) workspace\(n == 1 ? "" : "s")" : "Nothing imported",
             n > 0 ? "Workspaces with the same name were replaced." : "That file isn’t a Formation workspace export.")
    }

    // MARK: Settings

    @objc private func setGap(_ sender: NSMenuItem) {
        if let n = sender.representedObject as? NSNumber { gap = CGFloat(n.doubleValue) }
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            info("Couldn’t change Launch at Login", "\(error.localizedDescription)\n\nMake sure Formation is in your Applications folder, or add it under System Settings › General › Login Items.")
        }
    }

    @objc private func openAccessibilitySettings() {
        AX.promptForTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func checkForUpdates() { updater.check(userInitiated: true) }

    /// Shows a short message beside the menu bar icon for a few seconds; no click needed.
    private func showNotice(_ text: String) {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.title = " " + text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self?.statusItem.button?.title = ""
            self?.statusItem.button?.imagePosition = .imageOnly
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Dialogs

    private func needAccess() {
        info("Formation needs Accessibility access",
             "Turn on Formation in System Settings › Privacy & Security › Accessibility. If it’s already on after a rebuild, remove it with – and add it again.")
        openAccessibilitySettings()
    }

    private func promptName(windowCount: Int, apps: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Save Workspace"
        alert.informativeText = "\(windowCount) windows: \(apps)"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "e.g. Morning, Deep Work, Email + Calendar"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private func confirm(_ title: String, _ text: String, button: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func info(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

// MARK: - Entry point

@main
struct FormationMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
