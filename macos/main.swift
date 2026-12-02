// Max ZWSP — native macOS wrapper around index.html (WKWebView).
import Cocoa
import WebKit
import UniformTypeIdentifiers
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    lazy var suno = SunoClient(emit: { [weak self] in self?.sunoEmit($0) })
    var sunoBusy = false
    var loginWindow: NSWindow?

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
        case "login":
            openSunoLogin()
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

    /// A normal Suno window inside the app. It shares cookies with the downloader,
    /// so after signing in your own private songs download in full.
    private func openSunoLogin() {
        if let w = loginWindow { w.makeKeyAndOrderFront(nil); return }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.customUserAgent = SunoClient.userAgent
        wv.uiDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Suno — вход (закройте окно, когда войдёте)"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentView = wv
        w.center()
        wv.load(URLRequest(url: URL(string: "https://suno.com/")!))
        w.makeKeyAndOrderFront(nil)
        loginWindow = w
    }

    // Sign-in popups (Google / Apple / Discord) open in the same view instead of a new window.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    private func startSuno(link: String, wantWav: Bool) {
        sunoBusy = true
        let folder = sunoFolder
        let log = SunoLog()
        Task { @MainActor in
            defer { self.sunoBusy = false }
            do {
                self.sunoEmit(["type": "status", "text": "Ищу песню…"])
                var (id, pageURL) = try await self.suno.resolve(link)
                log.add("id=\(id) page=\(pageURL.absoluteString)")

                var clip = await self.suno.fetchClip(id, log: log)

                // Open the song page like a browser (keeps the ?sh= share key, runs Suno's JS)
                self.sunoEmit(["type": "status", "text": "Открываю страницу Suno…"])
                let page = await SunoPageReader(host: self.webView, id: id).read(pageURL)
                log.add("page: \(page.audio.count) audio urls, title=\(page.title ?? "-"), lyrics=\(page.lyrics?.count ?? 0), html=\(page.size)")
                for u in page.audio.prefix(6) { log.add("  found \(u)") }
                if id.isEmpty {
                    let fromURL = SunoClient.firstMatch(SunoClient.uuid, in: page.finalURL ?? "")
                    let fromAudio = page.audio.lazy.compactMap { SunoClient.firstMatch(SunoClient.uuid, in: $0) }.first
                    guard let found = fromURL ?? fromAudio else { throw SunoError.notFound }
                    id = found.lowercased()
                    log.add("id from page=\(id)")
                    clip = await self.suno.fetchClip(id, log: log)
                }
                if clip.titleFromAPI == false, let t = page.title, !t.isEmpty { clip.title = t }
                if clip.lyrics == nil { clip.lyrics = page.lyrics }
                if clip.image == nil { clip.image = page.image }

                self.sunoEmit(["type": "info", "id": id, "title": clip.title,
                               "image": clip.image ?? "", "lyrics": clip.lyrics ?? ""])

                await SunoPageReader.shareCookies()

                // Candidate audio URLs, best first
                var mp3s: [String] = []
                func usable(_ u: String) -> Bool {
                    let l = u.lowercased()
                    return l.hasPrefix("http") && !l.contains("/forbidden") && !l.contains("sil-")
                }
                func add(_ u: String) { if usable(u) && !mp3s.contains(u) { mp3s.append(u) } }
                // Full-length files first; Suno's short share previews (…/clip/….m4a) only as a last resort.
                let previews = page.audio.filter { SunoClient.isPreview($0) }
                if let a = clip.apiAudio, !SunoClient.isPreview(a) { add(a) }
                page.audio.filter { $0.contains(id) && !SunoClient.isPreview($0) }.forEach(add)
                for h in ["cdn1.suno.ai", "cdn2.suno.ai"] { add("https://\(h)/\(id).mp3") }
                add("https://audiopipe.suno.ai/?item_id=\(id)")
                page.audio.filter { !$0.contains(id) && !SunoClient.isPreview($0) }.forEach(add)
                previews.forEach(add)
                if let a = clip.apiAudio, SunoClient.isPreview(a) { add(a) }
                let minDur = clip.duration.map { max(35, $0 * 0.8) } ?? 35

                var ext = "mp3"
                var note = ""
                var tmp: URL? = nil

                if wantWav {
                    self.sunoEmit(["type": "status", "text": "Скачиваю WAV…"])
                    var wavs: [String] = page.audio.filter { $0.lowercased().contains(".wav") }
                    for m in mp3s where m.contains(".mp3") && m.contains(id) {
                        let w = m.replacingOccurrences(of: ".mp3", with: ".wav")
                        if !wavs.contains(w) { wavs.append(w) }
                    }
                    for w in wavs {
                        guard let u = URL(string: w) else { continue }
                        do {
                            let f = try await self.suno.download(u, minBytes: 200_000, ext: "wav")
                            let check = SunoClient.audioCheck(f)
                            if check.silent || check.seconds < minDur {
                                log.add("REJECT \(w) \(check.info)"); try? FileManager.default.removeItem(at: f); continue
                            }
                            tmp = f; ext = "wav"; log.add("OK \(w) \(check.info)"); break
                        } catch { log.add("FAIL \(w): \(SunoClient.short(error))") }
                    }
                    if tmp == nil { note = "WAV для этой песни в Suno ещё не создан — скачан MP3" }
                }
                if tmp == nil {
                    self.sunoEmit(["type": "status", "text": "Скачиваю MP3…"])
                    var lastError: Error = SunoError.notAvailable
                    var previewFile: (URL, String)? = nil
                    for m in mp3s {
                        guard let u = URL(string: m) else { continue }
                        let fileExt = SunoClient.fileExt(for: m)
                        do {
                            let f = try await self.suno.download(u, minBytes: 20_000, ext: fileExt)
                            let check = SunoClient.audioCheck(f)
                            if check.silent {
                                log.add("SILENT \(m) \(check.info)")
                                try? FileManager.default.removeItem(at: f)
                                lastError = SunoError.silent
                                continue
                            }
                            if check.seconds > 0 && check.seconds < minDur {
                                log.add("SHORT \(m) \(check.info) (need ≥\(Int(minDur))s)")
                                if previewFile == nil { previewFile = (f, fileExt) } else { try? FileManager.default.removeItem(at: f) }
                                lastError = SunoError.previewOnly
                                continue
                            }
                            tmp = f; ext = fileExt; log.add("OK \(m) \(check.info)"); break
                        } catch { lastError = error; log.add("FAIL \(m): \(SunoClient.short(error))") }
                    }
                    if tmp == nil, let pf = previewFile { try? FileManager.default.removeItem(at: pf.0) }
                    guard tmp != nil else { throw lastError }
                }

                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = SunoClient.uniqueURL(in: folder, base: SunoClient.safeName(clip.title), ext: ext)
                try FileManager.default.moveItem(at: tmp!, to: dest)
                log.add("saved \(dest.path)")
                log.flush()
                self.sunoEmit(["type": "done", "path": dest.path, "name": dest.lastPathComponent,
                               "format": ext, "note": note])
            } catch {
                log.add("ERROR \(SunoClient.short(error))")
                log.flush()
                self.sunoEmit(["type": "error", "message": SunoClient.message(for: error), "report": log.text])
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
    case badLink, notFound, notAvailable, http(Int), tooSmall, silent, previewOnly
}

struct SunoClip {
    var id: String
    var title: String
    var audioURL: String
    var lyrics: String?
    var image: String?
    var apiAudio: String? = nil
    var titleFromAPI = false
    var duration: Double? = nil
}

/// Step-by-step report of one download, shown on error and written to ~/Library/Logs/Max ZWSP.log
final class SunoLog {
    private(set) var lines: [String] = []
    func add(_ l: String) { lines.append(l) }
    var text: String { lines.joined(separator: "\n") }
    func flush() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Max ZWSP.log")
        let entry = "--- \(Date())\n" + text + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close()
        } else {
            try? entry.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Opens a Suno song page in a hidden WKWebView (real WebKit, like a browser) and pulls
/// the audio URLs, title, lyrics and cover out of the loaded page and its Next.js data.
@MainActor
final class SunoPageReader: NSObject, WKNavigationDelegate {
    struct Result { var audio: [String] = []; var title: String?; var lyrics: String?; var image: String?; var size = 0; var finalURL: String? }

    private let web: WKWebView
    private let id: String
    private var result = Result()

    init(host: WKWebView, id: String) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = .all
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        web.customUserAgent = SunoClient.userAgent
        self.id = id
        super.init()
        // Kept inside the window (so WebKit does not throttle it) but invisible.
        web.alphaValue = 0.0
        web.frame = NSRect(x: 0, y: 0, width: 2, height: 2)
        host.addSubview(web)
    }

    static func shareCookies() async {
        // Copy suno cookies from WebKit to URLSession so CDN requests look like the page's own.
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        for c in cookies where c.domain.contains("suno") { HTTPCookieStorage.shared.setCookie(c) }
    }

    func read(_ url: URL) async -> Result {
        var req = URLRequest(url: url)
        req.setValue(SunoClient.userAgent, forHTTPHeaderField: "User-Agent")
        web.load(req)
        var best = Result()
        // Poll up to ~20 s: Suno fills its data in after the first paint.
        for i in 0..<40 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let r = await extract() {
                best = r
                let haveOwn = r.audio.contains { !self.id.isEmpty && $0.contains(self.id) }
                if haveOwn && (r.lyrics != nil || i > 12) { break }
                if !r.audio.isEmpty && i > 24 { break }
            }
        }
        best.finalURL = web.url?.absoluteString
        web.stopLoading()
        web.removeFromSuperview()
        return best
    }

    private func extract() async -> Result? {
        let js = Self.script.replacingOccurrences(of: "__ID__", with: id)
        let value: Any? = await withCheckedContinuation { cont in
            web.evaluateJavaScript(js) { v, _ in cont.resume(returning: v) }
        }
        guard let json = value as? String, let data = json.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var r = Result()
        r.audio = (o["audio"] as? [String]) ?? []
        r.title = (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        r.lyrics = (o["lyrics"] as? String).flatMap { $0.count > 3 ? $0 : nil }
        r.image = (o["image"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        r.size = (o["size"] as? Int) ?? 0
        return r
    }

    private static let script = #"""
    (() => {
      const id = "__ID__";
      let chunks = "";
      try { chunks = (self.__next_f || []).map(x => (x && typeof x[1] === "string") ? x[1] : "").join(""); } catch (e) {}
      const html = document.documentElement ? document.documentElement.outerHTML : "";
      const blob = html + "\n" + chunks;
      const norm = blob.replace(/\\u002F/gi, "/").replace(/\\\//g, "/");
      const found = [];
      const add = u => { if (u && !found.includes(u) && !/sil-\d+\.mp3/.test(u)) found.push(u); };
      document.querySelectorAll("audio, audio source, video source").forEach(el => add(el.currentSrc || el.src));
      const re = /https:\/\/[^"'\s\\<>()]+?\.(?:mp3|m4a|wav)(?:\?[^"'\s\\<>()]*)?/gi;
      let m; while ((m = re.exec(norm))) add(m[0]);
      const re2 = /audio_url\\?"\s*:\s*\\?"(https?:[^"\\\s]+)/gi;
      while ((m = re2.exec(norm))) add(m[1]);
      const re3 = /https:\/\/audiopipe\.suno\.ai\/\?item_id=[0-9a-f-]{36}/gi;
      while ((m = re3.exec(norm))) add(m[0]);
      found.sort((a, b) => (b.includes(id) - a.includes(id)));
      const meta = p => { const e = document.querySelector('meta[property="' + p + '"]'); return e ? e.getAttribute("content") : ""; };
      let title = meta("og:title") || (document.title || "").replace(/\s*[|\-–]\s*Suno.*$/i, "");
      let lyrics = "";
      const pm = norm.match(/\\?"prompt\\?":\\?"((?:[^"\\]|\\.)*?)\\?"\s*[,}]/);
      if (pm) {
        let v = pm[1];
        for (let k = 0; k < 2 && v.includes("\\"); k++) { try { v = JSON.parse('"' + v + '"'); } catch (e) { break; } }
        lyrics = v;
      }
      if (!lyrics) {
        const h = [...document.querySelectorAll("h1,h2,h3,h4,div,span,p")].find(e => /^\s*lyrics\s*$/i.test(e.textContent || ""));
        const box = h && (h.nextElementSibling || (h.parentElement && h.parentElement.nextElementSibling));
        if (box && box.innerText && box.innerText.length > 10) lyrics = box.innerText;
      }
      return JSON.stringify({ audio: found, title, lyrics, image: meta("og:image"), size: blob.length });
    })()
    """#
}

final class SunoClient: NSObject, URLSessionDownloadDelegate {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let uuid = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"

    private let emit: ([String: Any]) -> Void
    private var session: URLSession!
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var minBytes: Int64 = 0
    private var pendingExt = "mp3"
    private var lastPercent = -1

    init(emit: @escaping ([String: Any]) -> Void) {
        self.emit = emit
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(SunoClient.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("https://suno.com/", forHTTPHeaderField: "Referer")
        r.timeoutInterval = 60
        return r
    }

    static func firstMatch(_ pattern: String, in text: String, group: Int = 0) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range), let r = Range(m.range(at: group), in: text) else { return nil }
        return String(text[r])
    }

    /// Accepts suno.com/song/<uuid>?sh=…, app.suno.ai/song/<uuid>, short suno.com/s/<code> links or a bare UUID.
    /// Returns the song id and the page URL to open (keeps the ?sh= share key).
    func resolve(_ link: String) async throws -> (String, URL) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = trimmed
        if let id = SunoClient.firstMatch(SunoClient.uuid, in: trimmed) {
            let lower = id.lowercased()
            if trimmed.lowercased().contains("suno."), let u = URL(string: trimmed.hasPrefix("http") ? trimmed : "https://" + trimmed) {
                return (lower, u)
            }
            return (lower, URL(string: "https://suno.com/song/\(lower)")!)
        }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host?.lowercased(),
              host.hasSuffix("suno.com") || host.hasSuffix("suno.ai") else { throw SunoError.badLink }
        let (data, resp) = try await URLSession.shared.data(for: request(url))
        if let final = resp.url, let id = SunoClient.firstMatch(SunoClient.uuid, in: final.absoluteString) {
            return (id.lowercased(), final)
        }
        let html = String(decoding: data, as: UTF8.self)
        if let id = SunoClient.firstMatch("song/(" + SunoClient.uuid + ")", in: html, group: 1) {
            return (id.lowercased(), URL(string: "https://suno.com/song/\(id.lowercased())")!)
        }
        // Let the page reader follow the short link itself
        return ("", url)
    }

    func fetchClip(_ id: String, log: SunoLog) async -> SunoClip {
        var clip = SunoClip(id: id, title: "Suno " + String(id.prefix(8)), audioURL: "", lyrics: nil, image: nil)
        guard !id.isEmpty, let u = URL(string: "https://studio-api.prod.suno.com/api/clip/\(id)") else { return clip }
        do {
            let (data, resp) = try await URLSession.shared.data(for: request(u))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            log.add("clip api: HTTP \(code)")
            guard code == 200, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return clip }
            if let t = obj["title"] as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty { clip.title = t; clip.titleFromAPI = true }
            if let a = obj["audio_url"] as? String, a.hasPrefix("http") { clip.apiAudio = a }
            if let meta = obj["metadata"] as? [String: Any] {
                if let p = meta["prompt"] as? String, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { clip.lyrics = p }
                if let d = meta["duration"] as? Double, d > 0 { clip.duration = d }
                else if let d = meta["duration"] as? NSNumber, d.doubleValue > 0 { clip.duration = d.doubleValue }
            }
            clip.image = (obj["image_large_url"] as? String) ?? (obj["image_url"] as? String)
            log.add("clip api: audio=\(clip.apiAudio ?? "-") duration=\(clip.duration.map { String(format: "%.0fs", $0) } ?? "-") lyrics=\(clip.lyrics?.count ?? 0)")
        } catch {
            log.add("clip api: \(SunoClient.short(error))")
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
    func download(_ url: URL, minBytes: Int64, ext: String) async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            lock.lock()
            self.continuation = cont
            self.minBytes = minBytes
            self.pendingExt = ext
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
            lock.lock(); let e = pendingExt; lock.unlock()
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(e)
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

    /// Decodes the file and measures its loudest sample: Suno answers some requests with a silent placeholder.
    static func isPreview(_ u: String) -> Bool {
        let l = u.lowercased()
        return l.contains("cloudfront.net") && l.contains("/clip/")
    }

    static func fileExt(for u: String) -> String {
        let path = (URL(string: u)?.path ?? u).lowercased()
        if path.hasSuffix(".m4a") { return "m4a" }
        if path.hasSuffix(".wav") { return "wav" }
        return "mp3"
    }

    static func audioCheck(_ url: URL) -> (silent: Bool, seconds: Double, info: String) {
        guard let f = try? AVAudioFile(forReading: url) else { return (false, 0, "(not decodable)") }
        let fmt = f.processingFormat
        let seconds = fmt.sampleRate > 0 ? Double(f.length) / fmt.sampleRate : 0
        let chunk: AVAudioFrameCount = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return (false, seconds, "") }
        var peak: Float = 0
        var read: Int64 = 0
        let limit = Int64(fmt.sampleRate * 900)
        while read < f.length && read < limit {
            do { try f.read(into: buf, frameCount: chunk) } catch { break }
            if buf.frameLength == 0 { break }
            read += Int64(buf.frameLength)
            if let ch = buf.floatChannelData {
                for c in 0..<Int(fmt.channelCount) {
                    let p = ch[c]
                    for i in 0..<Int(buf.frameLength) { let v = abs(p[i]); if v > peak { peak = v } }
                }
            }
            if peak > 0.01 { break }   // clearly not silent — no need to scan further
        }
        let info = String(format: "dur=%.0fs peak=%.4f", seconds, peak)
        return (peak < 0.003, seconds, info)
    }

    static func short(_ error: Error) -> String {
        switch error {
        case SunoError.http(let c): return "HTTP \(c)"
        case SunoError.tooSmall: return "файл слишком маленький"
        case SunoError.silent: return "тишина"
        case SunoError.previewOnly: return "только короткое превью"
        case let e as URLError: return "URLError \(e.code.rawValue)"
        default: return String(describing: error)
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case SunoError.badLink: return "Это не ссылка Suno"
        case SunoError.silent: return "Suno отдал только тишину вместо песни — нажмите «Скопировать отчёт»"
        case SunoError.previewOnly: return "Suno отдаёт по этой ссылке только 30-секундное превью — войдите в Suno (кнопка «Войти»), если песня ваша"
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
