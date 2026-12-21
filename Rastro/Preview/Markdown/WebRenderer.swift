import AppKit
import WebKit

/// Something for the hidden renderer to draw.
struct WebRenderRequest: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// TeX; `display` is a formula on its own line.
        case math(display: Bool)
        /// Mermaid source.
        case diagram
    }

    let kind: Kind
    let source: String
    let dark: Bool
}

/// A drawing as a one-page PDF, which keeps it as vectors on a transparent background.
struct WebRenderResult: Sendable, Equatable {
    let pdf: Data
    /// Size in points at 100% zoom.
    let size: CGSize
    /// Distance from the top to the text baseline, for inline math.
    let baseline: CGFloat
}

enum WebRenderError: Error, Equatable, Sendable {
    case failed(String)
    case tooLong
    case timedOut
    case unavailable

    var message: String {
        switch self {
        case .failed(let message): message
        case .tooLong: String(localized: "Too long to draw.")
        case .timedOut: String(localized: "Took too long to draw.")
        case .unavailable: String(localized: "The renderer couldn’t start.")
        }
    }
}

/// Draws Mermaid diagrams and KaTeX math with the scripts vendored in `Renderer.bundle`.
///
/// One web view per app, created on first use and never shown. It loads only the bundle's page,
/// whose Content-Security-Policy stops it from fetching anything; every other navigation is
/// refused. Document text is passed as `callAsyncJavaScript` arguments, never as code. Requests
/// run one at a time; one that takes longer than `timeout` fails and the web view is replaced.
/// Results, failures included, are kept in memory by request.
@MainActor
final class WebRenderer: NSObject, WKNavigationDelegate {
    static let shared = WebRenderer()
    static let maximumSourceLength = 50_000
    private static let cacheLimit = 400

    let timeout: Duration
    private var webView: WKWebView?
    private var pageURL: URL?
    private var isLoaded = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private var queue: Task<Void, Never>?
    private var cache: [WebRenderRequest: Result<WebRenderResult, WebRenderError>] = [:]
    private var cacheOrder: [WebRenderRequest] = []

    init(timeout: Duration = .seconds(5)) {
        self.timeout = timeout
        super.init()
    }

    func cached(_ request: WebRenderRequest) -> Result<WebRenderResult, WebRenderError>? { cache[request] }

    func render(_ request: WebRenderRequest) async -> Result<WebRenderResult, WebRenderError> {
        if let cached = cache[request] { return cached }
        guard request.source.utf8.count <= Self.maximumSourceLength else { return .failure(.tooLong) }
        let previous = queue
        let task = Task { () -> Result<WebRenderResult, WebRenderError> in
            await previous?.value
            if let cached = self.cache[request] { return cached }
            let result = await self.renderWithTimeout(request)
            self.store(result, for: request)
            return result
        }
        queue = Task { _ = await task.value }
        return await task.value
    }

    private func store(_ result: Result<WebRenderResult, WebRenderError>, for request: WebRenderRequest) {
        if cache.updateValue(result, forKey: request) == nil { cacheOrder.append(request) }
        while cacheOrder.count > Self.cacheLimit {
            cache[cacheOrder.removeFirst()] = nil
        }
    }

    /// Whichever of the drawing and the timer finishes first answers.
    @MainActor
    private final class Race {
        var isFinished = false
        var timer: Task<Void, Never>?
    }

    private func renderWithTimeout(_ request: WebRenderRequest) async -> Result<WebRenderResult, WebRenderError> {
        await withCheckedContinuation { continuation in
            let race = Race()
            let work = Task {
                let result = await self.draw(request)
                guard !race.isFinished else { return }
                race.isFinished = true
                race.timer?.cancel()
                continuation.resume(returning: result)
            }
            race.timer = Task {
                try? await Task.sleep(for: self.timeout)
                guard !Task.isCancelled, !race.isFinished else { return }
                race.isFinished = true
                work.cancel()
                self.discardWebView()
                continuation.resume(returning: .failure(.timedOut))
            }
        }
    }

    private func draw(_ request: WebRenderRequest) async -> Result<WebRenderResult, WebRenderError> {
        guard let web = await readyWebView() else { return .failure(.unavailable) }
        let kind: String
        let display: Bool
        switch request.kind {
        case .math(let isDisplay): kind = "math"; display = isDisplay
        case .diagram: kind = "diagram"; display = true
        }
        do {
            let value = try await web.callAsyncJavaScript(
                "return await rastroRender(kind, source, display, dark);",
                arguments: ["kind": kind, "source": request.source, "display": display, "dark": request.dark],
                contentWorld: .page
            )
            guard let box = value as? [String: Any] else { return .failure(.failed(String(localized: "Nothing was drawn."))) }
            if let error = box["error"] as? String { return .failure(.failed(error)) }
            func number(_ key: String) -> CGFloat? { (box[key] as? NSNumber).map { CGFloat($0.doubleValue) } }
            guard let x = number("x"), let y = number("y"), let width = number("width"), let height = number("height"),
                  width > 0, height > 0
            else { return .failure(.failed(String(localized: "Nothing was drawn."))) }
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: x, y: y, width: width, height: height)
            let pdf = try await web.pdf(configuration: configuration)
            return .success(WebRenderResult(pdf: pdf, size: CGSize(width: width, height: height), baseline: number("baseline") ?? height))
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }

    // MARK: Web view

    private func readyWebView() async -> WKWebView? {
        if isLoaded, let webView { return webView }
        if webView == nil { createWebView() }
        guard webView != nil else { return nil }
        let loaded = await withCheckedContinuation { waiting.append($0) }
        return loaded ? webView : nil
    }

    private func createWebView() {
        guard let bundle = Bundle.main.url(forResource: "Renderer", withExtension: "bundle") else { return }
        let page = bundle.appending(path: "renderer.html")
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.suppressesIncrementalRendering = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Large enough that diagrams lay out at their own size.
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 2400, height: 2400), configuration: configuration)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        webView = web
        pageURL = page
        isLoaded = false
        web.loadFileURL(page, allowingReadAccessTo: bundle)
    }

    private func finishLoading(_ loaded: Bool) {
        isLoaded = loaded
        let continuations = waiting
        waiting = []
        for continuation in continuations { continuation.resume(returning: loaded) }
    }

    private func discardWebView() {
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        isLoaded = false
        finishLoading(false)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Only the bundle's own page may load; links and redirects go nowhere.
        let allowed = webView === self.webView && !isLoaded && navigationAction.request.url?.standardizedFileURL == pageURL?.standardizedFileURL
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        finishLoading(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        discardWebView()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        discardWebView()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        discardWebView()
    }
}
