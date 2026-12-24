import AppKit
import CoreServices

struct AppEntry: Equatable {
    /// The real path, with symlinks resolved (Safari lives outside /Applications).
    let path: String
    /// The name Finder shows.
    let name: String
    /// The file name without ".app", when it differs from `name` (localised system apps).
    let fileName: String?
}

struct SettingsPane: Equatable {
    let id: String
    let name: String
    /// What to open: an `x-apple.systempreferences:` URL or a .prefPane file.
    let url: URL
    /// The bundle on disk, for its icon.
    let path: String
}

/// The apps and System Settings panes on this Mac, held in memory. Scanned once at launch on a
/// background queue and again when one of the Applications folders changes. No polling.
final class AppIndex {
    private(set) var apps: [AppEntry] = []
    private(set) var panes: [SettingsPane] = []
    /// App paths in the order macOS has seen them used, most used first.
    private(set) var systemMostUsed: [String] = []
    /// Called on the main thread after either list changes.
    var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "io.nesin.OruCommand.index", qos: .userInitiated)
    private var stream: FSEventStreamRef?
    private var rescanPending = false

    static var appRoots: [String] {
        // Safari lives in a cryptex; its link in /Applications is hidden, so a scan there misses it.
        ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications",
         "/System/Cryptexes/App/System/Applications", "/System/Library/CoreServices/Applications"]
    }
    /// Apps people expect to find that live outside the Applications folders.
    static let extraApps = ["/System/Library/CoreServices/Finder.app"]
    static var legacyPaneRoots: [String] {
        ["/Library/PreferencePanes", NSHomeDirectory() + "/Library/PreferencePanes"]
    }
    static let settingsExtensions = "/System/Library/ExtensionKit/Extensions"

    /// Scans in the background. `ready` runs on the main thread once the apps are in; the
    /// settings panes follow a moment later.
    func start(ready: @escaping () -> Void) {
        queue.async { [self] in
            let apps = AppIndex.scanApps()
            let mostUsed = AppIndex.systemMostUsed(apps, limit: 12)
            DispatchQueue.main.async {
                self.apps = apps
                self.systemMostUsed = mostUsed
                self.onChange?()
                ready()
            }
            let panes = AppIndex.scanPanes()
            DispatchQueue.main.async {
                self.panes = panes
                self.onChange?()
                self.watch()
            }
        }
    }

    // MARK: Scanning

    static func scanApps() -> [AppEntry] {
        var found: [AppEntry] = []
        var seen = Set<String>()
        func add(_ url: URL, localizedName: String?) {
            let path = url.resolvingSymlinksInPath().path
            guard seen.insert(path).inserted else { return }
            let fileName = url.deletingPathExtension().lastPathComponent
            var name = localizedName ?? fileName
            if name.hasSuffix(".app") { name.removeLast(4) }
            found.append(AppEntry(path: path, name: name, fileName: name == fileName ? nil : fileName))
        }
        func scan(_ directory: URL, depth: Int) {
            let keys: [URLResourceKey] = [.isDirectoryKey, .localizedNameKey]
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
            for child in children {
                if child.pathExtension == "app" {
                    add(child, localizedName: (try? child.resourceValues(forKeys: [.localizedNameKey]))?.localizedName)
                } else if depth > 0, (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    scan(child, depth: depth - 1)
                }
            }
        }
        for root in appRoots { scan(URL(fileURLWithPath: root), depth: 2) }
        for extra in extraApps where FileManager.default.fileExists(atPath: extra) {
            let url = URL(fileURLWithPath: extra)
            add(url, localizedName: (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName)
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// System Settings panes are app extensions since macOS 13; each opens through the
    /// `x-apple.systempreferences:` URL scheme with its bundle id. Third-party panes are still
    /// .prefPane bundles, opened as files.
    static func scanPanes() -> [SettingsPane] {
        var found: [SettingsPane] = []
        var names = Set<String>()
        let manager = FileManager.default

        if let extensions = try? manager.contentsOfDirectory(atPath: settingsExtensions) {
            for file in extensions where file.hasSuffix(".appex") {
                let path = settingsExtensions + "/" + file
                guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
                      let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
                      attributes["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui",
                      let id = info["CFBundleIdentifier"] as? String,
                      let url = URL(string: "x-apple.systempreferences:" + id) else { continue }
                if let settings = attributes["SettingsExtensionAttributes"] as? [String: Any],
                   settings["allowsXAppleSystemPreferencesURLScheme"] as? Bool == false { continue }
                let localized = Bundle(path: path)?.localizedInfoDictionary
                let name = (localized?["CFBundleDisplayName"] ?? localized?["CFBundleName"]
                    ?? info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String
                // A few extensions have no proper name, only an identifier such as
                // "HeadphoneSettingsExtension". Those aren't panes a person would look for.
                guard let name, !name.isEmpty, !AppIndex.looksLikeIdentifier(name), names.insert(name).inserted else { continue }
                found.append(SettingsPane(id: id, name: name, url: url, path: path))
            }
        }
        for root in legacyPaneRoots {
            guard let panes = try? manager.contentsOfDirectory(atPath: root) else { continue }
            for file in panes where file.hasSuffix(".prefPane") {
                let path = root + "/" + file
                let bundle = Bundle(path: path)
                let name = (bundle?.localizedInfoDictionary?["CFBundleName"] ?? bundle?.infoDictionary?["CFBundleName"]) as? String
                    ?? String(file.dropLast(9))
                guard names.insert(name).inserted else { continue }
                found.append(SettingsPane(id: bundle?.bundleIdentifier ?? path, name: name,
                                          url: URL(fileURLWithPath: path), path: path))
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func looksLikeIdentifier(_ name: String) -> Bool {
        guard !name.contains(" ") else { return false }
        return name.hasSuffix("Extension") || name.hasSuffix("Settings") || name.hasSuffix("Preferences") || name.contains("_")
    }

    /// The apps macOS itself has seen used most, from Spotlight's own use count and last-used
    /// date. A starting point for "most used" before OruCommand has any history of its own.
    static func systemMostUsed(_ apps: [AppEntry], limit: Int) -> [String] {
        let now = Date()
        var scored: [(path: String, score: Double)] = []
        for app in apps {
            guard let item = MDItemCreate(nil, app.path as CFString),
                  let last = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { continue }
            let count = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.doubleValue ?? 1
            let age = max(0, now.timeIntervalSince(last))
            scored.append((app.path, log2(1 + count) * pow(0.5, age / (14 * 24 * 3600))))
        }
        return scored.sorted { $0.score > $1.score }.prefix(limit).map(\.path)
    }

    // MARK: Watching

    private func watch() {
        guard stream == nil else { return }
        let paths = (AppIndex.appRoots + AppIndex.legacyPaneRoots) as CFArray
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<AppIndex>.fromOpaque(info).takeUnretainedValue().foldersChanged()
        }
        // Two seconds of latency: installers touch many files, and one rescan at the end is enough.
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagIgnoreSelf)) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    /// On the index queue.
    private func foldersChanged() {
        guard !rescanPending else { return }
        rescanPending = true
        queue.asyncAfter(deadline: .now() + 1) { [self] in
            rescanPending = false
            let apps = AppIndex.scanApps()
            let panes = AppIndex.scanPanes()
            DispatchQueue.main.async {
                guard apps != self.apps || panes != self.panes else { return }
                self.apps = apps
                self.panes = panes
                IconCache.shared.removeAll()
                self.onChange?()
            }
        }
    }

    /// The apps kept in the Dock, in Dock order: a first guess at "most used" before any history.
    static func dockApps() -> [String] {
        guard let tiles = UserDefaults(suiteName: "com.apple.dock")?.array(forKey: "persistent-apps") else { return [] }
        return tiles.compactMap { tile in
            guard let data = (tile as? [String: Any])?["tile-data"] as? [String: Any],
                  let file = data["file-data"] as? [String: Any],
                  let string = file["_CFURLString"] as? String,
                  let url = URL(string: string), url.isFileURL else { return nil }
            return url.resolvingSymlinksInPath().path
        }
    }
}
