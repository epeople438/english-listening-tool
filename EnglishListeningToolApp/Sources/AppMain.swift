import AppKit
import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

// ============================================================
// English Listening Tool — macOS shell
// - WKWebView hosts the player (player/index.html inside each group).
// - Creator operations are exposed to the web layer via a JS bridge
//   (window.webkit.messageHandlers.bridge). All actions also remain in
//   the native menu as keyboard-shortcut accelerators.
// - Subtitle generation streams stdout line-by-line back to the web
//   layer so the task center can render per-file progress live.
// ============================================================

private struct ProcessResult {
    let status: Int32
    let output: String
}

private struct GroupMeta: Codable {
    let id: String
    let name: String
    let createdAt: String
}

private struct PackManifest: Codable {
    let format: Int
    let groupName: String
    let exportedAt: String
}

private struct GroupInfo {
    let id: String
    let name: String
    let url: URL
}

/// Thread-safe, Sendable-across-concurrency-domains string accumulator.
/// Used to pipe stdout chunks out of `@Sendable` process readability handlers.
private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    func append(_ s: String) { lock.lock(); value.append(s); lock.unlock() }
    func read() -> String { lock.lock(); defer { lock.unlock() }; return value }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    private var window: NSWindow!
    private var webView: WKWebView!
    private var isBusy = false

    private let appName = "English Listening"
    private let currentGroupKey = "CurrentLibraryGroupID"
    private let playerAssetVersionKey = "BundledPlayerAssetVersion"
    // Bump to force redeploy of bundled player/ into existing groups.
    private let bundledPlayerAssetVersion = "2026.04.20.4"

    private lazy var appSupportRoot: URL = {
        // New location: ~/Documents/EnglishListeningTool (user-visible, iCloud-friendly)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let newRoot = docs.appendingPathComponent("EnglishListeningTool", isDirectory: true)

        // Legacy location: ~/Library/Application Support/EnglishListeningTool
        let legacyBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let legacyRoot = legacyBase.appendingPathComponent("EnglishListeningTool", isDirectory: true)

        let fm = FileManager.default
        // One-time migration from legacy → new location.
        if fm.fileExists(atPath: legacyRoot.path) && !fm.fileExists(atPath: newRoot.path) {
            do {
                try fm.createDirectory(at: newRoot.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: legacyRoot, to: newRoot)
                NSLog("Migrated data from %@ to %@", legacyRoot.path, newRoot.path)
            } catch {
                NSLog("Migration failed, falling back to legacy root: %@", error.localizedDescription)
                return legacyRoot
            }
        }
        return newRoot
    }()

    private var librariesRoot: URL { appSupportRoot.appendingPathComponent("libraries", isDirectory: true) }
    private var templateRoot: URL? { Bundle.main.resourceURL?.appendingPathComponent("english_tool", isDirectory: true) }

    private var currentGroupID: String? {
        get { UserDefaults.standard.string(forKey: currentGroupKey) }
        set { UserDefaults.standard.set(newValue, forKey: currentGroupKey) }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        setupWindowAndWebView()

        do {
            try ensureAppSupportDirectories()
        } catch {
            showError("初始化应用目录失败: \(error.localizedDescription)")
            showWelcomePage(extra: "初始化目录失败，请检查磁盘权限。")
            return
        }

        maybeSeedBundledDefaultGroupIfNeeded()
        refreshBundledPlayerAssetsIfNeeded()
        loadInitialGroupOrWelcome()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: - UI Setup

    private func setupWindowAndWebView() {
        let config = WKWebViewConfiguration()

        // Inject a bridge shim at document start so window.__GROUP__ and
        // window.bridge are available before the player's app.js runs.
        let controller = WKUserContentController()
        controller.add(self, name: "bridge")
        config.userContentController = controller

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self

        // Ensure CSS/JS updates are picked up across launches (WKWebView caches local file assets aggressively).
        let dataStore = WKWebsiteDataStore.default()
        let since = Date(timeIntervalSince1970: 0)
        dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: since) {}

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1460, height: 940),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = appName
        window.contentView = webView
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于 \(appName)", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(appItem)

        let libraryItem = NSMenuItem()
        let libraryMenu = NSMenu(title: "资料库")
        libraryItem.submenu = libraryMenu

        libraryMenu.addItem(menuItem(title: "新建资料组...",       action: #selector(createGroupAction),        key: "n"))
        libraryMenu.addItem(menuItem(title: "切换资料组...",       action: #selector(switchGroupAction),        key: "g"))
        libraryMenu.addItem(.separator())
        libraryMenu.addItem(menuItem(title: "导入 MP3 到当前组...", action: #selector(importMP3FilesAction),     key: "i"))
        libraryMenu.addItem(menuItem(title: "导入 PDF 到当前组...", action: #selector(importPDFFilesAction),     key: "p"))
        libraryMenu.addItem(menuItem(title: "生成当前组字幕",       action: #selector(generateSubtitlesAction), key: "r"))
        libraryMenu.addItem(.separator())
        libraryMenu.addItem(menuItem(title: "导出资料包...",       action: #selector(exportPackAction),         key: "e"))
        libraryMenu.addItem(menuItem(title: "导入资料包...",       action: #selector(importPackAction),         key: "o"))
        libraryMenu.addItem(.separator())
        libraryMenu.addItem(menuItem(title: "在 Finder 打开当前组", action: #selector(revealCurrentGroupAction), key: "f"))
        libraryMenu.addItem(menuItem(title: "删除当前资料组...",   action: #selector(deleteCurrentGroupAction), key: "d"))

        mainMenu.addItem(libraryItem)

        NSApp.mainMenu = mainMenu
    }

    private func menuItem(title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func showAbout() {
        let panel = NSAlert()
        panel.messageText = appName
        panel.informativeText = "离线英语精听工具\n\n工作流：新建资料组 → 导入 MP3/PDF → 生成字幕 → 精听 / 导出资料包"
        panel.runModal()
    }

    // MARK: - Core Paths

    private func ensureAppSupportDirectories() throws {
        try FileManager.default.createDirectory(at: appSupportRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: librariesRoot, withIntermediateDirectories: true)
    }

    private nonisolated static func groupMetaURL(_ groupURL: URL) -> URL {
        groupURL.appendingPathComponent("group.json")
    }
    private func groupMetaURL(_ groupURL: URL) -> URL { Self.groupMetaURL(groupURL) }

    private func maybeSeedBundledDefaultGroupIfNeeded() {
        let fm = FileManager.default
        let existingGroups = listGroups()
        if existingGroups.contains(where: hasPlayableData) { return }
        guard let template = templateRoot else { return }
        guard fm.fileExists(atPath: template.appendingPathComponent("lessons.js").path) else { return }
        guard fm.fileExists(atPath: template.appendingPathComponent("mp3", isDirectory: true).path) else { return }
        guard fm.fileExists(atPath: template.appendingPathComponent("vtt", isDirectory: true).path) else { return }

        do {
            let group = try createGroup(named: "预置资料")
            try seedGroupLearningData(from: template, to: group.url)
            currentGroupID = group.id
        } catch {
            showError("初始化预置资料失败: \(error.localizedDescription)")
        }
    }

    private func hasPlayableData(_ group: GroupInfo) -> Bool {
        let lessonsPath = group.url.appendingPathComponent("lessons.js").path
        if let lessonsText = try? String(contentsOfFile: lessonsPath, encoding: .utf8),
           lessonsText.contains("vtt_en") {
            return true
        }
        return directoryHasAnyFile(group.url.appendingPathComponent("mp3", isDirectory: true))
            && directoryHasAnyFile(group.url.appendingPathComponent("vtt", isDirectory: true))
    }

    private func directoryHasAnyFile(_ dir: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return false }
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true { return true }
        }
        return false
    }

    private func seedGroupLearningData(from bundledRoot: URL, to groupURL: URL) throws {
        try Self.copyIfExists(from: bundledRoot.appendingPathComponent("lessons.js"),    to: groupURL.appendingPathComponent("lessons.js"))
        try Self.copyIfExists(from: bundledRoot.appendingPathComponent("lessons.json"),  to: groupURL.appendingPathComponent("lessons.json"))
        try Self.copyIfExists(from: bundledRoot.appendingPathComponent("name_map.tsv"),  to: groupURL.appendingPathComponent("name_map.tsv"))
        try Self.copyDirectoryIfExists(from: bundledRoot.appendingPathComponent("mp3", isDirectory: true), to: groupURL.appendingPathComponent("mp3", isDirectory: true))
        try Self.copyDirectoryIfExists(from: bundledRoot.appendingPathComponent("pdf", isDirectory: true), to: groupURL.appendingPathComponent("pdf", isDirectory: true))
        try Self.copyDirectoryIfExists(from: bundledRoot.appendingPathComponent("vtt", isDirectory: true), to: groupURL.appendingPathComponent("vtt", isDirectory: true))
    }

    private func refreshBundledPlayerAssetsIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: playerAssetVersionKey) == bundledPlayerAssetVersion { return }
        guard let template = templateRoot else { return }
        let sourcePlayer = template.appendingPathComponent("player", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourcePlayer.path) else { return }

        let groups = listGroups()
        for group in groups {
            let targetPlayer = group.url.appendingPathComponent("player", isDirectory: true)
            try? Self.copyDirectoryIfExists(from: sourcePlayer, to: targetPlayer)
        }
        defaults.set(bundledPlayerAssetVersion, forKey: playerAssetVersionKey)
    }

    // MARK: - Startup / Load

    private func loadInitialGroupOrWelcome() {
        let groups = listGroups()
        if groups.isEmpty { showWelcomePage(extra: nil); return }

        if let id = currentGroupID, let matched = groups.first(where: { $0.id == id }) {
            loadGroup(matched); return
        }
        loadGroup(groups[0])
    }

    private func loadGroup(_ group: GroupInfo) {
        let indexURL = group.url.appendingPathComponent("player/index.html")
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            showError("资料组缺少 player/index.html: \(group.name)")
            showWelcomePage(extra: "当前资料组损坏，请切换其他资料组或重新导入。")
            return
        }

        currentGroupID = group.id
        window.title = "\(appName) — \(group.name)"

        installGroupContextUserScript(for: group)
        webView.loadFileURL(indexURL, allowingReadAccessTo: group.url)
    }

    private func installGroupContextUserScript(for group: GroupInfo) {
        let controller = webView.configuration.userContentController
        // Replace any previous injected user script.
        controller.removeAllUserScripts()
        let escapedId = group.id.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedName = group.name.replacingOccurrences(of: "\"", with: "\\\"")
        let js = "window.__GROUP__ = { id: \"\(escapedId)\", name: \"\(escapedName)\" };"
        controller.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    private func showWelcomePage(extra: String?) {
        window.title = appName
        let note = extra ?? ""
        let html = welcomePageHTML(note: note)
        // still install a group context placeholder so bridge can work
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: "window.__GROUP__ = { id: \"__welcome__\", name: \"(未选择资料组)\" };", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.loadHTMLString(html, baseURL: nil)
    }

    private func welcomePageHTML(note: String) -> String {
        """
        <!doctype html>
        <html lang="zh"><head><meta charset="utf-8">
        <style>
          :root { color-scheme: light dark; }
          body {
            margin: 0; min-height: 100vh;
            font-family: ui-sans-serif, -apple-system, "SF Pro Text", "PingFang SC", sans-serif;
            background: #faf9f5;
            color: #2b2a27;
            display: flex; align-items: center; justify-content: center;
          }
          @media (prefers-color-scheme: dark){
            body { background: #1f1e1c; color: #f1ede4; }
            .card { background: #2b2a28 !important; border-color: #3a3733 !important; }
            .hint { color: #a29f94 !important; }
            kbd { background: #30302e !important; border-color: #3a3733 !important; color: #f1ede4 !important; }
          }
          .card{
            width: min(640px, 88vw); padding: 36px 40px;
            border-radius: 18px;
            background: #ffffff;
            border: 1px solid #e7e4d9;
            box-shadow: 0 10px 40px rgba(60,50,30,.08);
          }
          h1{ font-family: "Copernicus","Iowan Old Style","Palatino Linotype",Georgia,"Noto Serif SC",ui-serif,serif;
              font-weight: 500; margin: 0 0 4px; font-size: 26px; letter-spacing:.2px;}
          .sub{ color:#8a8881; font-size: 13px; margin-bottom: 20px;}
          ol{ margin: 0; padding-left: 20px; line-height: 1.9; font-size: 14px; }
          ol b{ color: #c96442; font-weight: 600; }
          kbd{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
               font-size: 12px; padding: 1px 6px; border-radius: 5px;
               background: #f2f0e8; border: 1px solid #e7e4d9;}
          .hint{ margin-top: 18px; color:#8a8881; font-size: 12.5px; line-height: 1.6; }
        </style></head>
        <body>
          <div class="card">
            <h1>English Listening</h1>
            <div class="sub">离线英语精听工具 · 创作者工作流</div>
            <ol>
              <li><b>新建资料组</b>（<kbd>⌘</kbd>+<kbd>N</kbd>），例如 Podcast / VOA。</li>
              <li><b>导入 MP3</b>（<kbd>⌘</kbd>+<kbd>I</kbd>）和可选的 <b>PDF 讲义</b>（<kbd>⌘</kbd>+<kbd>P</kbd>）。</li>
              <li><b>生成字幕</b>（<kbd>⌘</kbd>+<kbd>R</kbd>），会并行产出英文 / 中英字幕。</li>
              <li>完成后即可精听，或 <b>导出资料包</b>（<kbd>⌘</kbd>+<kbd>E</kbd>）发给朋友。</li>
            </ol>
            <div class="hint">\(htmlEscape(note))</div>
          </div>
        </body></html>
        """
    }

    // MARK: - Group Management

    @objc private func createGroupAction() {
        guard !isBusy else { return }
        guard let name = promptForText(title: "新建资料组", message: "请输入资料组名称（例如 Podcast / VOA）：", placeholder: "例如：Podcast") else { return }
        do {
            let group = try createGroup(named: name)
            loadGroup(group)
            toastWeb("已创建资料组：\(group.name)", kind: "ok")
        } catch {
            showError("创建资料组失败: \(error.localizedDescription)")
        }
    }

    @objc private func switchGroupAction() {
        guard !isBusy else { return }
        let groups = listGroups()
        guard !groups.isEmpty else { toastWeb("暂无资料组", kind: "info"); return }
        guard let selected = promptChooseGroup(title: "切换资料组", message: "请选择要切换的资料组：", groups: groups) else { return }
        loadGroup(selected)
    }

    private func createGroup(named rawName: String) throws -> GroupInfo {
        try Self.createGroup(named: rawName, librariesRoot: librariesRoot, templateRoot: templateRoot)
    }

    private nonisolated static func createGroup(named rawName: String, librariesRoot: URL, templateRoot: URL?) throws -> GroupInfo {
        let fm = FileManager.default
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = cleanName.isEmpty ? "未命名资料组" : cleanName

        let base = slug(displayName)
        let stamp = timestampString()
        var id = "\(stamp)-\(base)"
        var suffix = 2
        while fm.fileExists(atPath: librariesRoot.appendingPathComponent(id).path) {
            id = "\(stamp)-\(base)-\(suffix)"; suffix += 1
        }

        let groupURL = librariesRoot.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: groupURL, withIntermediateDirectories: true)

        guard let template = templateRoot else {
            throw NSError(domain: "EnglishTool", code: 1, userInfo: [NSLocalizedDescriptionKey: "App 内置模板资源缺失。"])
        }

        try copyDirIfExists(from: template.appendingPathComponent("player",  isDirectory: true), to: groupURL.appendingPathComponent("player",  isDirectory: true))
        try copyDirIfExists(from: template.appendingPathComponent("tools",   isDirectory: true), to: groupURL.appendingPathComponent("tools",   isDirectory: true))
        try copyDirIfExists(from: template.appendingPathComponent("models",  isDirectory: true), to: groupURL.appendingPathComponent("models",  isDirectory: true))

        try fm.createDirectory(at: groupURL.appendingPathComponent("mp3",  isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: groupURL.appendingPathComponent("pdf",  isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: groupURL.appendingPathComponent("vtt",  isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: groupURL.appendingPathComponent("logs", isDirectory: true), withIntermediateDirectories: true)

        try "window.LESSONS = [];\n".write(to: groupURL.appendingPathComponent("lessons.js"), atomically: true, encoding: .utf8)
        try "[]\n".write(to: groupURL.appendingPathComponent("lessons.json"), atomically: true, encoding: .utf8)
        try "output_id\tmp3_file\tpdf_file\tbi_exists\tzh_exists\n".write(to: groupURL.appendingPathComponent("name_map.tsv"), atomically: true, encoding: .utf8)

        let meta = GroupMeta(id: id, name: displayName, createdAt: isoNow())
        let data = try JSONEncoder().encode(meta)
        try data.write(to: groupMetaURL(groupURL))

        return GroupInfo(id: id, name: displayName, url: groupURL)
    }

    private func listGroups() -> [GroupInfo] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: librariesRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var groups: [GroupInfo] = []
        for dir in dirs {
            var isDir = ObjCBool(false)
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let metaURL = groupMetaURL(dir)
            if let data = try? Data(contentsOf: metaURL),
               let meta = try? JSONDecoder().decode(GroupMeta.self, from: data) {
                groups.append(GroupInfo(id: meta.id, name: meta.name, url: dir))
            } else {
                groups.append(GroupInfo(id: dir.lastPathComponent, name: dir.lastPathComponent, url: dir))
            }
        }
        return groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func currentGroup() -> GroupInfo? {
        guard let id = currentGroupID else { return nil }
        return listGroups().first(where: { $0.id == id })
    }

    private func ensureCurrentGroup() -> GroupInfo? {
        if let g = currentGroup() { return g }
        let groups = listGroups()
        if let first = groups.first { loadGroup(first); return first }
        toastWeb("请先新建或导入一个资料组", kind: "info")
        return nil
    }

    private func groupStats(for g: GroupInfo) -> (mp3: Int, pdf: Int, lessons: Int) {
        let fm = FileManager.default
        func count(_ dir: URL, ext: String) -> Int {
            guard let list = try? fm.contentsOfDirectory(atPath: dir.path) else { return 0 }
            return list.filter { $0.lowercased().hasSuffix(ext) }.count
        }
        let mp3Count = count(g.url.appendingPathComponent("mp3"), ext: ".mp3")
        let pdfCount = count(g.url.appendingPathComponent("pdf"), ext: ".pdf")
        var lessonCount = 0
        if let text = try? String(contentsOfFile: g.url.appendingPathComponent("lessons.js").path, encoding: .utf8) {
            lessonCount = text.components(separatedBy: "\"id\":").count - 1
        }
        return (mp3Count, pdfCount, lessonCount)
    }

    // MARK: - Import Raw + Generate

    @objc private func importMP3FilesAction() {
        guard !isBusy, let group = ensureCurrentGroup() else { return }
        let imported = importFiles(into: group, panelTitle: "选择 MP3 音频文件", targetDirName: "mp3", allowedTypes: [.mp3])
        if imported > 0 { toastWeb("已导入 \(imported) 个 MP3", kind: "ok") }
    }

    @objc private func importPDFFilesAction() {
        guard !isBusy, let group = ensureCurrentGroup() else { return }
        let imported = importFiles(into: group, panelTitle: "选择 PDF 讲义文件", targetDirName: "pdf", allowedTypes: [.pdf])
        if imported > 0 { toastWeb("已导入 \(imported) 个 PDF", kind: "ok") }
    }

    private func importFiles(into group: GroupInfo, panelTitle: String, targetDirName: String, allowedTypes: [UTType]) -> Int {
        let panel = NSOpenPanel()
        panel.title = panelTitle
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = allowedTypes
        guard panel.runModal() == .OK else { return 0 }

        var importedCount = 0
        for url in panel.urls {
            let target = group.url.appendingPathComponent(targetDirName, isDirectory: true).appendingPathComponent(url.lastPathComponent)
            do {
                try copyFileReplacing(from: url, to: target)
                importedCount += 1
            } catch {
                showError("导入文件失败: \(url.lastPathComponent)\n\(error.localizedDescription)")
                return importedCount
            }
        }
        return importedCount
    }

    @objc private func generateSubtitlesAction() {
        guard !isBusy, let group = ensureCurrentGroup() else { return }
        generateSubtitles(for: group)
    }

    private func generateSubtitles(for group: GroupInfo) {
        let scriptURL = group.url.appendingPathComponent("tools/submaker.sh")
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            showError("缺少生成脚本: \(scriptURL.path)")
            emitEvent("taskComplete", payload: ["ok": false, "message": "缺少生成脚本"])
            return
        }

        setBusy(true, message: "正在生成字幕")
        emitEvent("taskLog", payload: ["line": "[start] 开始生成字幕：\(group.name)\n"])

        let groupPath = group.url.path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let collected = LockedString()
            let result = Self.runProcessStreaming(
                executable: "/bin/bash",
                arguments: [scriptURL.path],
                currentDirectory: groupPath
            ) { [weak self] line in
                collected.append(line)
                DispatchQueue.main.async {
                    self?.emitEvent("taskLog", payload: ["line": line])
                }
            }

            DispatchQueue.main.async {
                self.setBusy(false, message: nil)
                let fullOutput = collected.read()
                if result.status == 0 {
                    let summary = Self.extractSummary(from: fullOutput) ?? "完成"
                    self.emitEvent("taskComplete", payload: ["ok": true, "summary": summary])
                    self.loadGroup(group) // reload to pick up new lessons.js
                } else {
                    let tail = Self.shortened(fullOutput, max: 2000)
                    self.emitEvent("taskComplete", payload: ["ok": false, "message": "退出码 \(result.status)\n\n\(tail)"])
                }
            }
        }
    }

    private static func extractSummary(from text: String) -> String? {
        for line in text.split(separator: "\n").reversed() {
            if line.contains("English VTT OK:") { return String(line) }
        }
        return nil
    }

    // MARK: - Export / Import Pack

    @objc private func exportPackAction() {
        guard !isBusy, let group = ensureCurrentGroup() else { return }
        let save = NSSavePanel()
        save.title = "导出资料包"
        save.nameFieldStringValue = "\(safeFilename(group.name)).zip"
        save.allowedContentTypes = [.zip]
        save.canCreateDirectories = true
        guard save.runModal() == .OK, let outputURL = save.url else { return }

        setBusy(true, message: "正在导出资料包")
        let groupURL = group.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Self.exportPack(group: group, groupURL: groupURL, destinationZip: outputURL)
            DispatchQueue.main.async {
                self.setBusy(false, message: nil)
                if result.status == 0 {
                    NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                    self.toastWeb("已导出：\(outputURL.lastPathComponent)", kind: "ok")
                } else {
                    self.showError("导出失败。\n\n\(Self.shortened(result.output))")
                }
            }
        }
    }

    @objc private func importPackAction() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "导入资料包（zip 或文件夹）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }

        setBusy(true, message: "正在导入资料包")
        let librariesRoot = self.librariesRoot
        let templateRoot = self.templateRoot
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Self.importPack(from: sourceURL, librariesRoot: librariesRoot, templateRoot: templateRoot)
            DispatchQueue.main.async {
                self.setBusy(false, message: nil)
                switch result {
                case .success(let group):
                    self.currentGroupID = group.id
                    self.loadGroup(group)
                    self.toastWeb("导入完成：\(group.name)", kind: "ok")
                case .failure(let error):
                    self.showError("导入失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private nonisolated static func exportPack(group: GroupInfo, groupURL: URL, destinationZip: URL) -> ProcessResult {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("et_pack_export_\(UUID().uuidString)", isDirectory: true)
        let packDir = tempRoot.appendingPathComponent("\(safeFilename(group.name))_pack", isDirectory: true)
        do {
            try fm.createDirectory(at: packDir, withIntermediateDirectories: true)
            let manifest = PackManifest(format: 1, groupName: group.name, exportedAt: Self.isoNow())
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: packDir.appendingPathComponent("pack_manifest.json"))

            try copyIfExists(from: groupURL.appendingPathComponent("lessons.js"),   to: packDir.appendingPathComponent("lessons.js"))
            try copyIfExists(from: groupURL.appendingPathComponent("lessons.json"), to: packDir.appendingPathComponent("lessons.json"))
            try copyDirIfExists(from: groupURL.appendingPathComponent("mp3", isDirectory: true), to: packDir.appendingPathComponent("mp3", isDirectory: true))
            try copyDirIfExists(from: groupURL.appendingPathComponent("pdf", isDirectory: true), to: packDir.appendingPathComponent("pdf", isDirectory: true))
            try copyDirIfExists(from: groupURL.appendingPathComponent("vtt", isDirectory: true), to: packDir.appendingPathComponent("vtt", isDirectory: true))

            if !fm.fileExists(atPath: packDir.appendingPathComponent("lessons.js").path) {
                throw NSError(domain: "EnglishTool", code: 101, userInfo: [NSLocalizedDescriptionKey: "当前资料组缺少 lessons.js，无法导出。"])
            }

            let zipResult = runProcess(
                executable: "/usr/bin/ditto",
                arguments: ["-c", "-k", "--sequesterRsrc", "--keepParent", packDir.path, destinationZip.path],
                currentDirectory: tempRoot.path
            )
            try? fm.removeItem(at: tempRoot)
            return zipResult
        } catch {
            try? fm.removeItem(at: tempRoot)
            return ProcessResult(status: -1, output: error.localizedDescription)
        }
    }

    private nonisolated static func importPack(from source: URL, librariesRoot: URL, templateRoot: URL?) -> Result<GroupInfo, Error> {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("et_pack_import_\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            let unpackRoot: URL
            if source.pathExtension.lowercased() == "zip" {
                let unzipResult = Self.runProcess(executable: "/usr/bin/ditto", arguments: ["-x", "-k", source.path, tempRoot.path], currentDirectory: tempRoot.path)
                if unzipResult.status != 0 {
                    throw NSError(domain: "EnglishTool", code: 201, userInfo: [NSLocalizedDescriptionKey: "解压失败：\n\(shortened(unzipResult.output))"])
                }
                unpackRoot = tempRoot
            } else {
                unpackRoot = source
            }
            guard let packRoot = findPackRoot(in: unpackRoot) else {
                throw NSError(domain: "EnglishTool", code: 202, userInfo: [NSLocalizedDescriptionKey: "未识别到有效资料包（缺少 lessons.js 或 mp3/vtt）。"])
            }
            let groupName = readGroupNameFromManifest(packRoot: packRoot) ?? packRoot.lastPathComponent
            let group = try createGroup(named: groupName, librariesRoot: librariesRoot, templateRoot: templateRoot)
            try copyFileReplacing(from: packRoot.appendingPathComponent("lessons.js"), to: group.url.appendingPathComponent("lessons.js"))
            if fm.fileExists(atPath: packRoot.appendingPathComponent("lessons.json").path) {
                try copyFileReplacing(from: packRoot.appendingPathComponent("lessons.json"), to: group.url.appendingPathComponent("lessons.json"))
            }
            try copyDirectoryIfExists(from: packRoot.appendingPathComponent("mp3", isDirectory: true), to: group.url.appendingPathComponent("mp3", isDirectory: true))
            try copyDirectoryIfExists(from: packRoot.appendingPathComponent("pdf", isDirectory: true), to: group.url.appendingPathComponent("pdf", isDirectory: true))
            try copyDirectoryIfExists(from: packRoot.appendingPathComponent("vtt", isDirectory: true), to: group.url.appendingPathComponent("vtt", isDirectory: true))
            try? fm.removeItem(at: tempRoot)
            return .success(group)
        } catch {
            try? fm.removeItem(at: tempRoot)
            return .failure(error)
        }
    }

    private nonisolated static func findPackRoot(in root: URL) -> URL? {
        if isValidPackRoot(root) { return root }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        for child in children {
            var isDir = ObjCBool(false)
            if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue, isValidPackRoot(child) { return child }
        }
        return nil
    }
    private nonisolated static func isValidPackRoot(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDir = ObjCBool(false)
        let hasLessons = fm.fileExists(atPath: url.appendingPathComponent("lessons.js").path)
        let hasMp3 = fm.fileExists(atPath: url.appendingPathComponent("mp3").path, isDirectory: &isDir) && isDir.boolValue
        isDir = ObjCBool(false)
        let hasVtt = fm.fileExists(atPath: url.appendingPathComponent("vtt").path, isDirectory: &isDir) && isDir.boolValue
        return hasLessons && hasMp3 && hasVtt
    }
    private nonisolated static func readGroupNameFromManifest(packRoot: URL) -> String? {
        let url = packRoot.appendingPathComponent("pack_manifest.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let manifest = try? JSONDecoder().decode(PackManifest.self, from: data) else { return nil }
        return manifest.groupName
    }

    // MARK: - Finder / Delete

    @objc private func revealCurrentGroupAction() {
        guard let group = ensureCurrentGroup() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([group.url])
    }

    @objc private func deleteCurrentGroupAction() {
        guard !isBusy, let group = ensureCurrentGroup() else { return }
        guard confirm(title: "删除资料组", message: "将删除当前资料组「\(group.name)」。是否继续？") else { return }
        guard confirm(title: "再次确认删除", message: "删除后将同时移除该组内的 mp3、pdf、vtt 和已生成字幕索引，且不可恢复。是否确认删除？") else { return }
        do {
            try FileManager.default.removeItem(at: group.url)
            if currentGroupID == group.id { currentGroupID = nil }
            let groups = listGroups()
            if let next = groups.first {
                loadGroup(next)
                toastWeb("已删除「\(group.name)」，切换到：\(next.name)", kind: "ok")
            } else {
                showWelcomePage(extra: "资料组已删除：\(group.name)")
            }
        } catch {
            showError("删除资料组失败：\(error.localizedDescription)")
        }
    }

    // MARK: - WKScriptMessageHandler (JS → Swift)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "bridge", let body = message.body as? [String: Any] else { return }
        let action = body["action"] as? String ?? ""
        let payload = body["payload"] as? [String: Any] ?? [:]
        let reqId = body["reqId"] as? Int ?? 0

        switch action {
        case "listGroups":
            let groups = listGroups().map { g -> [String: Any] in
                let s = groupStats(for: g)
                return ["id": g.id, "name": g.name, "mp3Count": s.mp3, "pdfCount": s.pdf, "lessonCount": s.lessons]
            }
            replyOK(reqId: reqId, data: ["groups": groups, "currentId": currentGroupID ?? ""])

        case "createGroup":
            let name = (payload["name"] as? String) ?? ""
            do {
                let group = try createGroup(named: name)
                loadGroup(group)
                replyOK(reqId: reqId, data: ["id": group.id, "name": group.name])
            } catch {
                replyErr(reqId: reqId, message: error.localizedDescription)
            }

        case "switchGroup":
            guard let id = payload["id"] as? String, let target = listGroups().first(where: { $0.id == id }) else {
                replyErr(reqId: reqId, message: "找不到该资料组"); return
            }
            loadGroup(target)
            replyOK(reqId: reqId, data: [:])

        case "deleteCurrentGroup":
            deleteCurrentGroupAction()
            replyOK(reqId: reqId, data: [:])

        case "importMP3":
            guard let g = ensureCurrentGroup() else { replyErr(reqId: reqId, message: "没有当前资料组"); return }
            let n = importFiles(into: g, panelTitle: "选择 MP3 音频文件", targetDirName: "mp3", allowedTypes: [.mp3])
            replyOK(reqId: reqId, data: ["count": n])

        case "importPDF":
            guard let g = ensureCurrentGroup() else { replyErr(reqId: reqId, message: "没有当前资料组"); return }
            let n = importFiles(into: g, panelTitle: "选择 PDF 讲义文件", targetDirName: "pdf", allowedTypes: [.pdf])
            replyOK(reqId: reqId, data: ["count": n])

        case "generateSubtitles":
            guard let g = ensureCurrentGroup() else { replyErr(reqId: reqId, message: "没有当前资料组"); return }
            replyOK(reqId: reqId, data: [:])   // acknowledged; progress arrives via events
            generateSubtitles(for: g)

        case "exportPack":
            exportPackAction()
            replyOK(reqId: reqId, data: [:])

        case "importPack":
            importPackAction()
            replyOK(reqId: reqId, data: [:])

        case "revealInFinder":
            revealCurrentGroupAction()
            replyOK(reqId: reqId, data: [:])

        default:
            replyErr(reqId: reqId, message: "未知操作：\(action)")
        }
    }

    // MARK: - Swift → JS

    private func replyOK(reqId: Int, data: [String: Any]) {
        evalBridge(js: "window.bridge._resolve(\(reqId), true, \(jsonLiteral(data)))")
    }
    private func replyErr(reqId: Int, message: String) {
        evalBridge(js: "window.bridge._resolve(\(reqId), false, \(jsonLiteral(["message": message])))")
    }
    private func emitEvent(_ event: String, payload: [String: Any]) {
        evalBridge(js: "window.bridge && window.bridge._emit(\(jsonLiteral(event)), \(jsonLiteral(payload)))")
    }
    private func toastWeb(_ text: String, kind: String) {
        emitEvent("toast", payload: ["message": text, "kind": kind])
    }
    private func evalBridge(js: String) {
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
    private func jsonLiteral(_ any: Any) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed]),
           let s = String(data: data, encoding: .utf8) { return s }
        return "null"
    }

    // MARK: - External Navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if shouldOpenExternally(url) { NSWorkspace.shared.open(url) }
            else { webView.load(URLRequest(url: url)) }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if shouldOpenExternally(url) { NSWorkspace.shared.open(url) }
            else { webView.load(URLRequest(url: url)) }
        }
        return nil
    }
    private func shouldOpenExternally(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "pdf" { return true }
        guard let s = url.scheme?.lowercased() else { return false }
        return s == "http" || s == "https"
    }

    // MARK: - Dialog helpers

    private func setBusy(_ busy: Bool, message: String?) {
        isBusy = busy
        if busy {
            let m = message ?? "处理中"
            window.title = "\(appName) — \(m)…"
        } else if let g = currentGroup() {
            window.title = "\(appName) — \(g.name)"
        } else {
            window.title = appName
        }
    }

    private func promptForText(title: String, message: String, placeholder: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        input.placeholderString = placeholder
        alert.accessoryView = input
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func promptChooseGroup(title: String, message: String, groups: [GroupInfo]) -> GroupInfo? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        for g in groups { popup.addItem(withTitle: g.name) }
        alert.accessoryView = popup
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let idx = popup.indexOfSelectedItem
        return (idx >= 0 && idx < groups.count) ? groups[idx] : nil
    }

    private func confirm(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "是")
        alert.addButton(withTitle: "否")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showError(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "错误"
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: - Utility

    private nonisolated static func shortened(_ text: String, max: Int = 1400) -> String {
        if text.count <= max { return text }
        let idx = text.index(text.startIndex, offsetBy: max)
        return String(text[..<idx]) + "\n...（日志已截断）"
    }

    private nonisolated static func runProcess(executable: String, arguments: [String], currentDirectory: String?) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true) }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return ProcessResult(status: -1, output: error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        return ProcessResult(status: process.terminationStatus, output: output)
    }

    /// Run a process while streaming each captured output chunk through `onLine` (called on a background queue).
    /// The chunks are not guaranteed to be line-aligned — callers should buffer if they need whole lines.
    /// The ProcessResult.output is always empty here; callers accumulate their own copy via `onLine`.
    private nonisolated static func runProcessStreaming(
        executable: String,
        arguments: [String],
        currentDirectory: String?,
        onLine: @escaping @Sendable (String) -> Void
    ) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true) }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { fh in
            let data = fh.availableData
            if data.isEmpty { return }
            if let chunk = String(data: data, encoding: .utf8) {
                onLine(chunk)
            }
        }

        do { try process.run() }
        catch {
            handle.readabilityHandler = nil
            return ProcessResult(status: -1, output: error.localizedDescription)
        }

        process.waitUntilExit()
        handle.readabilityHandler = nil

        // Drain any remaining buffered bytes.
        let tail = handle.readDataToEndOfFile()
        if !tail.isEmpty, let s = String(data: tail, encoding: .utf8) {
            onLine(s)
        }

        return ProcessResult(status: process.terminationStatus, output: "")
    }

    private nonisolated static func copyIfExists(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { return }
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.copyItem(at: src, to: dst)
    }
    private nonisolated static func copyDirIfExists(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        var isDir = ObjCBool(false)
        guard fm.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue else { return }
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.copyItem(at: src, to: dst)
    }
    private nonisolated static func copyDirectoryIfExists(from src: URL, to dst: URL) throws {
        try copyDirIfExists(from: src, to: dst)
    }
    private nonisolated static func copyFileReplacing(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.copyItem(at: src, to: dst)
    }
    private func copyFileReplacing(from src: URL, to dst: URL) throws { try Self.copyFileReplacing(from: src, to: dst) }

    private func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private nonisolated static func slug(_ text: String) -> String {
        let lowered = text.lowercased()
        let replaced = lowered.replacingOccurrences(of: "[^a-z0-9\\p{Han}]+", with: "-", options: .regularExpression)
        let trimmed = replaced.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "group" : trimmed
    }
    private nonisolated static func timestampString() -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMddHHmmss"; return fmt.string(from: Date())
    }
    private nonisolated static func isoNow() -> String { ISO8601DateFormatter().string(from: Date()) }
    private nonisolated static func safeFilename(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "learning_pack" }
        return trimmed.replacingOccurrences(of: "[\\/:*?\"<>|]", with: "_", options: .regularExpression)
    }
    private func safeFilename(_ name: String) -> String { Self.safeFilename(name) }
}

@main
enum MainApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.activate(ignoringOtherApps: true)
        app.run()
    }
}
