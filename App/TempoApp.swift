import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import OSLog

/// Tempo lives in Safari. This app only carries the extension, reports whether it is switched on and
/// opens the right Safari settings page.
let extensionIdentifier = "cyou.tianli.tempo.extension"

/// Safari lists an extension from outside the App Store only when its app is notarized. Safari's own state
/// call still answers "not enabled" for a build it has not listed, so this is checked separately.
func isNotarized(_ url: URL = Bundle.main.bundleURL) -> Bool {
    #if APP_STORE
    // Store distribution is validated by Apple, not Developer ID notarization.
    return true
    #else
    var code: SecStaticCode?
    var requirement: SecRequirement?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString("notarized" as CFString, [], &requirement) == errSecSuccess,
          let requirement else { return false }
    return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    #endif
}

/// `Tempo status [--json]` answers from the command line without opening a window:
/// exit 0 = enabled in Safari, 1 = installed but not enabled, 2 = Safari could not report it,
/// 3 = this build is not notarized, so Safari does not list it.
/// Every other command reads or changes the settings and is in TempoCLI.swift.
/// The window opens only when there are no arguments at all (or only the flags the system adds on launch);
/// an option nobody knows in first place is a usage error (exit 2), like anywhere else.
@main
enum Main {
    /// ~/.local/bin/tempo is a symlink into the app. Started through it, the process would take the
    /// symlink's folder for its bundle and Safari would not accept it as the extension's app, so it starts
    /// itself again at the real path first.
    static func reexecAtRealPath() {
        #if !APP_STORE
        guard getenv("TEMPO_REEXEC") == nil else { return }
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&path, &size) == 0, let real = realpath(path, nil) else { return }
        defer { free(real) }
        guard strcmp(path, real) != 0 else { return }
        setenv("TEMPO_REEXEC", "1", 1)
        execv(real, CommandLine.unsafeArgv)   // returns only on failure; then carry on in place
        #endif
    }

    /// Arguments the system or Xcode may hand to an app it launches: `-psn_0_1234`,
    /// `-NSDocumentRevisionsDebugMode YES`, `-AppleLanguages (zh)`. Any other word that starts with a dash was
    /// typed by a caller and is a usage error, never a reason to open the window.
    static func isLaunchFlag(_ word: String) -> Bool {
        ["-psn_", "-NS", "-Apple"].contains { word.hasPrefix($0) }
    }

    /// The window. Tests set TEMPO_NO_WINDOW, so a wrong turn in the routing below shows up as exit 70
    /// instead of a window on screen.
    static func openWindow() -> Never {
        if getenv("TEMPO_NO_WINDOW") != nil { exit(70) }
        TempoApp.main()
        exit(0)
    }

    static func main() {
        #if !APP_STORE
        if CommandLine.arguments.dropFirst().first == "-lane_quiet", LaneSignal.quiet,
           Bundle.main.bundleIdentifier == "cyou.tianli.tempo.lane" {
            let scratch = Bundle.main.bundleURL.deletingLastPathComponent()
            setenv("APP_LIFECYCLE_SUPPORT_DIR", scratch.appendingPathComponent("support").path, 1)
            setenv("APP_LIFECYCLE_CLOUD_DIR", scratch.appendingPathComponent("cloud").path, 1)
            setenv("TEMPO_STORE", scratch.appendingPathComponent("LocalStorage.db").path, 1)
            if CommandLine.arguments.contains("--container-ready"),
               let installed = UserDefaults.standard.string(forKey: "tempo_source_app") {
                quietLaunch(installed: URL(fileURLWithPath: installed))
            }
            openWindow()
        }
        if CommandLine.arguments.dropFirst().first == "--l10n-self-test" { TempoLocalizationAcceptance.run() }
        if CommandLine.arguments.dropFirst().first == "--ui-self-test" { TempoBasics.selfTest(); exit(0) }
        if CommandLine.arguments.dropFirst().first == "--update-source-self-test" { TempoBasics.liveUpdateSelfTest() }
        // `tempo feed <latest.json>`: read a release record with this app's own parser before it is published.
        if AppUpdateFeed.handles(CommandLine.arguments.dropFirst().first) {
            exit(AppUpdateFeed.run(Array(CommandLine.arguments.dropFirst()), bundleID: TempoBasics.bundleID))
        }
        if AppLifecycleCLI.handles(CommandLine.arguments.dropFirst().first) {
            exit(TempoBasics.shared.command(Array(CommandLine.arguments.dropFirst())))
        }
        #endif
        #if APP_STORE
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--store-self-test"] { StoreSelfTest.run() }
        guard args.isEmpty || args.first.map(isLaunchFlag) == true else {
            FileHandle.standardError.write(Data("Tempo App Store edition has no command-line interface. Open the app to manage the Safari extension.\n".utf8))
            exit(2)
        }
        openWindow()
        #else
        reexecAtRealPath()
        let args = Array(CommandLine.arguments.dropFirst())
        let json = args.contains("--json")
        switch args.first {
        case nil:
            openWindow()
        case "status":
            // `status` takes --json and nothing else.
            if let extra = args.dropFirst().first(where: { $0 != "--json" }) {
                CLI.fail(extra.hasPrefix("-")
                    ? CLIFailure(exit: 2, code: "unknown_option", message: "不认识的参数 \(extra)")
                    : CLIFailure(exit: 2, code: "bad_arguments", message: "用法：tempo status [--json]"), json: json)
            }
        case "--help", "-h", "help":
            print(CLI.usage)
            print(AppLifecycleCLI.help("tempo"))
            exit(0)
        case .some(let word) where !word.hasPrefix("-"):
            CLI.run(args)   // settings commands; an unknown one exits 2
        case .some(let word) where isLaunchFlag(word):
            openWindow()    // launched as an app with system-supplied flags
        case .some(let word):
            CLI.fail(CLIFailure(exit: 2, code: "unknown_option", message: CLI.options.contains(word)
                ? "\(word) 要写在命令之后，例如 tempo show \(word)"
                : "不认识的参数 \(word)"), json: json)
        }
        if !isNotarized() {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            print(args.contains("--json")
                ? "{\"version\":\"\(version)\",\"enabled\":null,\"notarized\":false}"
                : "Tempo \(version): this build is not notarized, so Safari does not list the extension. Run scripts/notarize.sh and install again.")
            exit(3)
        }
        var code: Int32 = 2
        var line = ""
        var done = false
        SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: extensionIdentifier) { state, error in
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            if let state {
                code = state.isEnabled ? 0 : 1
                line = args.contains("--json")
                    ? "{\"version\":\"\(version)\",\"enabled\":\(state.isEnabled)}"
                    : "Tempo \(version): \(state.isEnabled ? "enabled in Safari" : "installed, not enabled in Safari")"
            } else {
                let reason = (error?.localizedDescription ?? "no answer").replacingOccurrences(of: "\"", with: "'")
                line = args.contains("--json")
                    ? "{\"version\":\"\(version)\",\"enabled\":null,\"error\":\"\(reason)\"}"
                    : "Tempo \(version): Safari did not report the extension (\(reason))"
            }
            done = true
        }
        let deadline = Date().addingTimeInterval(8)
        while !done && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        if !done {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            line = json
                ? "{\"version\":\"\(version)\",\"enabled\":null,\"error\":\"Safari did not answer within 8 s\"}"
                : "Tempo: Safari did not answer within 8 s"
        }
        print(line)
        exit(code)
        #endif
    }

    #if !APP_STORE
    /// The shared sampler launches a private LSUIElement clone. Mount the normal main view
    /// offscreen and use the real Safari reply and its layout as the readiness boundary.
    @MainActor static func quietLaunch(installed: URL) -> Never {
        setenv("TEMPO_RESOURCES", installed.appendingPathComponent("Contents/PlugIns/TempoExtension.appex/Contents/Resources").path, 1)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        TempoBasics.shared.install()

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        var announced = false
        let root = ContentView(source: installed) {
            guard !announced, let host = window.contentView else { return }
            host.layoutSubtreeIfNeeded()
            guard !host.bounds.isEmpty, !window.isVisible else { return }
            announced = true
            let run = UserDefaults.standard.string(forKey: "tempo_sample") ?? ""
            Logger(subsystem: Bundle.main.bundleIdentifier!, category: "readiness").notice("lane-ready \(run, privacy: .public)")
        }
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        withExtendedLifetime(window) { app.run() }
        exit(0)
    }
    #endif
}

struct TempoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Tempo", id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

extension Notification.Name {
    /// "Refresh" means the whole app: ⌘R (Actions › Refresh) re-reads the settings window's values and posts this,
    /// and the main window asks Safari again. The name lives here because the App Store edition is built
    /// without TempoBasics.swift.
    static let tempoRefresh = Notification.Name("cyou.tianli.tempo.refresh")
}

/// The one place the window asks Safari whether the extension is switched on. The offscreen self-test puts
/// its own answer here, so no test talks to Safari.
enum ExtensionState {
    static var ask: (@escaping (_ enabled: Bool?, _ failed: Bool) -> Void) -> Void = { answer in
        SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: extensionIdentifier) { state, error in
            answer(state?.isEnabled, error != nil)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    #if !APP_STORE
    func applicationWillFinishLaunching(_ notification: Notification) {
        LaneSignal.enterQuietIfAsked()
    }
    #endif
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if !APP_STORE
        TempoBasics.shared.install()
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @State private var enabled: Bool?
    @State private var problem: String?
    private let notarized: Bool
    private let observesSafari: Bool
    private var statusApplied: (() -> Void)?

    init(source: URL = Bundle.main.bundleURL, statusApplied: (() -> Void)? = nil) {
        notarized = isNotarized(source)
        observesSafari = true
        self.statusApplied = statusApplied
    }

    /// Uses the production view without contacting Safari or opening a window during visual acceptance.
    init(previewEnabled: Bool?, previewNotarized: Bool, previewProblem: String? = nil) {
        _enabled = State(initialValue: previewEnabled)
        _problem = State(initialValue: previewProblem)
        notarized = previewNotarized
        observesSafari = false
    }

    private let shortcuts: [(String, LocalizedStringKey)] = [
        ("D", "Speed up"), ("A", "Slow down"), ("S", "1× / Previous speed"),
        ("X", "Seek forward"), ("Z", "Seek backward"), ("⇧X  ⇧Z", "Step through frames"),
        ("⇧W", "Save playback position"), ("W", "Return to saved position"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tempo").font(.title2.weight(.semibold))
                    Text("Set one playback speed for video and audio across Safari.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            GroupBox {
                HStack(alignment: .center, spacing: 12) {
                    Circle().fill(statusColor).frame(width: 9, height: 9)
                    Text(statusText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Safari Extension Settings") { openSettings() }
                        .accessibilityIdentifier("main.safariSettings")
                        .keyboardShortcut(.defaultAction)
                        .fixedSize()
                }
                .padding(4)
            }

            if !notarized {
                Text("This build has not been notarized by Apple, so Safari will not list the extension. Install a notarized version.")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if enabled == true {
                Text("If shortcuts do not respond, click Tempo in Safari’s toolbar on the video page, choose “Always Allow on Every Website,” then reload the page.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Enable Tempo in Safari Settings → Extensions, then set website access to “Always Allow on Every Website.”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Default Shortcuts").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
                    ForEach(shortcuts, id: \.0) { key, name in
                        GridRow {
                            Text(key).font(.system(.body, design: .monospaced))
                            Text(name).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Shortcuts work on pages with video or audio while you are not typing. Customize them in Tempo’s toolbar panel.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.footnote)
                .foregroundStyle(.tertiary)
            #if !APP_STORE
            // The standard settings entry: the same 设置… window ⌘, opens (swift-shared「标准设置入口模块」).
            HStack {
                Button("Settings…") { AppLifecycleUI.openStandardSettings() }
                    .accessibilityIdentifier("main.settings")
                Button("Import Settings…") { TempoBasics.shared.chooseImport() }
                    .accessibilityIdentifier("main.importSettings")
            }
            #endif
        }
        .padding(22)
        .frame(width: 500)
        #if !APP_STORE
        // cacheDisplay captures the content view without the system window's backdrop.
        .background { if LaneSignal.quiet { Color(nsColor: .windowBackgroundColor) } }
        .task { LaneSignal.applyWindowFrame() }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            TempoImport.receiveDrop(providers) { result in
                switch result {
                case .success(let urls): TempoBasics.shared.previewImport(urls)
                case .failure(let error): NSAlert(error: error).runModal()
                }
            }
        }
        #endif
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        // ⌘R: the same key refreshes this window too, not only the settings window.
        .onReceive(NotificationCenter.default.publisher(for: .tempoRefresh)) { _ in refresh() }
    }

    private var statusColor: Color {
        switch enabled {
        case .some(true): return .green
        case .some(false): return .orange
        case .none: return .gray
        }
    }

    private var statusText: String {
        if let problem { return problem }
        switch enabled {
        case .some(true): return String(localized: "Enabled in Safari")
        case .some(false): return String(localized: "Not enabled in Safari")
        case .none: return String(localized: "Checking status…")
        }
    }

    private func refresh() {
        guard observesSafari else { return }
        ExtensionState.ask { isEnabled, failed in
            DispatchQueue.main.async {
                enabled = isEnabled
                problem = failed ? String(localized: "Unable to check the extension. Open Safari, then try again.") : nil
                // Any reply counts, as on the normal path below: Safari answers the sampler's renamed clone
                // with SFErrorDomain 1 (no such extension), so waiting for "enabled" never ended.
                if let statusApplied, isEnabled != nil || failed {
                    DispatchQueue.main.async(execute: statusApplied)
                }
                #if !APP_STORE
                // The installed cold-start sampler has its own post-layout, per-run receipt.
                if statusApplied == nil && (isEnabled != nil || failed) {
                    LaneSignal.ready("extensionStatus")
                }
                #endif
            }
        }
    }

    private func openSettings() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: extensionIdentifier) { error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                problem = String(localized: "Unable to open the extension settings. In Safari, open Settings → Extensions and look for Tempo. If it is not listed, make sure Tempo is in the Applications folder.")
            }
        }
    }
}
