#if !APP_STORE
import AppKit

/// Product adapter only: settings rules remain in shared.js; sync/update transactions are shared.
final class TempoBasics: NSObject {
    static let publicManifest = URL(string: "https://github.com/zengtianli/tempo-oss/releases/latest/download/release-manifest.json")!
    static let shared = TempoBasics()
    static let portable = ["enabled", "speed", "last", "step", "seek", "indicator", "rules", "off", "keys"]
    let defaults: UserDefaults
    let file: URL
    /// What Safari held when it was last read, and which store that was (see `capture`).
    let seenFile: URL
    let configuration: AppConfiguration
    let speed = NSTextField(string: "1")
    let message = AppLifecycleUI.detailLabel()
    let mediaHint = AppLifecycleUI.detailLabel()
    let indicator = NSSwitch()
    let refreshToggle = NSSwitch()
    let refreshKey = NSTextField(string: "r")
    let refreshDescription = AppLifecycleUI.detailLabel()
    let save = NSButton(title: String(localized: "Save Speed"), target: nil, action: nil)
    let saveKey = NSButton(title: String(localized: "Save Shortcut"), target: nil, action: nil)
    var refreshCount = 0
    var applyError: Error?
    private var storeWatches: [String: DispatchSourceFileSystemObject] = [:]
    private var storeChangeQueued = false
    private var installed = false
    lazy var shortcuts = AppShortcuts(defaults: defaults) { [weak self] in self?.refresh() }
    var source: AppUpdateSource {
        let env = ProcessInfo.processInfo.environment
        if env["APP_LIFECYCLE_SUPPORT_DIR"] != nil && env["TEMPO_BASICS_LIVE_UPDATES"] != "1" { return .privateCloud(channel: "isolated") }
        return Self.productionSource
    }
    /// Direct distribution reads the HTTPS feed registered in Info.plist (AppUpdateFeedURL, written from project.yml),
    /// so another Mac needs no iCloud or account; a build without it keeps the private iCloud default channel.
    static var productionSource: AppUpdateSource { AppUpdateFeed.source(fallback: .privateCloud(channel: "default")) }
    static var bundleID: String { Bundle.main.bundleIdentifier ?? "cyou.tianli.tempo" }
    override init() {
        let env = ProcessInfo.processInfo.environment
        if let suite = env["TEMPO_BASICS_SUITE"], suite != Bundle.main.bundleIdentifier { defaults = UserDefaults(suiteName: suite)! }
        else { defaults = .standard }
        let root = env["APP_LIFECYCLE_SUPPORT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tempo")
        file = root.appendingPathComponent("portable-settings.json")
        seenFile = root.appendingPathComponent("safari-settings.json")
        configuration = AppConfiguration(productID: "cyou.tianli.tempo", defaultsKeys: AppShortcuts.portableKeys,
            files: [AppConfigurationFile(url: file, keys: Self.portable, validateField: Self.validate)], defaults: defaults,
            validateDefault: { key, value in
                if key == AppShortcuts.enabledKey { guard value is NSNumber else { throw AppUpdateError("快捷键开关无效") } }
                else {
                    guard let b = value as? [String: Any], let k = b["key"] as? String, let m = b["modifiers"] as? NSNumber else { throw AppUpdateError("快捷键格式无效") }
                    try AppShortcuts.validate(.init(key: k, modifiers: NSEvent.ModifierFlags(rawValue: m.uintValue)))
                }
            })
        super.init()
        speed.setAccessibilityLabel(String(localized: "Playback speed"))
        indicator.setAccessibilityLabel(String(localized: "On-page speed indicator"))
        refreshToggle.setAccessibilityLabel(String(localized: "Refresh status in Tempo"))
        refreshKey.setAccessibilityLabel(String(localized: "⌘ + a letter or number"))
        configuration.onChange = { [weak self] in self?.refresh() }
        save.target = self; save.action = #selector(saveSpeed)
        // Return in the speed field saves, like the button next to it. The save button is not made the default
        // button: the settings window has a Return button of its own (「升级到新版…」 while an update is waiting),
        // and AppKit hands Return to a field's action before any default button (by its rule; not pressed on screen).
        // Return only: leaving the field without pressing it changes nothing.
        speed.target = self; speed.action = #selector(saveSpeed); speed.cell?.sendsActionOnEndEditing = false
        indicator.target = self; indicator.action = #selector(saveIndicator)
        refreshToggle.target = self; refreshToggle.action = #selector(toggleRefresh)
        saveKey.target = self; saveKey.action = #selector(changeKey)
    }
    static func validate(_ key: String, _ value: Any) throws {
        switch key {
        case "speed", "last", "step", "seek":
            let range: ClosedRange<Double> = key == "step" ? 0.01...1 : key == "seek" ? 1...600 : 0.1...16
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), range.contains(n.doubleValue), n.doubleValue.isFinite else { throw AppUpdateError("\(key) 超出有效范围") }
        case "enabled", "indicator":
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw AppUpdateError("开关格式无效") }
        case "rules":
            guard let rules = value as? [String: Any] else { throw AppUpdateError("网站规则无效") }
            for (_, speed) in rules { try validate("speed", speed) }
        case "off": guard let map = value as? [String: Bool], map.values.allSatisfy({ $0 }) else { throw AppUpdateError("停用网站列表无效") }
        case "keys":
            guard let keys = value as? [String: String], Set(keys.values.filter { !$0.isEmpty }).count == keys.values.filter({ !$0.isEmpty }).count else { throw AppUpdateError("媒体快捷键重复或格式无效") }
        default: throw AppUpdateError("不可迁移字段")
        }
    }
    func settings() throws -> [String: Any] {
        let result = try CLI.execute(["show", "--json"])
        return (try JSONSerialization.jsonObject(with: Data(result.out.utf8)) as! [String: Any])["settings"] as! [String: Any]
    }
    /// Safari → the portable file; Safari is only read. Three-way per key against what Safari held last time: a key changed
    /// in Safari since then is taken over; a portable value that never got into Safari (iCloud or an import set it while the
    /// store was missing, busy or unsupported) stays and waits for `push`, so a failed write is not mistaken for an edit
    /// made here and sent back to iCloud. In a store not seen before (first created, or lost and created again), a key it
    /// has no row for is only the default, not somebody's choice. Returns whether the portable file changed.
    @discardableResult func capture() throws -> Bool {
        let safari = try settings().filter { Self.portable.contains($0.key) }
        let path = try Store.locate(profile: "Default")
        let store = (try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)?.stringValue ?? ""
        let seen = Self.object(seenFile), last = seen?["values"] as? [String: Any]
        let known = seen?["store"] as? String == store
        let stored: Set<String> = try known ? [] : storedKeys(path)
        let current = Self.object(file)   // read last: a sync pass may write it meanwhile
        var value = safari
        if let current {
            for key in Self.portable {
                let missing = !known && !stored.contains(key)
                if !missing && !Self.same(safari[key], last?[key]) { continue }
                let waiting = last != nil && !Self.same(current[key], last?[key])
                if waiting || (missing && configuration.enabled) { value[key] = current[key] }
            }
        }
        let changed = current.map { !NSDictionary(dictionary: $0).isEqual(to: value) } ?? true
        if changed {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: file, options: .atomic)
        }
        try remember(safari, store: store)
        return changed
    }
    /// The portable file → Safari, only the keys `capture` left waiting. Returns whether anything was written.
    private func push() throws -> Bool {
        guard let current = Self.object(file), let seen = Self.object(seenFile),
              let store = seen["store"] as? String, var last = seen["values"] as? [String: Any] else { return false }
        let waiting = Self.portable.filter { !Self.same(current[$0], last[$0]) }
        guard !waiting.isEmpty else { return false }
        for key in waiting { if let item = current[key] { try Self.validate(key, item) } }
        // The local command channel is a per-device capability and never travels through iCloud: Safari's own value goes back.
        var value = try settings().filter { Self.portable.contains($0.key) || $0.key == "remote" }
        for key in waiting { value[key] = current[key]; last[key] = current[key] }
        let incoming = file.deletingLastPathComponent().appendingPathComponent("apply-settings.json")
        try JSONSerialization.data(withJSONObject: value).write(to: incoming, options: .atomic)
        defer { try? FileManager.default.removeItem(at: incoming) }
        _ = try CLI.execute(["import", incoming.path, "--json"])
        try remember(last, store: store)
        return true
    }
    /// Both directions. A failure stays in `applyError` and the values keep waiting: the next refresh, launch, store change
    /// or command tries again. Returns whether the portable file took something over from Safari.
    @discardableResult func exchange() -> Bool {
        var changed = false
        do {
            changed = try capture()
            if try push() { changed = try capture() || changed }   // the stored form of what was written
            applyError = nil
        } catch { applyError = error }
        return changed
    }
    func apply() throws {
        exchange()
        if let applyError { throw applyError }
    }
    private func remember(_ values: [String: Any], store: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["store": store, "values": values] as [String: Any], options: [.sortedKeys])
        if (try? Data(contentsOf: seenFile)) != data { try data.write(to: seenFile, options: .atomic) }
    }
    private func storedKeys(_ path: String) throws -> Set<String> {
        let store = try Store(path: path, writable: false)
        defer { store.close() }
        return Set(try store.rows().keys)
    }
    private static func object(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a else { return b == nil }
        guard let b else { return false }
        return (a as AnyObject).isEqual(b)
    }
    func command(_ args: [String]) -> Int32 {
        do { try capture() } catch { // Update checks still work before Safari has created its store.
            // So does the 界面语言 row: it is the app's own preference (AppleLanguages), not a Safari setting.
            if args.first == "config", args.dropFirst().first != "language" { print("{\"ok\":false,\"error\":\"Safari settings unavailable\"}"); return 4 }
        }
        var product = AppLifecycleCLI.Product(command: "tempo", name: "Tempo · 倍速", configuration: configuration, updateSource: source)
        // `update options` announces its change the same way, but has nothing to do with Safari: no exchange, no failure from it.
        if args.first == "config" { product.changed = { [weak self] in _ = self?.exchange() } }
        // `changed` runs before the shared layer prints its success: a write Safari did not take is reported as the failure it is.
        let out = product.out, err = product.err, json = args.contains("--json")
        var refused = false
        let leaving = Array(args.prefix(3)) == ["config", "sync", "off"]   // done once the switch is off, whatever still waits for Safari
        product.out = { [weak self] line in
            guard !leaving, let error = self?.applyError else { out(line); return }
            refused = true
            let reason = (error as? CLIFailure)?.message ?? error.localizedDescription
            let message = "Tempo 已记下这份配置，但没有写进 Safari，Safari 里的设置没变：\(reason)。下次打开或刷新 Tempo、或再运行 config 写命令时会重试"
            guard json else { err(message); return }
            guard var body = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], body["ok"] as? Bool == true else { out(line); return }
            body["ok"] = false; body["error"] = ["code": "apply_failed", "message": message]
            if body["imported"] != nil { body["imported"] = false }
            let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])) ?? Data("{\"ok\":false}".utf8)
            out(String(decoding: data, as: UTF8.self))
        }
        let code = importCommand(args, product: product) ?? AppLifecycleCLI.run(args, product: product)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        return refused || (applyError != nil && !leaving) ? 1 : code
    }
    func install() {
        exchange()
        AppLifecycleUI.shared.productGroups = { [weak self] in self?.groups() ?? [] }
        AppLifecycleUI.shared.willShow = { [weak self] in self?.refresh() }
        AppUpdateFeed.seedDailyCheck(bundleID: Self.bundleID)  // first open: check daily while the window app runs; a changed choice stays
        AppLifecycleUI.install(name: String(localized: "Tempo"), configuration: configuration, updateSource: source)
        AppLifecycleCLI.follow(configuration)
        shortcuts.installMenu()
        installed = true
        watchStore()
    }
    /// Event driven and limited to the window app's lifetime: no daemon, repeating timer or Safari launch.
    /// Safari keeps the store in WAL mode, so a write only touches the contents of LocalStorage.db-wal (or, at a checkpoint,
    /// LocalStorage.db) and never the folder; the folder tells when one of them is created again. Called again from
    /// `refresh`, for a store that did not exist yet at launch.
    private func watchStore() {
        guard installed, let path = try? Store.locate(profile: "Default") else { return }
        for target in [URL(fileURLWithPath: path).deletingLastPathComponent().path, path, path + "-wal"] where storeWatches[target] == nil {
            let fd = open(target, O_EVTONLY)
            guard fd >= 0 else { continue }
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            watch.setEventHandler { [weak self, weak watch] in
                guard let self, let watch else { return }
                if watch.data.contains(.delete) || watch.data.contains(.rename) { watch.cancel(); self.storeWatches[target] = nil }
                self.watchStore()
                self.storeChanged()
            }
            watch.setCancelHandler { close(fd) }; watch.resume(); storeWatches[target] = watch
        }
    }
    /// A held key writes many times a second: one pass a moment after the first of them.
    private func storeChanged() {
        guard !storeChangeQueued else { return }
        storeChangeQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.storeChangeQueued = false
            let failed = self.applyError != nil
            self.exchange()
            if failed || self.applyError != nil { self.showStatus() }
            self.configuration.reconcile()
        }
    }
    func groups() -> [NSView] {
        speed.widthAnchor.constraint(equalToConstant: 65).isActive = true
        refreshKey.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let edit = NSStackView(views: [speed, save]); edit.spacing = 8
        let key = NSStackView(views: [refreshKey, saveKey]); key.spacing = 8
        return [AppLifecycleUI.group(String(localized: "Safari Playback"), rows: [
            AppLifecycleUI.row(String(localized: "Playback speed"), detail: message, accessory: edit),
            AppLifecycleUI.row(String(localized: "On-page speed indicator"), accessory: indicator),
            AppLifecycleUI.row(String(localized: "Media shortcuts"), detail: mediaHint)]),
            AppLifecycleUI.group(String(localized: "App Shortcuts"), rows: [
                AppLifecycleUI.row(String(localized: "Refresh status in Tempo"), detail: refreshDescription, accessory: refreshToggle),
                AppLifecycleUI.row(String(localized: "⌘ + a letter or number"), accessory: key)])]
    }
    func refresh() {
        refreshCount += 1
        watchStore()
        if exchange() { configuration.reconcile() }   // Safari's own changes go on to iCloud
        Remote.ui = nil
        do {
            let s = try settings(); speed.stringValue = String(describing: s["speed"]!); indicator.state = (s["indicator"] as? Bool) == true ? .on : .off
            // Raw Safari configs already carry forward-compatible keys. Only consume a small,
            // localized data object; absent, oversized or malformed copy uses the shipped strings.
            if let locales = s["ui"] as? [String: Any],
               let local = locales[LifecycleText.language.rawValue] as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: local), data.count <= 2048 {
                Remote.ui = try? JSONDecoder().decode(FeedUI.self, from: data)
            }
            showStatus()
        } catch { message.stringValue = String(localized: "Safari settings are not ready. \(Self.guiError(error))") }
        mediaHint.stringValue = T("playback.keys", String(localized: "In Safari’s Tempo toolbar panel, open Shortcuts & Settings. The tempo keys and bind commands use the same settings."))
        refreshToggle.state = shortcuts.enabled ? .on : .off; refreshKey.stringValue = shortcuts.binding.key
        refreshDescription.stringValue = shortcuts.displayText
        // ⌘R (Actions › Refresh) lands here; the main window's Safari status line follows the same key.
        NotificationCenter.default.post(name: .tempoRefresh, object: self)
    }
    /// The line under the speed field when the last action left nothing else to say.
    private func showStatus() {
        if let applyError { message.stringValue = String(localized: "Could not apply settings to Safari. \(Self.guiError(applyError))") }
        else { message.stringValue = T("playback.speed", String(localized: "Shared with Safari’s Tempo panel. Speed range: 0.1–16×.")) }
    }
    @objc func saveSpeed() {
        do { _ = try CLI.execute(["speed", speed.stringValue, "--json"]); try capture(); configuration.reconcile(); refresh() }
        catch { message.stringValue = String(localized: "Not saved. Your previous settings are unchanged. \(Self.guiError(error))") }
    }
    @objc func saveIndicator() {
        do { _ = try CLI.execute(["set", "indicator", indicator.state == .on ? "on" : "off", "--json"]); exchange(); configuration.reconcile(); showStatus() }
        catch { indicator.state = indicator.state == .on ? .off : .on; message.stringValue = String(localized: "Not saved. Your previous settings are unchanged. \(Self.guiError(error))") }
    }
    @objc func toggleRefresh() { shortcuts.setEnabled(refreshToggle.state == .on); refreshDescription.stringValue = shortcuts.displayText }
    @objc func changeKey() {
        do { try shortcuts.setBinding(.init(key: refreshKey.stringValue.lowercased(), modifiers: .command)); refreshDescription.stringValue = shortcuts.displayText; showStatus() }
        catch { message.stringValue = String(localized: "Shortcut not saved. Choose an unused ⌘ shortcut with one letter or number. Your previous shortcut is unchanged.") }
    }
    /// UI recovery guidance stays separate from the CLI's stable error codes and output strings.
    static func guiError(_ error: Error) -> String {
        guard let failure = error as? CLIFailure else {
            return String(localized: "Check the settings and try again. Your saved settings are unchanged.")
        }
        switch failure.code {
        case "store_missing":
            return String(localized: "Open Tempo’s panel in Safari and change a setting to create its settings store.")
        case "store_unreadable":
            return String(localized: "Tempo cannot access Safari’s settings. Check Full Disk Access in System Settings, then try again.")
        case "store_unsupported":
            return String(localized: "Safari’s settings format has changed. Update Tempo before trying again.")
        case "bad_value", "out_of_range":
            return String(localized: "Enter a playback speed from 0.1 to 16.")
        case "engine_missing", "engine_failed":
            return String(localized: "Tempo could not load its settings engine. Reinstall Tempo, then try again.")
        default:
            return String(localized: "Check the settings and try again. Your saved settings are unchanged.")
        }
    }
    /// A re-identified fixture must validate the public package against the production identity, while
    /// keeping preference writes in its disposable identity. Same fetch/parser as the production checker.
    static func liveUpdateSelfTest() -> Never {
        guard ProcessInfo.processInfo.environment["APP_LIFECYCLE_SUPPORT_DIR"] != nil,
              ProcessInfo.processInfo.environment["TEMPO_BASICS_SUITE"]?.hasPrefix("test.") == true else { exit(2) }
        var done = false
        var result: [String: Any] = [:]
        var code: Int32 = 1
        AppUpdateChecker.fetch(publicManifest) { response in
            defer { done = true }
            do {
                let data = try response.get()
                let release = try AppUpdateChecker.manifest(data, at: publicManifest, bundleID: "cyou.tianli.tempo")
                result = ["version": release.version, "build": release.build, "bundle_id": release.bundleID ?? "",
                          "download_url": release.downloadURL?.absoluteString ?? "", "sha256": release.sha256 ?? "",
                          "source_url": publicManifest.absoluteString]
                code = 0
            } catch { result = ["error": error.localizedDescription] }
        }
        let limit = Date().addingTimeInterval(25)
        while !done && Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        let data = (try? JSONSerialization.data(withJSONObject: result, options: .sortedKeys)) ?? Data("{}".utf8)
        print(String(decoding: data, as: UTF8.self)); exit(code)
    }
    static func selfTest() {
        guard let out = ProcessInfo.processInfo.environment["SOP_OUT_DIR"], ProcessInfo.processInfo.environment["APP_LIFECYCLE_SUPPORT_DIR"] != nil,
              ProcessInfo.processInfo.environment["TEMPO_STORE"] != nil, ProcessInfo.processInfo.environment["TEMPO_BASICS_SUITE"]?.hasPrefix("test.") == true else { exit(2) }
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let menu = NSMenu(); let app = NSMenuItem(); app.submenu = NSMenu(); menu.addItem(app); NSApp.mainMenu = menu
        let b = shared; b.install(); b.refresh()
        var checks: [String: Bool] = [:]
        b.speed.stringValue = "1.75"; b.save.performClick(nil)
        checks["settings.interaction"] = (try? b.settings()["speed"] as? Double) == 1.75
        let before = try? b.settings() as NSDictionary
        b.speed.stringValue = "bad"; b.save.performClick(nil)
        checks["settings.error_preserves_data"] = (try? b.settings() as NSDictionary) == before
        // A store that cannot be written: the switch goes back to what is stored, and the next save clears the failure line.
        b.refresh()
        if let path = try? Store.locate(profile: "Default") {
            let calm = b.message.stringValue, shown = b.indicator.state, other: NSControl.StateValue = shown == .on ? .off : .on
            chmod(path, 0o444)
            b.indicator.state = other; b.saveIndicator()
            checks["settings.failed_switch_goes_back"] = b.indicator.state == shown && b.message.stringValue != calm
            chmod(path, 0o644)
            b.indicator.state = other; b.saveIndicator()
            checks["settings.save_clears_failure"] = b.indicator.state == other && b.message.stringValue == calm
            b.indicator.state = shown; b.saveIndicator()
        }
        _ = try? CLI.execute(["speed", "2", "--json"])
        let count = b.refreshCount; b.shortcuts.performAction()
        checks["shortcuts.action_path"] = b.refreshCount == count + 1 && b.speed.stringValue == "2"
        b.speed.stringValue = "1.75"; b.save.performClick(nil)
        b.refreshToggle.state = .off; b.toggleRefresh()
        let disabled = b.shortcuts.menuItem?.keyEquivalent == "" && !b.shortcuts.enabled
        b.refreshToggle.state = .on; b.toggleRefresh()
        checks["shortcuts.disable_restore"] = disabled && b.shortcuts.enabled && b.shortcuts.menuItem?.keyEquivalent == "r"
        b.refreshKey.stringValue = "k"; b.saveKey.performClick(nil)
        checks["shortcuts.custom_binding"] = b.shortcuts.binding.key == "k" && b.shortcuts.menuItem?.keyEquivalent == "k" && b.refreshDescription.stringValue.contains("⌘K")
        b.refreshKey.stringValue = "r"; b.saveKey.performClick(nil)
        do { try b.shortcuts.setBinding(.init(key: "q", modifiers: .command)); checks["shortcuts.conflict_or_reserved_keys"] = false }
        catch { checks["shortcuts.conflict_or_reserved_keys"] = b.shortcuts.binding.key == "r" }
        do {
            let root = URL(fileURLWithPath: out); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                for (name, result) in try AppLifecycleUI.shared.offscreenSnapshot(to: root.appendingPathComponent("settings-\(label).png"), appearance: appearance) { checks["ui.\(label).\(name)"] = result }
            }
            checks["ui.never_visible_or_key"] = NSApp.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow }
            AppLifecycleUI.shared.checkForUpdates(present: false)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let history = AppUpdatePreferences.status(Bundle.main.bundleIdentifier!, source: b.source)["history"] as? [String: Any]
            checks["updates.actual_check_action"] = history?["last_attempt_at"] != nil
            // HTTPS feed (shared AppUpdateFeed): registered, parsed by the production rules, daily check seeded on first open.
            checks.merge(AppUpdateFeed.selfTest(bundleID: Self.bundleID)) { $1 }
            // The registered feed is the public release manifest every direct build since 0.1.4 reads.
            if case .manifest(let url) = Self.productionSource {
                checks["update.source_public_release"] = url == Self.publicManifest
            } else { checks["update.source_public_release"] = false }
            // Keys, sent as key events: Return in the speed field, ⌘R through the menu (owner-standard rule 6).
            checks.merge(TempoGestureSelfTest.run(b)) { $1 }
            checks["import.file_drop_and_cancel"] = try b.testImportDrop(in: root)
            // Closing the actual offscreen settings windows exercises the normal close path.
            NSApp.windows.forEach { $0.performClose(nil) }
            checks["ui.close_action"] = NSApp.windows.allSatisfy { !$0.isVisible }
            let data = try JSONSerialization.data(withJSONObject: ["checks": checks], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: root.appendingPathComponent("ui-self-test.json")); print(String(decoding: data, as: UTF8.self))
        } catch { fputs("\(error)\n", stderr); exit(1) }
        exit(checks.values.allSatisfy { $0 } ? 0 : 1)
    }
}
#endif
