// Formation — a menu bar window manager tuned for ultrawide (32:9) displays.
// Left-click the menu bar icon for a floating panel: preset tiles, a 12 × 6 drag grid and workspace
// thumbnails snap the most recently focused window. Right-click for workspaces management and settings.
// Layouts are fractions of the screen, so they work on any Mac and any monitor.

import AppKit
import ApplicationServices
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Layout model (fractions of the screen's visible area, origin top-left)

struct Preset {
    let name: String
    let sections: [CGRect]
}

func col(_ x: CGFloat, _ w: CGFloat, y: CGFloat = 0, h: CGFloat = 1) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

let presets: [Preset] = [
    Preset(name: "Halves", sections: [col(0, 0.5), col(0.5, 0.5)]),
    Preset(name: "Thirds", sections: [col(0, 1.0 / 3), col(1.0 / 3, 1.0 / 3), col(2.0 / 3, 1.0 / 3)]),
    Preset(name: "Focus", sections: [col(0, 0.25), col(0.25, 0.5), col(0.75, 0.25)]),
    Preset(name: "Focus, right split", sections: [col(0, 0.25), col(0.25, 0.5),
                                                   col(0.75, 0.25, y: 0, h: 0.5), col(0.75, 0.25, y: 0.5, h: 0.5)]),
]

/// Clicking this close to the top or bottom of a full-height tile section snaps to that half (as in 1.0's picker).
let tileHalfBand: CGFloat = 0.3
let gridColumns = 12
let gridRows = 6

func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }

/// "1/6 · 853 px wide · top third"
@MainActor
func describe(_ z: CGRect, on screen: NSScreen?) -> String {
    var parts: [String] = []
    let n = Int((z.width * 12).rounded())
    if n >= 12 {
        parts.append("Full width")
    } else if abs(CGFloat(n) / 12 - z.width) < 0.002 {
        let g = gcd(n, 12)
        parts.append("\(n / g)/\(12 / g)")
    } else {
        parts.append("\(Int((z.width * 100).rounded()))%")
    }
    if let s = screen {
        let w = Int((z.width * s.visibleFrame.width).rounded())
        parts.append("\(w) \(s.backingScaleFactor > 1 ? "pt" : "px") wide")
    }
    let top = Int((z.minY * 6).rounded()), rows = Int((z.height * 6).rounded())
    switch (top, rows) {
    case (0, 6): parts.append("full height")
    case (0, 3): parts.append("top half")
    case (3, 3): parts.append("bottom half")
    case (0, 2): parts.append("top third")
    case (2, 2): parts.append("middle third")
    case (4, 2): parts.append("bottom third")
    case (0, 4): parts.append("top two-thirds")
    case (2, 4): parts.append("bottom two-thirds")
    default:
        let g = gcd(rows, 6)
        parts.append("\(rows / g)/\(6 / g) height")
    }
    return parts.joined(separator: " · ")
}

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

// MARK: - Panel views

/// Base for the 32:9 miniatures: flipped (origin top-left, like zones), tracks the pointer, takes the first click.
@MainActor
class MiniView: NSView {
    var hover: NSPoint?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { hover = convert(event.locationInWindow, from: nil); hoverChanged() }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hover = nil; hoverChanged() }
    func hoverChanged() { needsDisplay = true }

    var screenRect: CGRect { bounds.insetBy(dx: 0.5, dy: 0.5) }

    /// Fraction of the miniature screen under a point.
    func unit(_ p: NSPoint) -> CGPoint {
        CGPoint(x: min(max((p.x - screenRect.minX) / screenRect.width, 0), 0.9999),
                y: min(max((p.y - screenRect.minY) / screenRect.height, 0), 0.9999))
    }

    func rect(_ z: CGRect, inset: CGFloat = 1.5) -> CGRect {
        CGRect(x: screenRect.minX + z.minX * screenRect.width, y: screenRect.minY + z.minY * screenRect.height,
               width: z.width * screenRect.width, height: z.height * screenRect.height).insetBy(dx: inset, dy: inset)
    }

    func drawScreen(highlighted: Bool = false) {
        let p = NSBezierPath(roundedRect: screenRect, xRadius: 4, yRadius: 4)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        p.fill()
        (highlighted ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        p.lineWidth = highlighted ? 1.5 : 1
        p.stroke()
    }

    func fill(_ z: CGRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect(z), xRadius: 2.5, yRadius: 2.5).fill()
    }
}

var accentFill: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.85) }
var sectionFill: NSColor { NSColor.labelColor.withAlphaComponent(0.14) }

/// One preset: click a section to snap there. Top or bottom edge of a full-height section = that half.
final class PresetTileView: MiniView {
    let preset: Preset
    var onSnap: (CGRect) -> Void = { _ in }
    var onHover: (CGRect?) -> Void = { _ in }

    init(_ preset: Preset) {
        self.preset = preset
        super.init(frame: .zero)
        toolTip = preset.name
    }
    required init?(coder: NSCoder) { fatalError() }

    func zone(at p: NSPoint) -> CGRect? {
        let u = unit(p)
        guard let s = preset.sections.first(where: { $0.contains(u) }) else { return nil }
        guard s.height > 0.99 else { return s }
        if u.y < tileHalfBand { return col(s.minX, s.width, y: 0, h: 0.5) }
        if u.y > 1 - tileHalfBand { return col(s.minX, s.width, y: 0.5, h: 0.5) }
        return s
    }

    override func hoverChanged() { super.hoverChanged(); onHover(hover.flatMap(zone(at:))) }

    override func draw(_ dirtyRect: NSRect) {
        drawScreen()
        preset.sections.forEach { fill($0, sectionFill) }
        if let h = hover, let z = zone(at: h) { fill(z, accentFill) }
    }

    override func mouseUp(with event: NSEvent) {
        if let z = zone(at: convert(event.locationInWindow, from: nil)) { onSnap(z) }
    }
}

/// 12 × 6 grid: drag from one cell to another to pick a rectangle; a plain click picks that cell's whole column.
final class GridView: MiniView {
    var onSnap: (CGRect) -> Void = { _ in }
    var onHover: (CGRect?) -> Void = { _ in }
    private var start: (c: Int, r: Int)?
    private var current: (c: Int, r: Int)?

    func cell(_ p: NSPoint) -> (c: Int, r: Int) {
        let u = unit(p)
        return (Int(u.x * CGFloat(gridColumns)), Int(u.y * CGFloat(gridRows)))
    }

    func zone(from a: (c: Int, r: Int), to b: (c: Int, r: Int)) -> CGRect {
        let cw = 1 / CGFloat(gridColumns), rh = 1 / CGFloat(gridRows)
        if a == b { return col(CGFloat(a.c) * cw, cw) }
        let c0 = min(a.c, b.c), c1 = max(a.c, b.c), r0 = min(a.r, b.r), r1 = max(a.r, b.r)
        return CGRect(x: CGFloat(c0) * cw, y: CGFloat(r0) * rh, width: CGFloat(c1 - c0 + 1) * cw, height: CGFloat(r1 - r0 + 1) * rh)
    }

    private var selection: CGRect? {
        if let s = start, let c = current { return zone(from: s, to: c) }
        if let h = hover { let c = cell(h); return zone(from: c, to: c) }
        return nil
    }

    override func hoverChanged() { super.hoverChanged(); if start == nil { onHover(selection) } }

    override func draw(_ dirtyRect: NSRect) {
        drawScreen()
        let cw = screenRect.width / CGFloat(gridColumns), rh = screenRect.height / CGFloat(gridRows)
        let lines = NSBezierPath()
        for i in 1..<gridColumns {
            let x = (screenRect.minX + CGFloat(i) * cw).rounded() + 0.5
            lines.move(to: NSPoint(x: x, y: screenRect.minY)); lines.line(to: NSPoint(x: x, y: screenRect.maxY))
        }
        for j in 1..<gridRows {
            let y = (screenRect.minY + CGFloat(j) * rh).rounded() + 0.5
            lines.move(to: NSPoint(x: screenRect.minX, y: y)); lines.line(to: NSPoint(x: screenRect.maxX, y: y))
        }
        NSColor.separatorColor.setStroke()
        lines.lineWidth = 1
        lines.stroke()
        if let z = selection { fill(z, start == nil ? sectionFill.withAlphaComponent(0.25) : accentFill) }
    }

    override func mouseDown(with event: NSEvent) {
        start = cell(convert(event.locationInWindow, from: nil))
        current = start
        needsDisplay = true
        onHover(selection)
    }

    override func mouseDragged(with event: NSEvent) {
        hover = convert(event.locationInWindow, from: nil)
        current = cell(hover!)
        needsDisplay = true
        onHover(selection)
    }

    override func mouseUp(with event: NSEvent) {
        let z = selection
        start = nil
        current = nil
        needsDisplay = true
        if let z { onSnap(z) }
    }
}

/// A saved workspace: each window's app icon drawn in its saved rectangle. Click to restore.
final class WorkspaceThumbView: MiniView {
    let workspace: Workspace?          // nil = the "Save current" tile
    var onClick: () -> Void = {}
    static var iconCache: [String: NSImage] = [:]

    init(_ ws: Workspace?) {
        workspace = ws
        super.init(frame: .zero)
        if let ws {
            var apps: [String] = []
            for w in ws.windows where !apps.contains(w.appName) { apps.append(w.appName) }
            toolTip = "Restore “\(ws.name)”: " + apps.joined(separator: ", ")
        } else {
            toolTip = "Save the current window arrangement as a workspace"
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func icon(_ bundleID: String) -> NSImage? {
        if let i = iconCache[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        iconCache[bundleID] = i
        return i
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ws = workspace else {
            let p = NSBezierPath(roundedRect: screenRect, xRadius: 4, yRadius: 4)
            p.setLineDash([3, 3], count: 2, phase: 0)
            (hover != nil ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            p.stroke()
            let color: NSColor = hover != nil ? .controlAccentColor : .secondaryLabelColor
            if let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: "Save current")?
                .withSymbolConfiguration(.init(paletteColors: [color])) {
                let s: CGFloat = 14
                plus.draw(in: NSRect(x: bounds.midX - s / 2, y: bounds.midY - s / 2, width: s, height: s))
            }
            return
        }
        drawScreen(highlighted: hover != nil)
        for w in ws.windows {
            let r = rect(w.frame.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), inset: 1)
            guard r.width > 2, r.height > 2 else { continue }
            sectionFill.setFill()
            NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
            let s = min(r.width, r.height, 28) * 0.8
            WorkspaceThumbView.icon(w.bundleID)?.draw(in: NSRect(x: r.midX - s / 2, y: r.midY - s / 2, width: s, height: s),
                                                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
}

final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FormationPanel: NSPanel {
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}

// MARK: - Panel

@MainActor
final class PanelController {
    static let width: CGFloat = 560
    static let hint = "Click a section to snap. Top or bottom edge of a tile = that half. Drag on the grid for any size."

    let panel: FormationPanel
    var onSnap: (CGRect) -> Void = { _ in }
    var onUndo: () -> Void = {}
    var onClose: () -> Void = {}
    var onRestore: (Workspace) -> Void = { _ in }
    var onSave: () -> Void = {}
    var targetScreen: () -> NSScreen? = { nil }

    private let header = NSTextField(labelWithString: "")
    private let readout = NSTextField(labelWithString: PanelController.hint)
    private let undoButton = FirstMouseButton()
    private let workspaceRows = NSStackView()

    init() {
        panel = FormationPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        build()
    }

    private func label(_ s: String, size: CGFloat = 11, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.alignment = .center
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    private func button(_ symbol: String, _ title: String, _ action: Selector) -> FirstMouseButton {
        let b = FirstMouseButton()
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        b.title = title
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        b.bezelStyle = .inline
        b.isBordered = !title.isEmpty
        b.controlSize = .small
        b.target = self
        b.action = action
        b.toolTip = title.isEmpty ? "Close (Esc)" : nil
        return b
    }

    private func aspect(_ v: NSView) -> NSView {
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalTo: v.widthAnchor, multiplier: 9.0 / 32.0).isActive = true
        return v
    }

    private func captioned(_ v: NSView, _ caption: String) -> NSStackView {
        let s = NSStackView(views: [aspect(v), label(caption)])
        s.orientation = .vertical
        s.spacing = 3
        s.alignment = .centerX
        v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
        return s
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.distribution = .fillEqually
        r.spacing = 8
        r.alignment = .top
        return r
    }

    private func build() {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = NSImage(size: NSSize(width: 25, height: 25), flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
            return true
        }
        effect.maskImage?.capInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        effect.maskImage?.resizingMode = .stretch
        panel.contentView = effect

        header.font = .systemFont(ofSize: 13, weight: .medium)
        header.lineBreakMode = .byTruncatingTail
        header.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undoButton.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo")
        undoButton.title = "Undo"
        undoButton.imagePosition = .imageLeading
        undoButton.bezelStyle = .inline
        undoButton.controlSize = .small
        undoButton.target = self
        undoButton.action = #selector(undo)
        undoButton.isEnabled = false
        undoButton.toolTip = "Put the last moved windows back"
        let close = button("xmark", "", #selector(closePanel))
        let top = NSStackView(views: [header, NSView(), undoButton, close])
        top.orientation = .horizontal
        top.spacing = 8

        let tiles = presets.map { p -> NSView in
            let t = PresetTileView(p)
            t.onSnap = { [weak self] z in self?.onSnap(z) }
            t.onHover = { [weak self] z in self?.showReadout(z) }
            return captioned(t, p.name)
        }

        let grid = GridView()
        grid.onSnap = { [weak self] z in self?.onSnap(z) }
        grid.onHover = { [weak self] z in self?.showReadout(z) }

        readout.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        readout.textColor = .secondaryLabelColor
        readout.lineBreakMode = .byTruncatingTail

        workspaceRows.orientation = .vertical
        workspaceRows.spacing = 8
        workspaceRows.alignment = .leading

        let wsLabel = label("Workspaces", size: 11, color: .secondaryLabelColor)
        wsLabel.font = .systemFont(ofSize: 11, weight: .semibold)

        let stack = NSStackView(views: [top, row(tiles), aspect(grid), readout, wsLabel, workspaceRows])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: grid)
        stack.setCustomSpacing(6, after: wsLabel)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 14, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        for v in stack.arrangedSubviews where v !== wsLabel {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        panel.onEscape = { [weak self] in self?.onClose() }
    }

    func setHeader(_ text: String) { header.stringValue = text }
    func setUndoEnabled(_ on: Bool) { undoButton.isEnabled = on }

    func showReadout(_ z: CGRect?) {
        readout.stringValue = z.map { describe($0, on: targetScreen()) } ?? Self.hint
    }

    func setWorkspaces(_ list: [Workspace]) {
        workspaceRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var items: [NSView] = list.map { ws in
            let t = WorkspaceThumbView(ws)
            t.onClick = { [weak self] in self?.onRestore(ws) }
            return captioned(t, ws.name)
        }
        let save = WorkspaceThumbView(nil)
        save.onClick = { [weak self] in self?.onSave() }
        items.append(captioned(save, "Save current"))
        while items.count % 4 != 0 { items.append(NSView()) }
        for i in stride(from: 0, to: items.count, by: 4) {
            let r = row(Array(items[i..<i + 4]))
            workspaceRows.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: workspaceRows.widthAnchor).isActive = true
        }
        resizeKeepingTop()
    }

    func resizeKeepingTop() {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let top = panel.frame.maxY
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    @objc private func undo() { onUndo() }
    @objc private func closePanel() { onClose() }
}

// MARK: - App

struct Target {
    let app: NSRunningApplication
    let window: AXUIElement
    let title: String
}

struct UndoEntry {
    let pid: pid_t
    let window: AXUIElement
    let frame: CGRect
}

/// AX notifications (focused window or its title changed) arrive on the main run loop.
private let axCallback: AXObserverCallback = { _, _, _, refcon in
    guard let refcon else { return }
    let delegate = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated { delegate.refreshTarget() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let store = WorkspaceStore()
    private let updater = Updater()
    private let panelController = PanelController()
    private var panel: FormationPanel { panelController.panel }

    private var target: Target?
    private var trackedApp: NSRunningApplication?
    private var observer: AXObserver?
    private var observedWindow: AXUIElement?
    private var undoEntries: [UndoEntry] = [] { didSet { panelController.setUndoEnabled(!undoEntries.isEmpty) } }

    private let gapOptions: [(String, CGFloat)] = [("None", 0), ("Small (6 pt)", 6), ("Medium (12 pt)", 12), ("Large (20 pt)", 20)]

    private var gap: CGFloat {
        get { CGFloat(UserDefaults.standard.double(forKey: "gap")) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "gap") }
    }

    private var launchMissingApps: Bool {
        get { UserDefaults.standard.object(forKey: "launchMissingApps") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "launchMissingApps") }
    }

    private var closeAfterSnap: Bool {
        get { UserDefaults.standard.bool(forKey: "closeAfterSnap") }
        set { UserDefaults.standard.set(newValue, forKey: "closeAfterSnap") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "Formation")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        menu.autoenablesItems = false

        panelController.onSnap = { [weak self] z in self?.snap(z) }
        panelController.onUndo = { [weak self] in self?.undo() }
        panelController.onClose = { [weak self] in self?.hidePanel() }
        panelController.onRestore = { [weak self] ws in self?.restore(ws) }
        panelController.onSave = { [weak self] in self?.saveWorkspace() }
        panelController.targetScreen = { [weak self] in self?.targetScreen() }
        panelController.setWorkspaces(store.workspaces)

        if !AX.trusted { AX.promptForTrust() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let app = NSWorkspace.shared.frontmostApplication { track(app) }

        updater.notice = { [weak self] text in self?.showNotice(text) }
        updater.alert = { [weak self] title, text in self?.info(title, text) }
        updater.start()
    }

    // MARK: Status item and panel

    @objc private func statusClicked(_ sender: Any?) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            rebuildMenu()
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        if observer == nil, let app = trackedApp ?? NSWorkspace.shared.frontmostApplication { track(app) }
        refreshTarget()
        panelController.resizeKeepingTop()
        if let button = statusItem.button, let bw = button.window {
            let r = bw.convertToScreen(button.convert(button.bounds, to: nil))
            let vf = (bw.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let size = panel.frame.size
            let x = min(max(r.midX - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
            panel.setFrameOrigin(NSPoint(x: x, y: min(r.minY, vf.maxY) - 6 - size.height))
        }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func hidePanel() { panel.orderOut(nil) }

    // MARK: Target tracking (most recently focused window that isn't Formation's)

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        track(app)
    }

    private func track(_ app: NSRunningApplication) {
        guard app.processIdentifier != getpid() else { return }
        trackedApp = app
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode)
        }
        observer = nil
        observedWindow = nil
        var obs: AXObserver?
        if AX.trusted, AXObserverCreate(app.processIdentifier, axCallback, &obs) == .success, let obs {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            AXObserverAddNotification(obs, appEl, kAXFocusedWindowChangedNotification as CFString, refcon)
            AXObserverAddNotification(obs, appEl, kAXMainWindowChangedNotification as CFString, refcon)
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
            observer = obs
        }
        refreshTarget()
    }

    func refreshTarget() {
        guard AX.trusted else {
            target = nil
            panelController.setHeader("Formation needs Accessibility access — right-click the icon › Settings")
            return
        }
        if trackedApp?.isTerminated ?? true, let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid() {
            trackedApp = front
        }
        guard let app = trackedApp, !app.isTerminated else { return setNoTarget() }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var win: AXUIElement?
        if let w = AX.attr(appEl, kAXFocusedWindowAttribute) {
            win = (w as! AXUIElement)
        } else if let w = AX.attr(appEl, kAXMainWindowAttribute) {
            win = (w as! AXUIElement)
        } else {
            win = AX.standardWindows(pid: app.processIdentifier).first
        }
        guard let window = win else { return setNoTarget() }
        if let obs = observer, observedWindow.map({ !CFEqual($0, window) }) ?? true {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            if let old = observedWindow { AXObserverRemoveNotification(obs, old, kAXTitleChangedNotification as CFString) }
            AXObserverAddNotification(obs, window, kAXTitleChangedNotification as CFString, refcon)
            observedWindow = window
        }
        let title = AX.attr(window, kAXTitleAttribute) as? String ?? ""
        target = Target(app: app, window: window, title: title)
        let name = app.localizedName ?? "App"
        panelController.setHeader(title.isEmpty ? "Moving: \(name)" : "Moving: \(name) — \(title)")
    }

    private func setNoTarget() {
        target = nil
        panelController.setHeader("No window to move — click a window first")
    }

    private func targetScreen() -> NSScreen? {
        guard let t = target, let f = AX.frame(t.window) else { return NSScreen.main }
        return Geo.screen(containing: Geo.flip(f))
    }

    // MARK: Snapping and undo

    private func snap(_ zone: CGRect) {
        guard AX.trusted else { return needAccess() }
        refreshTarget()
        guard let t = target else { return NSSound.beep() }
        let current = AX.frame(t.window) ?? .zero
        let screen = Geo.screen(containing: Geo.flip(current))
        undoEntries = [UndoEntry(pid: t.app.processIdentifier, window: t.window, frame: current)]
        AX.withoutEnhancedUI(pid: t.app.processIdentifier) {
            AX.setFrame(t.window, Geo.axFrame(zone: zone, screen: screen, gap: gap))
        }
        if closeAfterSnap { hidePanel() }
    }

    private func undo() {
        let entries = undoEntries
        undoEntries = []
        for (pid, group) in Dictionary(grouping: entries, by: { $0.pid }) {
            AX.withoutEnhancedUI(pid: pid) { group.forEach { AX.setFrame($0.window, $0.frame) } }
        }
    }

    private func recordUndo(bundleIDs: Set<String>) {
        var entries: [UndoEntry] = []
        for bid in bundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                for w in AX.standardWindows(pid: app.processIdentifier) {
                    if let f = AX.frame(w) { entries.append(UndoEntry(pid: app.processIdentifier, window: w, frame: f)) }
                }
            }
        }
        undoEntries = entries
    }

    // MARK: Right-click menu

    private func rebuildMenu() {
        menu.removeAllItems()
        if !AX.trusted {
            menu.addItem(item("Grant Accessibility access…", #selector(openAccessibilitySettings)))
            menu.addItem(.separator())
        }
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
        sub.addItem(item("Save current arrangement…", #selector(saveWorkspace)))
        if !store.workspaces.isEmpty {
            let update = NSMenuItem(title: "Overwrite with current arrangement", action: nil, keyEquivalent: "")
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
        let launch = item("Launch apps that aren’t running", #selector(toggleLaunchMissing))
        launch.state = launchMissingApps ? .on : .off
        sub.addItem(launch)
        sub.addItem(item("Export workspaces…", #selector(exportWorkspaces)))
        sub.addItem(item("Import workspaces…", #selector(importWorkspaces)))
        parent.submenu = sub
        return parent
    }

    private func settingsItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false

        let gapItem = NSMenuItem(title: "Gap between windows", action: nil, keyEquivalent: "")
        let gapSub = NSMenu()
        for (label, value) in gapOptions {
            let g = item(label, #selector(setGap(_:)))
            g.representedObject = NSNumber(value: Double(value))
            g.state = abs(gap - value) < 0.5 ? .on : .off
            gapSub.addItem(g)
        }
        gapItem.submenu = gapSub
        sub.addItem(gapItem)

        let closeItem = item("Close panel after snapping", #selector(toggleCloseAfterSnap))
        closeItem.state = closeAfterSnap ? .on : .off
        sub.addItem(closeItem)

        let login = item("Launch at login", #selector(toggleLoginItem))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        sub.addItem(login)

        sub.addItem(item("Open Accessibility settings…", #selector(openAccessibilitySettings)))
        parent.submenu = sub
        return parent
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        return it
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
        panelController.setWorkspaces(store.workspaces)
    }

    @objc private func overwriteWorkspace(_ sender: NSMenuItem) {
        guard AX.trusted else { return needAccess() }
        guard let name = sender.representedObject as? String else { return }
        let windows = snapshot()
        guard !windows.isEmpty else { return }
        guard confirm("Overwrite “\(name)”?", "It will be replaced with the \(windows.count) windows open now.", button: "Overwrite") else { return }
        store.upsert(Workspace(name: name, saved: Date(), windows: windows))
        panelController.setWorkspaces(store.workspaces)
    }

    @objc private func deleteWorkspace(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        guard confirm("Delete “\(name)”?", "This can’t be undone.", button: "Delete") else { return }
        store.remove(named: name)
        panelController.setWorkspaces(store.workspaces)
    }

    private func restore(_ ws: Workspace) {
        guard AX.trusted else { return needAccess() }
        recordUndo(bundleIDs: Set(ws.windows.map { $0.bundleID }))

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
        if closeAfterSnap { hidePanel() }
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
        panelController.setWorkspaces(store.workspaces)
        info(n > 0 ? "Imported \(n) workspace\(n == 1 ? "" : "s")" : "Nothing imported",
             n > 0 ? "Workspaces with the same name were replaced." : "That file isn’t a Formation workspace export.")
    }

    // MARK: Settings

    @objc private func toggleCloseAfterSnap() { closeAfterSnap.toggle() }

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
