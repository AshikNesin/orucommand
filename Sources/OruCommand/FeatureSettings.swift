import AppKit
import ClipboardKit
import EmojiKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Clipboard

final class ClipboardSettingsModel: ObservableObject {
    private let feature: ClipboardFeature
    @Published var maxItems = Preferences.shared.clipboardMaxItems
    @Published var maxAgeDays = Preferences.shared.clipboardMaxAgeDays
    @Published var excluded: [ExcludedApp] = []
    @Published var isPaused = false
    @Published var count = 0

    struct ExcludedApp: Identifiable, Hashable {
        let id: String
        let name: String
        let path: String?
    }

    static let itemChoices = [100, 250, 500, 1000, 2000]
    static let ageChoices: [(days: Int, label: String)] = [(1, "1 day"), (7, "7 days"), (30, "30 days"), (90, "90 days"), (365, "1 year"), (0, "Forever")]

    init(feature: ClipboardFeature) {
        self.feature = feature
        refresh()
    }

    func refresh() {
        isPaused = feature.isPaused
        count = (try? feature.history?.count()) ?? 0
        // Password managers that aren't installed are still excluded, but not worth listing.
        excluded = Preferences.shared.clipboardExcludedApps.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return ExcludedApp(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), path: url.path)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func setMaxItems(_ value: Int) {
        maxItems = value
        Preferences.shared.clipboardMaxItems = value
        feature.applySettings()
        refresh()
    }

    func setMaxAgeDays(_ value: Int) {
        maxAgeDays = value
        Preferences.shared.clipboardMaxAgeDays = value
        feature.applySettings()
        refresh()
    }

    func setPaused(_ paused: Bool) {
        feature.setPaused(paused)
        isPaused = paused
    }

    func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        panel.message = "Copies made in these apps are never recorded."
        guard panel.runModal() == .OK else { return }
        var ids = Preferences.shared.clipboardExcludedApps
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !ids.contains(id) { ids.append(id) }
        }
        Preferences.shared.clipboardExcludedApps = ids
        feature.applySettings()
        refresh()
    }

    func remove(_ app: ExcludedApp) {
        Preferences.shared.clipboardExcludedApps.removeAll { $0 == app.id }
        feature.applySettings()
        refresh()
    }

    func clear() {
        feature.clearWithConfirmation()
        refresh()
    }
}

struct ClipboardPane: View {
    @ObservedObject var model: ClipboardSettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Record clipboard history", isOn: Binding(get: { !model.isPaused }, set: { model.setPaused(!$0) }))
                Picker("Keep up to", selection: Binding(get: { model.maxItems }, set: model.setMaxItems)) {
                    ForEach(ClipboardSettingsModel.itemChoices, id: \.self) { Text("\($0) items").tag($0) }
                }
                Picker("Keep for", selection: Binding(get: { model.maxAgeDays }, set: model.setMaxAgeDays)) {
                    ForEach(ClipboardSettingsModel.ageChoices, id: \.days) { Text($0.label).tag($0.days) }
                }
            } footer: {
                Text("Pinned items are kept until you unpin or delete them. History is stored only on this Mac, in OruCommand's own folder, readable only by you.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                if model.excluded.isEmpty {
                    Text("No installed apps are excluded.").foregroundStyle(.secondary)
                }
                ForEach(model.excluded) { app in
                    HStack(spacing: 8) {
                        if let path = app.path {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 20, height: 20)
                        }
                        Text(app.name)
                        Spacer()
                        Button { model.remove(app) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Record copies from \(app.name) again")
                    }
                }
                Button("Add App…", action: model.addApp)
            } header: {
                Text("Never record from")
            } footer: {
                Text("Anything a password manager marks as secret is skipped as well, whichever app it comes from.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent(model.count == 1 ? "1 item stored" : "\(model.count) items stored") {
                    Button("Clear History…", role: .destructive, action: model.clear).disabled(model.count == 0)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 540)
        .onAppear(perform: model.refresh)
    }
}

// MARK: - Permissions

final class PermissionsModel: ObservableObject {
    private let clipboard: ClipboardFeature
    @Published var accessibility = Accessibility.isGranted
    @Published var limitedMode = Preferences.shared.limitedMode
    private var modeObserver: NSObjectProtocol?
    @Published var pasteboard = PasteboardAccessState.notApplicable
    private var observer: NSObjectProtocol?

    init(clipboard: ClipboardFeature) {
        self.clipboard = clipboard
        // The user grants things in System Settings and comes back: check again then. No polling.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        modeObserver = NotificationCenter.default.addObserver(forName: Preferences.limitedModeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    deinit {
        if let modeObserver { NotificationCenter.default.removeObserver(modeObserver) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func refresh() {
        accessibility = Accessibility.isGranted
        limitedMode = Preferences.shared.limitedMode
        pasteboard = clipboard.history?.pasteboardAccess ?? .notApplicable
    }

    func grantAccessibility() {
        Accessibility.request()
        NSWorkspace.shared.open(Accessibility.settingsURL)
    }

    func openPasteboardSettings() { NSWorkspace.shared.open(PasteboardPrivacy.settingsURL) }

    var pasteboardStatus: (text: String, ok: Bool)? {
        switch pasteboard {
        case .notApplicable: return nil
        case .alwaysAllow: return ("Allowed", true)
        case .alwaysDeny: return ("Blocked", false)
        case .ask, .default, .unknown: return ("macOS will ask", false)
        }
    }
}

struct PermissionsPane: View {
    @ObservedObject var model: PermissionsModel

    var body: some View {
        Form {
            Section {
                if model.limitedMode {
                    PermissionRow(
                        title: "Accessibility", granted: nil, status: "Not used",
                        detail: "Limited access is on, so OruCommand doesn't ask for this: Return copies instead of pasting, and window management is hidden. Change it in General if this Mac lets you allow Accessibility.",
                        button: nil, action: {})
                } else {
                    PermissionRow(
                        title: "Accessibility", granted: model.accessibility, status: model.accessibility ? "Granted" : "Not granted",
                        detail: "Needed to move and resize windows, and to paste a clipboard item or emoji straight into the app you were in. Without it those actions tell you what's missing; launching apps, searching and copying all still work."
                            + (model.accessibility ? "" : " Can't allow it on this Mac? Choose Limited access in General."),
                        button: model.accessibility ? nil : "Grant Access…", action: model.grantAccessibility)
                }
            }
            if let status = model.pasteboardStatus {
                Section {
                    PermissionRow(
                        title: "Paste from Other Apps", granted: status.ok, status: status.text,
                        detail: "macOS decides whether an app may read what other apps copied. Clipboard history needs “Always Allow”; otherwise macOS asks each time, or records nothing. A change takes effect after OruCommand restarts.",
                        button: status.ok ? nil : "Open Settings…", action: model.openPasteboardSettings)
                }
            }
            Section {
                Text("That's everything. OruCommand asks for no Full Disk Access, contacts or calendars, and never uses the network.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: model.refresh)
    }
}

private struct PermissionRow: View {
    let title: String
    /// Nil for a permission that isn't in use.
    let granted: Bool?
    let status: String
    let detail: String
    let button: String?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: granted == nil ? "minus.circle.fill" : granted == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(granted == nil ? Color.secondary : granted == true ? Color.green : Color.orange)
                Text(title).fontWeight(.medium)
                Text(status).foregroundStyle(.secondary)
                Spacer()
                if let button { Button(button, action: action) }
            }
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Emoji

/// The row in General that sets the skin tone emoji are offered in.
struct SkinTonePicker: View {
    @State private var tone = Preferences.shared.emojiSkinTone
    let changed: () -> Void

    private static func sample(_ tone: SkinTone) -> String {
        guard let modifier = tone.modifier else { return "👋" }
        return "👋" + String(modifier)
    }

    var body: some View {
        Picker("Emoji skin tone", selection: Binding(get: { tone }, set: { new in
            tone = new
            Preferences.shared.emojiSkinTone = new
            changed()
        })) {
            ForEach(SkinTone.allCases, id: \.self) { tone in
                Text("\(SkinTonePicker.sample(tone))  \(tone == .none ? "Default" : tone.name.capitalized)").tag(tone)
            }
        }
    }
}
