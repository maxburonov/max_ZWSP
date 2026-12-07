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
            var temp: [URL] = []
            defer { for f in temp { try? FileManager.default.removeItem(at: f) } }
            do {
                self.sunoEmit(["type": "status", "text": "Ищу песню…"])
                log.add("link=\(link) wav=\(wantWav)")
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

                self.sunoEmit(["type": "info", "id": id, "title": clip.title, "artist": clip.artist ?? "",
                               "image": clip.image ?? "", "lyrics": clip.lyrics ?? ""])

                await SunoPageReader.shareCookies()

                // Every place Suno may serve the audio from, best first.
                var sources: [String] = []
                func add(_ u: String) {
                    let l = u.lowercased()
                    guard l.hasPrefix("http"), !l.contains("/forbidden"), !l.contains("sil-"), !sources.contains(u) else { return }
                    sources.append(u)
                }
                if let a = clip.apiAudio { add(a) }
                page.audio.filter { $0.contains(id) && !SunoClient.isPreview($0) }.forEach(add)
                for h in ["cdn1.suno.ai", "cdn2.suno.ai"] { add("https://\(h)/\(id).mp3") }
                add("https://audiopipe.suno.ai/?item_id=\(id)")
                page.audio.filter { !$0.contains(id) && !SunoClient.isPreview($0) }.forEach(add)
                page.audio.filter { SunoClient.isPreview($0) }.forEach(add)   // last: encrypted for private songs
                let minDur = clip.duration.map { max(35, $0 * 0.8) } ?? 35

                var lastError: Error = SunoError.notAvailable
                // Downloads one candidate and keeps it only if it is real, playable, full-length audio.
                func fetch(_ s: String, ext: String, minBytes: Int64) async -> URL? {
                    guard let u = URL(string: s) else { return nil }
                    do {
                        let f = try await self.suno.download(u, minBytes: minBytes, ext: ext)
                        let c = SunoClient.audioCheck(f)
                        var reject: SunoError? = nil
                        if !c.decodable { reject = .encrypted }
                        else if c.silent { reject = .silent }
                        else if c.seconds < minDur { reject = .previewOnly }
                        if let r = reject {
                            log.add("REJECT \(s) \(c.info) → \(SunoClient.short(r))")
                            try? FileManager.default.removeItem(at: f)
                            lastError = r
                            return nil
                        }
                        log.add("OK \(s) \(c.info)")
                        return f
                    } catch {
                        log.add("FAIL \(s): \(SunoClient.short(error))")
                        // Keep a more telling earlier reason (encrypted / preview) over a plain HTTP error.
                        if case SunoError.notAvailable = lastError { lastError = error }
                        return nil
                    }
                }

                var audio: URL? = nil
                var audioExt = "mp3"
                var note = ""

                if wantWav {
                    self.sunoEmit(["type": "status", "text": "Ищу WAV в Suno…"])
                    var wavs = page.audio.filter { SunoClient.fileExt(for: $0) == "wav" }
                    for h in ["cdn1.suno.ai", "cdn2.suno.ai"] {
                        let w = "https://\(h)/\(id).wav"
                        if !wavs.contains(w) { wavs.append(w) }
                    }
                    for w in wavs {
                        if let f = await fetch(w, ext: "wav", minBytes: 200_000) { audio = f; audioExt = "wav"; break }
                    }
                }
                if audio == nil {
                    self.sunoEmit(["type": "status", "text": "Скачиваю…"])
                    for s in sources {
                        let e = SunoClient.fileExt(for: s)
                        if let f = await fetch(s, ext: e, minBytes: 20_000) { audio = f; audioExt = e; break }
                    }
                }
                guard var file = audio else {
                    if clip.isPublic == false { throw SunoError.privateSong }
                    throw lastError
                }
                temp.append(file)

                // WAV wanted but Suno has none: decode what we got into 16-bit PCM WAV.
                if wantWav && audioExt != "wav" {
                    self.sunoEmit(["type": "status", "text": "Делаю WAV…"])
                    let w = try SunoClient.convertToWAV(file)
                    temp.append(w)
                    log.add("converted \(audioExt) → wav")
                    note = "WAV сделан из \(audioExt.uppercased()) — в Suno WAV для песни не создан"
                    file = w
                    audioExt = "wav"
                }

                // Title, artist, lyrics and cover inside the MP3 (ID3v2.3).
                if audioExt == "mp3" {
                    var cover: Data? = nil
                    if let img = clip.image, let u = URL(string: img),
                       let r = try? await URLSession.shared.data(from: u), r.0.count < 8_000_000 { cover = r.0 }
                    do {
                        try ID3.write(to: file, title: clip.title, artist: clip.artist, lyrics: clip.lyrics, cover: cover)
                        log.add("id3: title, artist, lyrics=\(clip.lyrics?.count ?? 0), cover=\(cover?.count ?? 0)B")
                    } catch { log.add("id3 failed: \(error)") }
                }

                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = SunoClient.uniqueURL(in: folder, base: SunoClient.safeName(clip.title), ext: audioExt)
                try FileManager.default.moveItem(at: file, to: dest)
                log.add("saved \(dest.path)")
                log.flush()
                self.sunoEmit(["type": "done", "path": dest.path, "name": dest.lastPathComponent,
                               "format": audioExt, "note": note])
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
    case badLink, notFound, notAvailable, http(Int), tooSmall, silent, previewOnly, encrypted, privateSong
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
    var isPublic: Bool? = nil
    var artist: String? = nil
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
            if let p = obj["is_public"] as? Bool { clip.isPublic = p }
            else if let p = obj["is_public"] as? NSNumber { clip.isPublic = p.boolValue }
            clip.artist = [obj["display_name"] as? String, obj["handle"] as? String]
                .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            log.add("clip api: public=\(clip.isPublic.map { "\($0)" } ?? "-") artist=\(clip.artist ?? "-")")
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

    static func audioCheck(_ url: URL) -> (decodable: Bool, silent: Bool, seconds: Double, info: String) {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else {
            return (false, false, 0, "(not decodable — encrypted or broken)")
        }
        let fmt = f.processingFormat
        let seconds = fmt.sampleRate > 0 ? Double(f.length) / fmt.sampleRate : 0
        let chunk: AVAudioFrameCount = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return (false, false, seconds, "(no buffer)") }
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
        if read == 0 { return (false, false, seconds, "(not decodable — no audio frames)") }
        return (true, peak < 0.003, seconds, info)
    }

    /// Decodes any audio AVFoundation can read into a 16-bit PCM WAV (same sample rate and channels).
    static func convertToWAV(_ src: URL) throws -> URL {
        let input = try AVAudioFile(forReading: src)
        let fmt = input.processingFormat
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: fmt.sampleRate,
            AVNumberOfChannelsKey: Int(fmt.channelCount),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        do {
            let output = try AVAudioFile(forWriting: dst, settings: settings,
                                         commonFormat: fmt.commonFormat, interleaved: fmt.isInterleaved)
            let chunk: AVAudioFrameCount = 65536
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { throw SunoError.notAvailable }
            while input.framePosition < input.length {
                try input.read(into: buf, frameCount: chunk)
                if buf.frameLength == 0 { break }
                try output.write(from: buf)
            }
        }   // output closes here
        return dst
    }

    static func short(_ error: Error) -> String {
        switch error {
        case SunoError.http(let c): return "HTTP \(c)"
        case SunoError.tooSmall: return "файл слишком маленький"
        case SunoError.silent: return "тишина"
        case SunoError.previewOnly: return "только короткое превью"
        case SunoError.encrypted: return "зашифрован / не открывается"
        case SunoError.privateSong: return "песня закрытая"
        case let e as URLError: return "URLError \(e.code.rawValue)"
        default: return String(describing: error)
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case SunoError.badLink: return "Это не ссылка Suno"
        case SunoError.privateSong, SunoError.encrypted:
            return "Песня закрытая (Private) — Suno отдаёт её только в зашифрованном виде. Сделайте песню Public в Suno или скачайте её там через Download"
        case SunoError.silent: return "Suno отдал только тишину вместо песни — нажмите «Скопировать отчёт»"
        case SunoError.previewOnly: return "По этой ссылке Suno отдаёт только 30-секундное превью — откройте доступ к песне (Public) и попробуйте снова"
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

// MARK: - ID3v2.3 tags for MP3

enum ID3 {
    private static func syncsafe(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7f), UInt8((n >> 14) & 0x7f), UInt8((n >> 7) & 0x7f), UInt8(n & 0x7f)]
    }
    private static func be32(_ n: Int) -> [UInt8] {
        [UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)]
    }
    /// UTF-16 little endian with BOM (ID3v2.3 encoding 1).
    private static func utf16(_ s: String) -> [UInt8] {
        var out: [UInt8] = [0xFF, 0xFE]
        for u in s.utf16 { out.append(UInt8(u & 0xff)); out.append(UInt8(u >> 8)) }
        return out
    }
    private static func frame(_ id: String, _ body: [UInt8]) -> [UInt8] {
        Array(id.utf8) + be32(body.count) + [0, 0] + body
    }
    private static func textFrame(_ id: String, _ s: String) -> [UInt8] { frame(id, [1] + utf16(s)) }
    private static func lyricsFrame(_ s: String) -> [UInt8] {
        frame("USLT", [1] + Array("XXX".utf8) + utf16("") + [0, 0] + utf16(s))
    }
    private static func pictureFrame(_ img: Data) -> [UInt8] {
        let mime = img.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
        return frame("APIC", [0] + Array(mime.utf8) + [0, 3, 0] + [UInt8](img))
    }

    static func write(to url: URL, title: String, artist: String?, lyrics: String?, cover: Data?) throws {
        var audio = try Data(contentsOf: url)
        // Replace an existing ID3v2 tag instead of stacking a second one.
        if audio.count > 10, audio[0] == 0x49, audio[1] == 0x44, audio[2] == 0x33 {
            let b = [UInt8](audio[6..<10])
            let size = (Int(b[0]) << 21) | (Int(b[1]) << 14) | (Int(b[2]) << 7) | Int(b[3])
            let footer = (audio[5] & 0x10) != 0 ? 10 : 0
            let cut = min(audio.count, 10 + size + footer)
            audio = audio.subdata(in: cut..<audio.count)
        }
        var frames = textFrame("TIT2", title)
        if let a = artist, !a.isEmpty { frames += textFrame("TPE1", a) }
        if let l = lyrics, !l.isEmpty { frames += lyricsFrame(l) }
        if let c = cover, !c.isEmpty { frames += pictureFrame(c) }
        let header: [UInt8] = Array("ID3".utf8) + [3, 0, 0] + syncsafe(frames.count)
        var out = Data(header)
        out.append(contentsOf: frames)
        out.append(audio)
        try out.write(to: url, options: .atomic)
    }
}

// `MaxZWSP --selftest file…` checks the audio pipeline on real files (used by CI).
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--selftest" {
    var failed = false
    for path in CommandLine.arguments.dropFirst(2) {
        let u = URL(fileURLWithPath: path)
        let c = SunoClient.audioCheck(u)
        print("CHECK \(u.lastPathComponent): decodable=\(c.decodable) silent=\(c.silent) \(c.info)")
        guard c.decodable else { continue }
        do {
            let w = try SunoClient.convertToWAV(u)
            let cw = SunoClient.audioCheck(w)
            let size = (try? FileManager.default.attributesOfItem(atPath: w.path)[.size] as? Int) ?? 0
            print("  WAV: \(w.path) \(cw.info) size=\(size)")
            if !cw.decodable || abs(cw.seconds - c.seconds) > 1 { failed = true; print("  WAV MISMATCH") }
        } catch { failed = true; print("  WAV FAILED \(error)") }
        if u.pathExtension.lowercased() == "mp3" {
            let copy = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tagged.mp3")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: u, to: copy)
            let cover = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 7, count: 2000))
            do {
                try ID3.write(to: copy, title: "Навстречу", artist: "Max", lyrics: "[Куплет]\nПервая строка", cover: cover)
                try ID3.write(to: copy, title: "Навстречу 2", artist: "Max", lyrics: "[Куплет]\nВторая", cover: cover)
                let c2 = SunoClient.audioCheck(copy)
                print("  ID3: \(copy.path) decodable=\(c2.decodable) \(c2.info)")
                if !c2.decodable { failed = true }
            } catch { failed = true; print("  ID3 FAILED \(error)") }
        }
    }
    exit(failed ? 1 : 0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
