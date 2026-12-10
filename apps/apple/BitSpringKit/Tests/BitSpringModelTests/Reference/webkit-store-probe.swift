// Throwaway: how WebKit itself stores localStorage for tauri://localhost. Writes a few keys from
// JavaScript into (1) this process's own default data store and (2) a data store of its own
// identifier, copies the files while the web view still runs (WAL not yet merged), then quits.
// webkit-store.json holds the Default folder of a copy it made: each file's path and its bytes
// in base64.
import AppKit
import WebKit

final class Scheme: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let html = Data("<!doctype html><title>probe</title><p>probe".utf8)
        task.didReceive(URLResponse(url: task.request.url!, mimeType: "text/html", expectedContentLength: html.count, textEncodingName: "utf-8"))
        task.didReceive(html)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

final class Probe: NSObject, WKNavigationDelegate {
    let view: WKWebView
    let label: String
    var done: () -> Void = {}
    init(store: WKWebsiteDataStore, label: String) {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.setURLSchemeHandler(Scheme(), forURLScheme: "tauri")
        view = WKWebView(frame: .init(x: 0, y: 0, width: 200, height: 200), configuration: c)
        self.label = label
        super.init()
        view.navigationDelegate = self
    }
    func start() { view.load(URLRequest(url: URL(string: "tauri://localhost/")!)) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let js = """
        localStorage.setItem("language", "ru");
        localStorage.setItem("screen", JSON.stringify("library"));
        localStorage.setItem("lib.view", JSON.stringify("tracks"));
        localStorage.setItem("shuffle", JSON.stringify(true));
        localStorage.setItem("crossfade", JSON.stringify(2.5));
        localStorage.setItem("dopDevices", JSON.stringify(["a", "Зимние ✓ 🎧"]));
        localStorage.setItem("dspByDevice", JSON.stringify({"uid1": {"name": "Q7", "settings": {"upsampleKhz": 192}}}));
        "\\(location.origin) \\(localStorage.length)"
        """
        webView.evaluateJavaScript(js) { r, e in
            print(self.label, "js:", r ?? "nil", e.map { "\($0)" } ?? "")
            // WebKit commits after 500 ms; give it 3 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.done() }
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { print(label, "fail", error); done() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { print(label, "fail", error); done() }
}

let out = URL(filePath: CommandLine.arguments[1])
let uuid = UUID()
print("uuid", uuid.uuidString, "bundle", Bundle.main.bundleIdentifier ?? "none", "process", ProcessInfo.processInfo.processName)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

/// Copy every file under ~/Library/WebKit/<process>/ (this probe's own folder) as it is now.
func snapshot(_ name: String) {
    let mine = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/WebKit/\(ProcessInfo.processInfo.processName)")
    let dest = out.appending(path: name)
    try? FileManager.default.removeItem(at: dest)
    do { try FileManager.default.copyItem(at: mine, to: dest) } catch { print("copy", error) }
}

let a = Probe(store: .default(), label: "default")
let b = Probe(store: WKWebsiteDataStore(forIdentifier: uuid), label: "identifier")
a.done = {
    snapshot("running")
    b.start()
}
b.done = {
    snapshot("running2")
    WKWebsiteDataStore.remove(forIdentifier: uuid) { e in
        print("removed identifier store", e.map { "\($0)" } ?? "ok")
        exit(0)
    }
}
a.start()
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("timeout"); exit(1) }
app.run()
