// Max ZWSP — native macOS wrapper around index.html (WKWebView).
import Cocoa
import WebKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    lazy var suno = SunoClient(emit: { [weak self] in self?.sunoEmit($0) })
    var sunoBusy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // keeps localStorage (history) between launches
        let ucc = config.userContentController
        ucc.add(self, name: "maxCopy")
        ucc.add(self, name: "maxSuno")
        // Tell the page it runs inside the native app (hides the fake HTML title bar).
        ucc.addUserScript(WKUserScript(
            source: "window.__maxNative = true; if (document.documentElement) document.documentElement.classList.add('native');",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))

        webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Max ZWSP"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(calibratedRed: 0.118, green: 0.118, blue: 0.125, alpha: 1)
        window.minSize = NSSize(width: 480, height: 560)
        window.contentView = webView
        window.setFrameAutosaveName("MaxZWSPMainWindow")
        if !window.setFrameUsingName("MaxZWSPMainWindow") { window.center() }
        window.makeKeyAndOrderFront(nil)

        if let url = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // Clipboard bridge: JS posts the text, we put it on the system pasteboard.
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "maxSuno", let body = message.body as? [String: Any] {
            handleSuno(body)
            return
        }
        guard message.name == "maxCopy", let text = message.body as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // <input type="file"> → native open panel.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .text]
        panel.beginSheetModal(for: window) { resp in
            completionHandler(resp == .OK ? panel.urls : nil)
        }
    }

    // External links open in the default browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, action.navigationType == .linkActivated,
           url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: - Suno

    private var sunoFolder: URL {
        if let p = UserDefaults.standard.string(forKey: "sunoFolder") { return URL(fileURLWithPath: p) }
        // External disk T9 if it is connected, otherwise ~/Downloads
        if FileManager.default.fileExists(atPath: "/Volumes/T9") { return URL(fileURLWithPath: "/Volumes/T9/Suno") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Suno")
    }

    func sunoEmit(_ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  let data = try? JSONSerialization.data(withJSONObject: payload),
                  let json = String(data: data, encoding: .utf8) else { return }
            self.webView.evaluateJavaScript("window.maxSunoEvent && window.maxSunoEvent(\(json))", completionHandler: nil)
        }
    }

    private func handleSuno(_ body: [String: Any]) {
        switch body["action"] as? String {
        case "init":
            sunoEmit(["type": "folder", "path": sunoFolder.path])
        case "chooseFolder":
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Выбрать"
            panel.directoryURL = sunoFolder
            panel.beginSheetModal(for: window) { [weak self] resp in
                guard let self = self, resp == .OK, let url = panel.url else { return }
                UserDefaults.standard.set(url.path, forKey: "sunoFolder")
                self.sunoEmit(["type": "folder", "path": url.path])
            }
        case "reveal":
            if let path = body["path"] as? String {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        case "download":
            guard let link = body["url"] as? String, !sunoBusy else { return }
            let wantWav = (body["format"] as? String) == "wav"
            startSuno(link: link, wantWav: wantWav)
        default:
            break
        }
    }

    private func startSuno(link: String, wantWav: Bool) {
        sunoBusy = true
        let folder = sunoFolder
        Task { @MainActor in
            defer { self.sunoBusy = false }
            do {
                self.sunoEmit(["type": "status", "text": "Ищу песню…"])
                let id = try await self.suno.resolveID(link)
                let clip = await self.suno.fetchClip(id)
                self.sunoEmit(["type": "info", "id": id, "title": clip.title,
                               "image": clip.image ?? "", "lyrics": clip.lyrics ?? ""])

                var ext = "mp3"
                var note = ""
                var tmp: URL? = nil
                if wantWav {
                    self.sunoEmit(["type": "status", "text": "Скачиваю WAV…"])
                    for host in ["cdn1.suno.ai", "cdn2.suno.ai"] {
                        if let u = URL(string: "https://\(host)/\(id).wav"),
                           let f = try? await self.suno.download(u, minBytes: 200_000) {
                            tmp = f; ext = "wav"; break
                        }
                    }
                    if tmp == nil { note = "WAV для этой песни в Suno ещё не создан — скачан MP3" }
                }
                if tmp == nil {
                    self.sunoEmit(["type": "status", "text": "Скачиваю MP3…"])
                    var candidates = [clip.audioURL]
                    for h in ["cdn1.suno.ai", "cdn2.suno.ai"] {
                        let c = "https://\(h)/\(id).mp3"
                        if !candidates.contains(c) { candidates.append(c) }
                    }
                    var lastError: Error = SunoError.notAvailable
                    for c in candidates {
                        guard let u = URL(string: c) else { continue }
                        do { tmp = try await self.suno.download(u, minBytes: 20_000); break }
                        catch { lastError = error }
                    }
                    guard tmp != nil else { throw lastError }
                }

                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = SunoClient.uniqueURL(in: folder, base: SunoClient.safeName(clip.title), ext: ext)
                try FileManager.default.moveItem(at: tmp!, to: dest)
                self.sunoEmit(["type": "done", "path": dest.path, "name": dest.lastPathComponent,
                               "format": ext, "note": note])
            } catch {
                self.sunoEmit(["type": "error", "message": SunoClient.message(for: error)])
            }
        }
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Max ZWSP", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Max ZWSP", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Max ZWSP", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        // Edit menu is required for ⌘C / ⌘V / ⌘A to work inside the web view.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = win
        NSApp.windowsMenu = win

        NSApp.mainMenu = main
    }
}

// MARK: - Suno client

enum SunoError: Error {
    case badLink, notFound, notAvailable, http(Int), tooSmall
}

struct SunoClip {
    var id: String
    var title: String
    var audioURL: String
    var lyrics: String?
    var image: String?
}

final class SunoClient: NSObject, URLSessionDownloadDelegate {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let uuid = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"

    private let emit: ([String: Any]) -> Void
    private var session: URLSession!
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var minBytes: Int64 = 0
    private var lastPercent = -1

    init(emit: @escaping ([String: Any]) -> Void) {
        self.emit = emit
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(SunoClient.userAgent, forHTTPHeaderField: "User-Agent")
        r.timeoutInterval = 30
        return r
    }

    static func firstMatch(_ pattern: String, in text: String, group: Int = 0) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range), let r = Range(m.range(at: group), in: text) else { return nil }
        return String(text[r])
    }

    /// Accepts suno.com/song/<uuid>, app.suno.ai/song/<uuid>, short suno.com/s/<code> links or a bare UUID.
    func resolveID(_ link: String) async throws -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = SunoClient.firstMatch(SunoClient.uuid, in: trimmed) { return id.lowercased() }
        var s = trimmed
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host?.lowercased(),
              host.hasSuffix("suno.com") || host.hasSuffix("suno.ai") else { throw SunoError.badLink }
        let (data, resp) = try await URLSession.shared.data(for: request(url))
        if let final = resp.url?.absoluteString, let id = SunoClient.firstMatch(SunoClient.uuid, in: final) {
            return id.lowercased()
        }
        let html = String(decoding: data, as: UTF8.self)
        if let id = SunoClient.firstMatch("song/(" + SunoClient.uuid + ")", in: html, group: 1) { return id.lowercased() }
        throw SunoError.notFound
    }

    func fetchClip(_ id: String) async -> SunoClip {
        var clip = SunoClip(id: id, title: "Suno " + String(id.prefix(8)),
                            audioURL: "https://cdn1.suno.ai/\(id).mp3", lyrics: nil, image: nil)

        // 1) Suno's public clip endpoint
        if let u = URL(string: "https://studio-api.prod.suno.com/api/clip/\(id)"),
           let result = try? await URLSession.shared.data(for: request(u)),
           (result.1 as? HTTPURLResponse)?.statusCode == 200,
           let obj = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any] {
            if let t = obj["title"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty { clip.title = t }
            if let a = obj["audio_url"] as? String, a.hasPrefix("http"), a.contains(".mp3") { clip.audioURL = a }
            if let meta = obj["metadata"] as? [String: Any], let p = meta["prompt"] as? String,
               !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { clip.lyrics = p }
            clip.image = (obj["image_large_url"] as? String) ?? (obj["image_url"] as? String)
            if clip.lyrics != nil { return clip }
        }

        // 2) Fallback: the public song page
        if let u = URL(string: "https://suno.com/song/\(id)"),
           let result = try? await URLSession.shared.data(for: request(u)) {
            let html = String(decoding: result.0, as: UTF8.self)
            if clip.title.hasPrefix("Suno "),
               let t = SunoClient.firstMatch("property=\"og:title\" content=\"([^\"]+)\"", in: html, group: 1) {
                clip.title = SunoClient.decodeEntities(t)
            }
            if clip.image == nil,
               let i = SunoClient.firstMatch("property=\"og:image\" content=\"([^\"]+)\"", in: html, group: 1) {
                clip.image = SunoClient.decodeEntities(i)
            }
            if clip.lyrics == nil {
                // Next.js payload: "prompt":"..." escaped once or twice
                for pattern in ["\\\\\"prompt\\\\\":\\\\\"((?:[^\\\\]|\\\\\\\\.)*?)\\\\\"",
                                "\"prompt\":\"((?:[^\"\\\\]|\\\\.)*)\""] {
                    if let raw = SunoClient.firstMatch(pattern, in: html, group: 1), raw.count > 10 {
                        clip.lyrics = SunoClient.unescapeJSON(raw)
                        break
                    }
                }
            }
        }
        return clip
    }

    static func unescapeJSON(_ s: String) -> String {
        var v = s
        // Up to two layers of JSON-string escaping
        for _ in 0..<2 {
            guard v.contains("\\") else { break }
            if let data = ("\"" + v + "\"").data(using: .utf8),
               let decoded = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String {
                v = decoded
            } else { break }
        }
        return v
    }

    static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&#x27;", with: "'")
         .replacingOccurrences(of: "&#39;", with: "'")
         .replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Downloads to a temp file, reporting progress. Fails on non-200 or a suspiciously small file.
    func download(_ url: URL, minBytes: Int64) async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            lock.lock()
            self.continuation = cont
            self.minBytes = minBytes
            self.lastPercent = -1
            lock.unlock()
            session.downloadTask(with: request(url)).resume()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 { return }
        guard totalBytesExpectedToWrite > 0 else { return }
        let pct = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
        if pct != lastPercent {
            lastPercent = pct
            emit(["type": "progress", "p": pct])
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                throw SunoError.http(http.statusCode)
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
            if size < minBytes { throw SunoError.tooSmall }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: tmp)
            finish(.success(tmp))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { finish(.failure(error)) }
    }

    static func safeName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines).union(.controlCharacters)
        var name = title.components(separatedBy: bad).joined(separator: " ")
        name = name.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".,")))
        if name.isEmpty { name = "Suno" }
        return String(name.prefix(120))
    }

    static func uniqueURL(in folder: URL, base: String, ext: String) -> URL {
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    static func message(for error: Error) -> String {
        switch error {
        case SunoError.badLink: return "Это не ссылка Suno"
        case SunoError.notFound: return "Песня не найдена по этой ссылке"
        case SunoError.http(let code) where code == 403 || code == 404:
            return "Песня недоступна (приватная или ещё не готова)"
        case SunoError.http(let code): return "Ошибка сервера Suno (\(code))"
        case SunoError.tooSmall, SunoError.notAvailable: return "Файл недоступен — песня приватная или ещё генерируется"
        case let e as URLError where e.code == .notConnectedToInternet: return "Нет интернета"
        case let e as URLError where e.code == .timedOut: return "Suno не отвечает, попробуйте ещё раз"
        case let e as CocoaError where e.code == .fileWriteNoPermission:
            return "Нет доступа к папке — выберите другую"
        default: return "Не удалось скачать: \(error.localizedDescription)"
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
