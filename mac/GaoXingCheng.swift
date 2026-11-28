import AppKit
import Darwin
import UniformTypeIdentifiers
import WebKit

@main
struct GaoXingCheng {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--prepare-rhythm-handoff"]) {
            do {
                guard NSRunningApplication.runningApplications(withBundleIdentifier: RhythmFootprints.sourceBundleID).isEmpty else {
                    throw LibraryError("请先从菜单栏完全退出搞节奏，再验证交接。")
                }
                let options = try LaunchOptions([])
                let store = try LibraryStore(directory: options.directory)
                let source = try RhythmFootprints.automatic(geography: nil)
                try source.prepareHandoff(store)
                print("搞行程已核对原足迹及照片，已写入 footprints-mac-handoff.json。")
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        let application = NSApplication.shared
        let delegate = ItineraryApplication()
#if GAO_MAC_VERIFY
        application.setActivationPolicy(.accessory)
#else
        application.setActivationPolicy(.regular)
#endif
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

private struct LaunchOptions {
    let directory: URL
    let legacyDirectory: URL?
    let geography: URL?
    let isolated: Bool

    init(_ arguments: [String]) throws {
        let supplied = arguments.filter { !$0.hasPrefix("-psn_") }
        let valid = Set(["--data-dir", "--legacy-dir", "--legacy-geography"])
        var paths: [String: URL] = [:]
        guard supplied.count.isMultiple(of: 2) else { throw LibraryError("启动参数格式无效。") }
        for index in stride(from: 0, to: supplied.count, by: 2) {
            let key = supplied[index]
            let path = supplied[index + 1]
            guard valid.contains(key), paths[key] == nil, path.hasPrefix("/") else {
                throw LibraryError("启动参数需要不同的受支持选项及绝对路径。")
            }
            paths[key] = URL(fileURLWithPath: path, isDirectory: key != "--legacy-geography").standardizedFileURL
        }
        isolated = paths["--data-dir"] != nil
        legacyDirectory = paths["--legacy-dir"]
        geography = paths["--legacy-geography"]
        guard isolated || (legacyDirectory == nil && geography == nil), geography == nil || legacyDirectory != nil else {
            throw LibraryError("合成旧足迹资料需要与独立的 --data-dir 一起使用。")
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let production = support.appendingPathComponent("GaoSeries/GaoXingCheng", isDirectory: true)
        directory = paths["--data-dir"] ?? production
        if isolated, directory.resolvingSymlinksInPath().path == production.resolvingSymlinksInPath().path {
            throw LibraryError("隔离资料不能使用正式资料目录。")
        }
    }

    var reopenNotification: Notification.Name {
        let key = LibraryStore.hash(Data(directory.resolvingSymlinksInPath().path.utf8))
        return Notification.Name("com.gaoseries.GaoXingCheng.reopen." + key)
    }
}

@MainActor
private final class ItineraryApplication: NSObject, NSApplicationDelegate {
    private let applicationName = "搞行程"
    private var window: NSWindow?
    private var browser: WKWebView?
    private var bridge: ItineraryBridge?
    private var statusItem: NSStatusItem?
    private var pendingRoute: (action: String, scope: String)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let options = try LaunchOptions(Array(CommandLine.arguments.dropFirst()))
            let store = Result { try LibraryStore(directory: options.directory) }
#if GAO_MAC_VERIFY
            guard options.isolated, options.legacyDirectory != nil else {
                throw LibraryError("原生验证必须使用隔离资料与合成旧库。")
            }
            let fixtureStore = try store.get()
#endif
            if case .failure(let error) = store, error is LibraryInUse {
                DistributedNotificationCenter.default().postNotificationName(options.reopenNotification, object: nil,
                    userInfo: nil, deliverImmediately: true)
                NSApp.terminate(nil)
                return
            }
            guard let resources = Bundle.main.resourceURL else { throw LibraryError("找不到搞行程资源。") }
            let app = resources.appendingPathComponent("app", isDirectory: true)
            let entry = app.appendingPathComponent("index.html")
            _ = try LibraryStore.requireFile(entry, limit: 2 * 1024 * 1024)
            let bridge = ItineraryBridge(entry: entry, options: options, store: store)
            bridge.onReady = { [weak self] in self?.deliverRoute() }
            self.bridge = bridge
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "gaoItinerary")
            configuration.userContentController.addUserScript(WKUserScript(source: ItineraryBridge.bootstrap,
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let browser = WKWebView(frame: .zero, configuration: configuration)
            browser.navigationDelegate = bridge
            browser.uiDelegate = bridge
            self.browser = browser

            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            window.title = "\(applicationName) V\(version)"
            window.minSize = NSSize(width: 620, height: 500)
            window.isReleasedWhenClosed = false
            window.contentView = browser
            window.center()
            self.window = window

            if case .success = store {
                DistributedNotificationCenter.default().addObserver(self, selector: #selector(reopen(_:)),
                    name: options.reopenNotification, object: nil, suspensionBehavior: .deliverImmediately)
            }
            installMenus(icon: resources.appendingPathComponent("AppIcon.icns"))
            browser.loadFileURL(entry, allowingReadAccessTo: app)
            showWindow()
#if GAO_MAC_VERIFY
            if let source = options.legacyDirectory {
                Task { await NativeSmoke.run(browser, store: fixtureStore, source: source) }
            }
#endif
        } catch {
#if GAO_MAC_VERIFY
            NativeSmoke.fail(error.localizedDescription)
#else
            let alert = NSAlert(error: error)
            alert.runModal()
            NSApp.terminate(nil)
#endif
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last(where: { $0.scheme == "gaoxingcheng" && $0.host == "footprints" }) else { return }
        let action = url.path.split(separator: "/").first.map(String.init) ?? "map"
        let scope = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "scope" }?.value
        pendingRoute = (action, scope == "world" || scope == "china" ? scope ?? "" : "")
        showWindow()
        deliverRoute()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let browser, browser.url != nil, let bridge else { return .terminateNow }
        browser.callAsyncJavaScript("try { return typeof window.gaoFlushPending !== 'function' || (await window.gaoFlushPending()) !== false; } catch { return false; }",
            arguments: [:], in: nil, in: .page) { result in
            let readyToQuit: Bool
            switch result {
            case .success(let value): readyToQuit = (value as? Bool) == true
            case .failure: readyToQuit = true
            }
            bridge.finishPendingWork {
                sender.reply(toApplicationShouldTerminate: readyToQuit)
                if !readyToQuit {
                    self.showWindow()
                    let alert = NSAlert()
                    alert.messageText = "当前操作尚未保存"
                    alert.informativeText = "请完成保存，或关闭编辑表单后再退出搞行程。"
                    alert.runModal()
                }
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        PinnedCurl.stopAll()
        bridge?.removeTemporaryFiles()
    }

    @objc private func reopen(_ notification: Notification) { showWindow() }

    @objc private func showWindow() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func deliverRoute() {
        guard let route = pendingRoute, let browser, bridge?.ready == true else { return }
        let script = """
            if (typeof window.gaoRoute !== 'function') return false;
            window.gaoRoute('footprints', undefined, undefined, action);
            if (action === 'map' && scope) {
              const showScope = () => {
                const selector = document.querySelector('#map-scope');
                if (!selector) return false;
                selector.value = scope;
                selector.dispatchEvent(new Event('change', { bubbles: true }));
                return true;
              };
              if (!showScope()) {
                const observer = new MutationObserver(() => { if (showScope()) observer.disconnect(); });
                observer.observe(document.querySelector('#content'), { childList: true, subtree: true });
                setTimeout(() => observer.disconnect(), 3000);
              }
            }
            return true;
            """
        browser.callAsyncJavaScript(script, arguments: ["action": route.action, "scope": route.scope],
                                    in: nil, in: .page) { [weak self] result in
            if let value = try? result.get(), value as? Bool == true,
               self?.pendingRoute?.action == route.action, self?.pendingRoute?.scope == route.scope {
                self?.pendingRoute = nil
            }
        }
    }

    private func installMenus(icon: URL) {
        let main = NSMenu()
        let application = NSMenu(title: applicationName)
        application.addItem(withTitle: "关于搞行程", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        application.addItem(.separator())
        application.addItem(withTitle: "隐藏搞行程", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        application.addItem(withTitle: "退出搞行程", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appMenu = NSMenuItem()
        appMenu.submenu = application
        main.addItem(appMenu)

        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editMenu = NSMenuItem()
        editMenu.submenu = edit
        main.addItem(editMenu)

        let windows = NSMenu(title: "窗口")
        windows.addItem(withTitle: "打开搞行程", action: #selector(showWindow), keyEquivalent: "0").target = self
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let windowMenu = NSMenuItem()
        windowMenu.submenu = windows
        main.addItem(windowMenu)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let image = NSImage(contentsOf: icon) {
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = false
            item.button?.image = image
        } else {
            item.button?.title = "程"
        }
        item.button?.toolTip = applicationName
        item.button?.setAccessibilityLabel(applicationName)
        let statusMenu = NSMenu(title: applicationName)
        statusMenu.addItem(withTitle: "打开搞行程", action: #selector(showWindow), keyEquivalent: "").target = self
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "退出搞行程", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        item.menu = statusMenu
        statusItem = item
    }
}

@MainActor
private final class ItineraryBridge: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    typealias Reply = @MainActor @Sendable (Any?, String?) -> Void
    static let bootstrap = """
        (() => {
          const port = window.webkit.messageHandlers.gaoItinerary;
          Object.defineProperty(window, "gaoNative", {
            value: (method, args = {}) => port.postMessage({ method, args })
          });
        })();
        """

    private let entry: URL
    private let options: LaunchOptions
    private let store: Result<LibraryStore, Error>
    private let ai: ItineraryAIService
    private let work = DispatchQueue(label: "com.gaoseries.GaoXingCheng.library")
    private var temporaryFiles: [URL] = []
    private(set) var ready = false
    var onReady: (() -> Void)?

    init(entry: URL, options: LaunchOptions, store: Result<LibraryStore, Error>) {
        self.entry = entry.resolvingSymlinksInPath().standardizedFileURL
        self.options = options
        self.store = store
        ai = ItineraryAIService(vault: ItineraryAIKeyVault(directory: options.directory))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        onReady?()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = navigationAction.targetFrame?.isMainFrame == true && isEntry(navigationAction.request.url)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        guard frame.isMainFrame, isEntry(frame.request.url), let window = webView.window else {
            completionHandler(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        let formats = ["ics", "ical", "md", "srt", "vtt"].compactMap { UTType(filenameExtension: $0) }
        let webVideo = ["webm"].compactMap { UTType(filenameExtension: $0, conformingTo: .movie) }
        panel.allowedContentTypes = [.image, .plainText, .mpeg4Movie, .quickTimeMovie] + formats + webVideo
        panel.beginSheetModal(for: window) { result in
            completionHandler(result == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard frame.isMainFrame, isEntry(frame.request.url), let window = webView.window,
              window.attachedSheet == nil, !message.isEmpty, message.utf16.count <= 6000 else {
            completionHandler(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "搞行程"
        alert.informativeText = message
        let confirm = alert.addButton(withTitle: "确认")
        let cancel = alert.addButton(withTitle: "取消")
        cancel.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { reply in completionHandler(reply == .alertFirstButtonReturn) }
#if GAO_MAC_VERIFY
        if let action = NativeSmoke.takeSheetAction(message) {
            DispatchQueue.main.async {
                switch action {
                case .accept: confirm.performClick(nil)
                case .cancel: cancel.performClick(nil)
                case .close: window.endSheet(alert.window, returnCode: .abort)
                }
            }
        }
#endif
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping Reply) {
        guard message.frameInfo.isMainFrame, isEntry(message.frameInfo.request.url),
              let request = message.body as? JSON, let method = request["method"] as? String,
              let args = request["args"] as? JSON else { replyHandler(nil, "无效的搞行程操作。"); return }
        switch method {
        case "bootstrap": bootstrap(replyHandler)
        case "write":
            guard let library = args["library"] as? JSON, let revision = args["expectedRevision"] as? Int else {
                replyHandler(nil, "资料版本无效。"); return
            }
            perform(replyHandler) { [store] in ["library": try store.get().write(library, expectedRevision: revision)] as JSON }
        case "attach": attach(window: message.webView?.window, replyHandler)
        case "openAttachment": openAttachment(args, replyHandler)
        case "share": share(args, window: message.webView?.window, replyHandler)
        case "openURL": openExternal(args, replyHandler)
        case "openLegacy": openLegacy(replyHandler)
        case "importLegacy": importLegacy(window: message.webView?.window, replyHandler)
        case "aiStatus", "aiConfigure", "aiClear", "aiFetch", "aiPrepare", "aiExtract", "aiCancel":
            handleAI(method, args, replyHandler)
        default: replyHandler(nil, "无效的搞行程操作。")
        }
    }

    private func handleAI(_ method: String, _ args: JSON, _ reply: @escaping Reply) {
        Task {
            do {
                let id = args["id"] as? String ?? ""
                let value: JSON
                switch method {
                case "aiStatus": value = try await ai.status()
                case "aiConfigure":
                    guard let model = args["model"] as? String, let vision = args["vision"] as? Bool,
                          args["key"] == nil || args["key"] is String,
                          args["endpoint"] == nil || args["endpoint"] is String else { throw AIError.invalidRequest }
                    value = try await ai.configure(endpoint: args["endpoint"] as? String, model: model, vision: vision, key: args["key"] as? String)
                case "aiClear": value = try await ai.clear()
                case "aiFetch":
                    guard let url = args["url"] as? String else { throw AIError.invalidSource }
                    value = try await ai.fetch(id: id, url: url)
                case "aiPrepare":
                    guard let kind = args["kind"] as? String,
                          args["images"] == nil || args["images"] is [String] else { throw AIError.invalidRequest }
                    let input = args["value"] as? String
                    value = try await ai.prepare(id: id, kind: kind,
                        source: args["source"] as? String ?? (kind == "url" ? input : nil),
                        text: args["text"] as? String ?? (kind == "text" ? input : nil) ?? "",
                        images: args["images"] as? [String] ?? [])
                case "aiExtract": value = try await ai.extract(id: id)
                case "aiCancel": value = try await ai.cancel(id: id)
                default: throw AIError.invalidRequest
                }
                reply(value, nil)
            } catch let error as AIError {
                reply(nil, error.localizedDescription)
            } catch {
                reply(nil, AIError.apiUnavailable.localizedDescription)
            }
        }
    }

    func finishPendingWork(_ completion: @escaping @MainActor () -> Void) {
        work.async { DispatchQueue.main.async { completion() } }
    }

    func removeTemporaryFiles() {
        for directory in temporaryFiles { try? FileManager.default.removeItem(at: directory) }
    }

    private func perform(_ reply: @escaping Reply, operation: @escaping () throws -> Any) {
        work.async {
            let result = Result { try operation() }
            DispatchQueue.main.async {
                switch result {
                case .success(let value): reply(value, nil)
                case .failure(let error): reply(nil, error.localizedDescription)
                }
            }
        }
    }

    private var legacyApp: URL? {
        guard !options.isolated else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: RhythmFootprints.sourceBundleID)
    }

    private var legacyGeography: URL? {
        if let geography = options.geography { return geography }
        return legacyApp?.appendingPathComponent("Contents/Frameworks/RhythmFootprints.framework/Versions/A/Resources/Geography.json")
    }

    private func isEntry(_ url: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        return url.resolvingSymlinksInPath().standardizedFileURL.path == entry.path
    }

    private func bootstrap(_ reply: @escaping Reply) {
        let installed = legacyApp != nil
        let configured = options.legacyDirectory != nil
        let enablePicker = !options.isolated
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        perform(reply) { [store] in
            let library = try store.get()
            let proof = library.directory.appendingPathComponent("footprints-mac-handoff.json")
            var result: JSON = ["library": try LibraryStore.publicLibrary(library.read()), "version": version, "build": build,
                                "deviceZone": TimeZone.current.identifier, "legacyAvailable": installed || configured,
                                "legacyVisible": installed || configured, "legacyPicker": enablePicker,
                                "legacyTransferred": (try? LibraryStore.exists(proof)) == true]
            if installed { result["legacyRoute"] = RhythmFootprints.sourceURL }
            return result
        }
    }

    private func attach(window: NSWindow?, _ reply: @escaping Reply) {
        guard let window else { reply(nil, "请先打开搞行程窗口。"); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "添加附件"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self else { reply(nil, "无法提交附件。"); return }
            guard result == .OK, let url = panel.url else { reply(["attachment": NSNull()], nil); return }
            self.perform(reply) { [store = self.store] in ["attachment": try store.get().attachment(from: url)] as JSON }
        }
    }

    private func openAttachment(_ args: JSON, _ reply: @escaping Reply) {
        guard let attachment = args["attachment"] as? JSON, let name = attachment["name"] as? String else {
            reply(nil, "附件元数据无效。"); return
        }
        perform({ [weak self] result, error in
            guard let self, let url = result as? URL else { reply(nil, error ?? "附件无法打开。"); return }
            self.temporaryFiles.append(url.deletingLastPathComponent())
            if NSWorkspace.shared.open(url) { reply(["opened": true], nil) }
            else { reply(nil, "没有可打开此附件的应用。") }
        }) { [store] in
            let original = try store.get().readableAttachment(attachment)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gaoxingcheng-attachment-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let display = directory.appendingPathComponent(name)
            do { try FileManager.default.copyItem(at: original, to: display) }
            catch { try? FileManager.default.removeItem(at: directory); throw error }
            return display
        }
    }

    private func share(_ args: JSON, window: NSWindow?, _ reply: @escaping Reply) {
        guard let name = args["name"] as? String, let text = args["text"] as? String, !name.isEmpty,
              !text.isEmpty, text.utf8.count <= 8_000_000, let window else { reply(nil, "分享内容无效。"); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = URL(fileURLWithPath: name).lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        panel.canCreateDirectories = true
        panel.prompt = "保存行程卡"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self else { reply(nil, "无法保存行程卡。"); return }
            guard result == .OK, let url = panel.url else { reply(["saved": false], nil); return }
            self.perform(reply) {
                try Data(text.utf8).write(to: url, options: .atomic)
                return ["saved": true]
            }
        }
    }

    private func openExternal(_ args: JSON, _ reply: @escaping Reply) {
        guard let string = args["url"] as? String, let url = URL(string: string),
              let host = url.host?.lowercased(), url.user == nil, url.password == nil, url.port == nil else {
            reply(nil, "地图地址无效。"); return
        }
        let allowed = (url.scheme == "https" && (host == "maps.apple.com" || host == "maps.google.com" ||
            ((host == "www.google.com" || host == "google.com") && url.path.hasPrefix("/maps")))) || url.absoluteString == RhythmFootprints.sourceURL
        guard allowed else { reply(nil, "地址不属于可打开的地图服务。"); return }
        if url.absoluteString == RhythmFootprints.sourceURL { openLegacy(reply); return }
        if NSWorkspace.shared.open(url) { reply(["opened": true], nil) }
        else { reply(nil, "无法打开地图地址。") }
    }

    private func openLegacy(_ reply: @escaping Reply) {
        guard let sourceApp = legacyApp, let url = URL(string: RhythmFootprints.sourceURL) else {
            reply(nil, "找不到原搞节奏应用。"); return
        }
        NSWorkspace.shared.open([url], withApplicationAt: sourceApp, configuration: .init()) { _, error in
            DispatchQueue.main.async {
                if let error { reply(nil, error.localizedDescription) } else { reply(["opened": true], nil) }
            }
        }
    }

    private func importLegacy(window: NSWindow?, _ reply: @escaping Reply) {
        let geography = legacyGeography
        if let source = options.legacyDirectory {
            runImport(RhythmFootprints(directory: source, geography: geography, group: nil), reply)
            return
        }
        if options.isolated { reply(nil, "隔离资料需要通过 --legacy-dir 指定合成来源。"); return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: RhythmFootprints.sourceBundleID).isEmpty else {
            reply(nil, "请先从菜单栏完全退出搞节奏，再导入足迹。"); return
        }
        if let source = try? RhythmFootprints.automatic(geography: geography) {
            runImport(source, reply)
            return
        }
        guard let window else { reply(nil, "请先打开搞行程窗口。"); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "选择旧足迹资料"
        panel.message = "选择同时包含 footprints.sqlite 和 Photos 的旧足迹目录。原应用和原资料保留。"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self else { reply(nil, "迁移未完成。"); return }
            guard result == .OK, let directory = panel.url else { reply(nil, "已取消足迹导入。"); return }
            let catalog = geography ?? directory.appendingPathComponent("Geography.json")
            self.runImport(RhythmFootprints(directory: directory, geography: catalog, group: nil), reply)
        }
    }

    private func runImport(_ source: RhythmFootprints, _ reply: @escaping Reply) {
        perform(reply) { [store] in
            var result = try source.importInto(store.get())
            if let library = result["library"] as? JSON { result["library"] = LibraryStore.publicLibrary(library) }
            return result
        }
    }
}
