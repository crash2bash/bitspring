#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI
import WebKit

extension View {
    func macStreamingLogin(_ store: StreamingStore) -> some View {
        onChange(of: store.login, initial: true) { _, page in
            MacStreamingLogin.shared.show(page, for: store)
        }
        .onDisappear { MacStreamingLogin.shared.cancel() }
    }
}

/// The core waits for one page at a time. Its command may also finish on its own (Qobuz's
/// loopback listener or a timeout), in which case the window closes without another answer.
@MainActor
final class MacStreamingLogin: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    static let shared = MacStreamingLogin()

    private var window: NSWindow?
    private var webView: WKWebView?
    private var rule: SignInRule?
    private weak var store: StreamingStore?

    fileprivate func show(_ page: LoginPage?, for store: StreamingStore) {
        dismiss()
        guard let page else { return }
        guard let url = URL(string: page.url), Self.canShow(url, page: page) else {
            store.loginClosed()
            return
        }
        self.store = store
        rule = SignInRule(page)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.navigationDelegate = self
        browser.uiDelegate = self
        webView = browser

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 760),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.window = window
        window.title = serviceName(store.service)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = browser
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(browser)
        browser.load(URLRequest(url: url))
    }

    fileprivate func cancel() {
        window?.close()
    }

    private func dismiss() {
        let closing = window
        detach()
        closing?.close()
    }

    private func detach() {
        window?.delegate = nil
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.stopLoading()
        webView = nil
        window = nil
        store = nil
        rule = nil
    }

    /// AppKit can match a Playback key equivalent before WebKit gets to edit a field.
    /// Send that event straight to the key window's responder, bypassing menu lookup.
    func forwardShortcut() -> Bool {
        guard let window, window.isKeyWindow, let responder = window.firstResponder,
              let event = NSApp.currentEvent, event.type == .keyDown, event.window === window
        else { return false }
        responder.keyDown(with: event)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if rule?.closed() == true, store?.login == rule?.page { store?.loginClosed() }
        detach()
    }

    private static func canShow(_ url: URL, page: LoginPage) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        // The stand-in sends the entire document in the initial event.
        return page.url.hasPrefix("data:text/html;base64,") && url.absoluteString == page.url
    }

    /// Some redirects only become visible in the response or the loaded page. Check the
    /// callback before the scheme since Qobuz returns to an HTTP loopback address.
    private func allows(_ url: URL?, topLevel: Bool) -> Bool {
        guard let url, let page = rule?.page, store?.login == page,
              let decision = rule?.navigation(to: url.absoluteString) else { return false }
        if let answer = decision.send { store?.loginRedirected(answer) }
        return decision.allow && (!topLevel || Self.canShow(url, page: page))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let topLevel = navigationAction.targetFrame?.isMainFrame != false
        let allow = webView === self.webView && allows(navigationAction.request.url, topLevel: topLevel)
        decisionHandler(allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let allow = webView === self.webView && allows(navigationResponse.response.url, topLevel: navigationResponse.isForMainFrame)
        decisionHandler(allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView { _ = allows(webView.url, topLevel: true) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failedLoad(in: webView, error: error as NSError)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failedLoad(in: webView, error: error as NSError)
    }

    private func failedLoad(in browser: WKWebView, error: NSError) {
        // Changing page or cancelling an intercepted redirect can interrupt a load normally.
        guard browser === webView, let store, store.login == rule?.page, rule?.answered == false,
              error.domain == NSURLErrorDomain, error.code != NSURLErrorCancelled else { return }
        var failure = EngineError(code: "serviceUnreachable", detail: error.localizedDescription)
        failure.service = serviceName(store.service)
        store.error = failure
        cancel()
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === self.webView { cancel() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { cancel() }
    }
}
#endif
