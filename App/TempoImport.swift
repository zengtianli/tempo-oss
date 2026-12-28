#if !APP_STORE
import AppKit
import UniformTypeIdentifiers

/// Prepare the entire change before either the window or the command sends it to AppConfiguration.
/// Archives are streamed through the system's libarchive tool. No archive path is written to disk.
struct TempoImport {
    typealias Values = [String: Any]
    static let limit = 4 * 1024 * 1024
    var included: [String] = []
    var skipped: [String] = []
    private var envelope: Data?
    private var fields: Values = [:]
    private var rules: [String: Double] = [:]
    private var readBytes = 0
    private var entries = 0
    private var materialCount = 0
    private static func error(_ en: String, _ zh: String) -> AppUpdateError {
        AppUpdateError(LifecycleText.pick(en, zh))
    }

    init(urls: [URL]) throws {
        for url in urls { try collect(url) }
    }

    private mutating func countEntry() throws {
        entries += 1
        guard entries <= 2048 else { throw Self.error("Select a smaller folder or archive.", "请选择较小的文件夹或压缩包。") }
    }

    private static func allowedName(_ name: String) -> Bool {
        let parts = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
        return !name.hasPrefix("/") && !parts.isEmpty && !parts.contains {
            ($0 != "." && $0.hasPrefix(".")) || $0 == "__MACOSX" || $0.hasPrefix("~$") || ["thumbs.db", "desktop.ini"].contains($0.lowercased())
        }
    }

    private mutating func collect(_ url: URL) throws {
        let flags: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        let info = try url.resourceValues(forKeys: flags)
        if info.isSymbolicLink == true { skipped.append(url.lastPathComponent); return }
        if info.isDirectory == true {
            var browseError: Error?
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(flags), options: [],
                errorHandler: { _, error in browseError = error; return false }) else { throw CocoaError(.fileReadNoPermission) }
            for case let file as URL in files {
                try countEntry()
                let name = String(file.path.dropFirst(url.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let entry = try file.resourceValues(forKeys: flags)
                if !Self.allowedName(name) || entry.isSymbolicLink == true { skipped.append(name); files.skipDescendants(); continue }
                if entry.isRegularFile == true { try readFile(file, name: name) }
            }
            if let browseError { throw browseError }
            return
        }
        guard info.isRegularFile == true else { skipped.append(url.lastPathComponent); return }
        let ext = url.pathExtension.lowercased()
        guard ["zip", "rar", "7z"].contains(ext) else { try readFile(url, name: url.lastPathComponent); return }
        var options: [String] = []
        var listing = try Self.tar(["-tf", url.path], limit: 256 * 1024)
        if ext == "zip" && String(data: listing, encoding: .utf8) == nil {
            options = ["--options", "zip:hdrcharset=GBK"]
            listing = try Self.tar(options + ["-tf", url.path], limit: 256 * 1024)
        }
        guard let text = String(data: listing, encoding: .utf8) else { throw Self.error("Unreadable archive filenames.", "无法读取包内文件名。") }
        var visited = Set<String>()
        for name in text.split(separator: "\n").map(String.init) where !name.hasSuffix("/") {
            try countEntry()
            guard Self.allowedName(name), Self.isMaterial(name) else { skipped.append(name); continue }
            guard visited.insert(name).inserted else { throw Self.error("Duplicate archive entry: \(name)", "包内文件重名：\(name)") }
            // bsdtar accepts shell-style patterns. Quote the metacharacters even when passed as argv.
            let pattern = name.reduce(into: "") { result, ch in
                if "\\*?[]".contains(ch) { result.append("\\") }; result.append(ch)
            }
            try consume(Self.tar(options + ["-xOf", url.path, "--", pattern], limit: Self.limit - readBytes), name: name)
        }
    }

    private static func tar(_ args: [String], limit: Int) throws -> Data {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        task.arguments = args
        task.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        defer { try? pipe.fileHandleForReading.close(); if task.isRunning { task.terminate() }; task.waitUntilExit() }
        var result = Data()
        while let bytes = try pipe.fileHandleForReading.read(upToCount: 65536), !bytes.isEmpty {
            guard result.count + bytes.count <= limit else { throw Self.error("Settings exceed the import limit.", "配置超过导入大小上限。") }
            result.append(bytes)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Self.error("Could not read the archive. Check its format and password protection.", "无法读取压缩包，请检查格式或密码保护。") }
        return result
    }

    private static func isMaterial(_ name: String) -> Bool {
        ["json", "csv", "txt"].contains((name as NSString).pathExtension.lowercased())
    }

    private mutating func readFile(_ url: URL, name: String) throws {
        guard Self.isMaterial(name) else { skipped.append(name); return }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try consume(file.read(upToCount: Self.limit - readBytes + 1) ?? Data(), name: name)
    }

    private mutating func consume(_ data: Data, name: String) throws {
        readBytes += data.count; materialCount += 1
        guard readBytes <= Self.limit, materialCount <= 128 else { throw Self.error("Select fewer settings files.", "请选择较少的配置文件。") }
        if (name as NSString).pathExtension.lowercased() == "json" {
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? Values else { skipped.append(name); return }
            if obj["product"] as? String == "cyou.tianli.tempo" {
                guard envelope == nil, included.isEmpty else { throw Self.error("Select one settings backup at a time.", "请单独选择一份完整配置备份。") }
                envelope = data; included.append(name); return
            }
            guard obj["product"] == nil else { skipped.append(name); return }
            let portable = obj.filter { TempoBasics.portable.contains($0.key) }
            guard !portable.isEmpty else { skipped.append(name); return }
            for (key, value) in portable {
                try TempoBasics.validate(key, value)
                guard fields[key] == nil else { throw Self.error("Conflicting field: \(key)", "多份配置有重复字段：\(key)") }
                fields[key] = ["rules", "off"].contains(key) ? Self.byHost(value as? Values ?? [:]) : value
            }
            skipped += obj.keys.filter { !TempoBasics.portable.contains($0) }.sorted().map { "\(name) · \($0)" }
        } else {
            guard let text = String(data: data, encoding: .utf8) else { skipped.append(name); return }
            var accepted = 0
            for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                guard index < 8192 else { throw Self.error("Select a shorter site list.", "请选择较短的网站列表。") }
                let columns = line.split { $0 == "," || $0 == "\t" || $0 == " " }
                guard columns.count == 2, let rate = Double(columns[1]), (0.1...16).contains(rate),
                      let host = Self.host(String(columns[0])) else { skipped.append("\(name) · \(index + 1)"); continue }
                if let previous = rules[host], previous != rate { throw Self.error("Conflicting speeds for \(host).", "\(host) 有两个不同速度。") }
                rules[host] = rate; accepted += 1
            }
            guard accepted > 0 else { skipped.append(name); return }
        }
        guard envelope == nil else { throw Self.error("Select the backup separately from other settings.", "请将完整备份与其他配置分开选择。") }
        included.append(name)
    }

    private static func host(_ input: String) -> String? {
        guard let url = URLComponents(string: input.contains("://") ? input : "https://" + input),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
              let host = url.host.map(hostKey), host.contains("."), !host.contains(" ") else { return nil }
        return host
    }

    /// The name a site's rule is looked up by: T.hostKey in shared.js.
    private static func hostKey(_ host: String) -> String {
        let name = host.lowercased()
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }

    /// The same choice as normalize in shared.js: an entry already under its lookup name wins over a www. one.
    private static func byHost(_ map: Values) -> Values {
        var next = Values()
        for (name, value) in map.sorted(by: { $0.key < $1.key }) {
            let key = hostKey(name)
            if key == name || map[key] == nil { next[key] = value }
        }
        return next
    }

    func prepared(current: Data) throws -> Data {
        if let envelope { return envelope }
        guard !included.isEmpty else { throw Self.error("No Tempo settings or site-speed rows were found.", "没有找到 Tempo 配置或网站速度记录。") }
        var object = try JSONSerialization.jsonObject(with: current) as! Values
        var values = object["values"] as! Values
        for (key, value) in fields {
            let field = "file.0." + key
            // Sites are merged one by one, as rows of a text list are; the other settings are single values.
            if ["rules", "off"].contains(key), let incoming = value as? Values {
                values[field] = (values[field] as? Values ?? [:]).merging(incoming) { _, new in new }
            } else { values[field] = value }
        }
        if !rules.isEmpty {
            var merged = values["file.0.rules"] as? Values ?? [:]
            if let supplied = fields["rules"] as? [String: Double], rules.contains(where: { entry in supplied[entry.key].map { $0 != entry.value } == true }) {
                throw Self.error("Conflicting site rules.", "导入资料中的网站规则有冲突。")
            }
            merged.merge(rules as Values) { _, incoming in incoming }; values["file.0.rules"] = merged
        }
        object["values"] = values
        return try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    var summary: String {
        let kind = envelope == nil ? LifecycleText.pick("Merge playback settings and site rules", "合并播放设置与网站规则") : LifecycleText.pick("Restore Tempo settings backup", "恢复 Tempo 配置备份")
        let files = included.sorted().prefix(12).joined(separator: "\n")
        let omitted = skipped.sorted().prefix(12).joined(separator: "\n")
        return [kind, files, skipped.isEmpty ? "" : LifecycleText.pick("Skipped (\(skipped.count))", "跳过（\(skipped.count)）") + "\n" + omitted].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    @discardableResult
    static func receiveDrop(_ providers: [NSItemProvider], receive: @escaping (Result<[URL], Error>) -> Void) -> Bool {
        guard !providers.isEmpty, providers.allSatisfy({ $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        Task { @MainActor in
            do {
                var urls = [URL]()
                for provider in providers {
                    let url: URL = try await withCheckedThrowingContinuation { next in
                        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
                            if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                                next.resume(returning: url)
                            } else { next.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                        }
                    }
                    urls.append(url)
                }
                receive(.success(urls))
            } catch { receive(.failure(error)) }
        }
        return true
    }
}

extension TempoBasics {
    @MainActor func chooseImport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.begin { answer in if answer == .OK { self.previewImport(panel.urls) } }
    }

    @MainActor func previewImport(_ urls: [URL]) {
        Task {
            do {
                let plan = try await Task.detached(priority: .userInitiated) { try TempoImport(urls: urls) }.value
                let alert = NSAlert()
                alert.messageText = LifecycleText.pick("Import into Tempo?", "导入到 Tempo？")
                alert.informativeText = plan.summary
                guard !plan.included.isEmpty else {
                    alert.messageText = LifecycleText.pick("No recognized settings", "没有识别出可导入的设置")
                    alert.runModal(); return
                }
                alert.addButton(withTitle: LifecycleText.pick("Import", "导入"))
                alert.addButton(withTitle: LifecycleText.pick("Cancel", "取消"))
                try finishImport(plan, confirmed: alert.runModal() == .alertFirstButtonReturn)
            } catch {
                let alert = NSAlert(); alert.messageText = LifecycleText.pick("Import could not finish", "导入未完成")
                alert.informativeText = error.localizedDescription; alert.runModal()
            }
        }
    }

    func finishImport(_ plan: TempoImport, confirmed: Bool) throws {
        guard confirmed else { return }
        try capture()
        try configuration.importData(plan.prepared(current: configuration.exportData()))
        try apply()
    }

    func testImportDrop(in directory: URL) throws -> Bool {
        let source = directory.appendingPathComponent("dropped.json")
        try Data("{\"speed\":2.875}".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        // Private item provider with the same file-URL representation Finder supplies, without the general pasteboard.
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { reply in
            reply(source.dataRepresentation, nil); return nil
        }
        let before = try settings() as NSDictionary
        var answered = false, preserved = false
        guard TempoImport.receiveDrop([provider], receive: { result in
            defer { answered = true }
            do {
                let urls = try result.get()
                let plan = try TempoImport(urls: urls)
                try self.finishImport(plan, confirmed: false)
                let after = try self.settings()
                preserved = plan.included == [source.lastPathComponent] && before.isEqual(to: after)
            } catch { preserved = false }
        }) else { return false }
        let until = Date().addingTimeInterval(3)
        while !answered && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return answered && preserved
    }

    func importCommand(_ args: [String], product: AppLifecycleCLI.Product) -> Int32? {
        guard args.starts(with: ["config", "import"]), !args.contains("--help") else { return nil }
        let remaining = args.dropFirst(2)
        let paths = remaining.filter { !$0.hasPrefix("-") }
        guard paths.count == 1, let path = paths.first,
              remaining.filter({ $0.hasPrefix("-") }).allSatisfy({ ["--json", "--dry-run", "--yes"].contains($0) }),
              args.contains("--dry-run") || args.contains("--yes") else { return nil }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        func emit(_ body: [String: Any], _ line: String) {
            if args.contains("--json"), let data = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys) {
                product.out(String(decoding: data, as: UTF8.self))
            } else { product.out(line) }
        }
        do {
            let plan = try TempoImport(urls: [url])
            let details: [String: Any] = ["path": url.path, "included": plan.included.sorted(), "skipped": plan.skipped.sorted()]
            let data = try plan.prepared(current: configuration.exportData())
            if args.contains("--dry-run") {
                emit(details.merging(["ok": true, "command": "config import", "dry_run": true]) { _, v in v }, plan.summary)
                return 0
            }
            // Delegate backup, sync, cross-process notification and exit status to the same transaction as a JSON import.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let prepared = dir.appendingPathComponent("settings.json")
            try data.write(to: prepared, options: .atomic)
            var delegate = product
            if args.contains("--json") {
                delegate.out = { line in
                    guard let body = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { product.out(line); return }
                    emit(body.merging(details) { _, v in v }, line)
                }
            }
            return AppLifecycleCLI.run(["config", "import", prepared.path, "--yes"] + (args.contains("--json") ? ["--json"] : []), product: delegate)
        } catch {
            emit(["ok": false, "command": "config import", "error": ["code": "import_rejected", "message": error.localizedDescription]], error.localizedDescription)
            return 1
        }
    }
}
#endif
