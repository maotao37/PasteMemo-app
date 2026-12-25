import SwiftUI
import WebKit

@MainActor
final class WebPreviewPool {
    static let shared = WebPreviewPool()

    /// 懒创建并支持闲置释放的共享 WKWebView，避免链接预览关闭后长期常驻 WebKit 内存与子进程
    private var webView: WKWebView?
    private let coordinator = Coordinator()
    private weak var activeContainer: NSView?
    private var idleReleaseTask: Task<Void, Never>?
    var readinessHandler: ((Bool) -> Void)?
    private var readyToken = 0

    /// 脱离视图树后等待回收的缓冲时长（秒），连续浏览多个链接时复用同一实例
    private static let IDLE_RELEASE_DELAY_SECONDS: TimeInterval = 30

    private init() {
        coordinator.pool = self
    }

    /// 当前是否持有活跃的 WKWebView 实例（用于测试与状态观测）
    var hasActiveWebView: Bool {
        webView != nil
    }

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let prefs = WKWebpagePreferences()
        // The per-navigation `decidePolicyFor:preferences:` callback overrides
        // this on every load by reading the current `previewExecutesJavaScript`
        // setting, so toggling the user preference takes effect immediately
        // without rebuilding the shared web view.
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let viewportScript = WKUserScript(
            source: """
            var meta = document.querySelector('meta[name="viewport"]');
            if (!meta) {
                meta = document.createElement('meta');
                meta.name = 'viewport';
                document.head.appendChild(meta);
            }
            meta.content = 'width=device-width, initial-scale=1.0, shrink-to-fit=yes';
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        let muteScript = WKUserScript(
            source: """
            document.querySelectorAll('video, audio').forEach(function(el) {
                el.pause();
                el.muted = true;
                el.autoplay = false;
                el.removeAttribute('autoplay');
            });
            var obs = new MutationObserver(function() {
                document.querySelectorAll('video, audio').forEach(function(el) {
                    el.pause();
                    el.muted = true;
                    el.autoplay = false;
                    el.removeAttribute('autoplay');
                });
            });
            obs.observe(document.body || document.documentElement, { childList: true, subtree: true });
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(viewportScript)
        config.userContentController.addUserScript(muteScript)

        let created = WKWebView(frame: .zero, configuration: config)
        // Anti-bot guards on sites like baidu.com serve a blank body to the
        // default WKWebView UA (it contains AppleWebKit without Version/…,
        // matching no real Safari release). Pretend to be a stock macOS
        // Safari so we receive the real page markup.
        created.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        created.allowsMagnification = true
        created.allowsBackForwardNavigationGestures = false
        created.setValue(false, forKey: "drawsBackground")
        created.navigationDelegate = coordinator
        webView = created
        return created
    }

    func attach(to container: NSView) {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        let webView = ensureWebView()
        if webView.superview !== container {
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            coordinator.loadedURL = nil

            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.width, .height]
            container.addSubview(webView)
            activeContainer = container
        }
    }

    func load(_ url: URL) {
        // Offline mode is a hard cut — we never reach the network for previews
        // when the user has flipped the master switch in Privacy.
        if UserDefaults.standard.bool(forKey: "offlineModeEnabled") {
            webView?.stopLoading()
            coordinator.loadedURL = nil
            notifyReady(false)
            return
        }
        let webView = ensureWebView()
        if coordinator.loadedURL == url { return }
        webView.stopLoading()
        coordinator.loadedURL = url
        notifyReady(false)
        webView.load(URLRequest(url: url, timeoutInterval: 15))
    }

    func detach(from container: NSView? = nil) {
        if let container, activeContainer !== container {
            return
        }
        coordinator.loadedURL = nil
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
        webView?.removeFromSuperview()
        activeContainer = nil
        scheduleIdleRelease()
    }

    /// 立即释放当前闲置的 WKWebView 实例（仅在未挂载到任何容器时生效）
    func releaseIdleWebViewNow() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        guard activeContainer == nil, let webView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
        coordinator.loadedURL = nil
        ImageCache.shared.reclaimFreedMemory()
    }

    private func scheduleIdleRelease(delaySeconds: TimeInterval = IDLE_RELEASE_DELAY_SECONDS) {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(0, delaySeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.releaseIdleWebViewNow()
        }
    }

    fileprivate func markReadyAfterFirstPaint() {
        readyToken &+= 1
        let token = readyToken
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
            guard let self, self.readyToken == token else { return }
            self.notifyReady(true)
        }
    }

    fileprivate func markReadyImmediately() {
        readyToken &+= 1
        notifyReady(true)
    }

    private func notifyReady(_ ready: Bool) {
        readinessHandler?(ready)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedURL: URL?
        weak var pool: WebPreviewPool?

        // Reject responses that would trigger silent full-file downloads when a
        // user merely browses clipboard history — copying a dmg/zip/PDF direct
        // link must never balloon into actually transferring the file. See
        // issue #46. Caps deliberately leave headroom for fat marketing pages
        // and reasonable image previews while still capping the worst case.
        static let htmlResponseCap: Int64 = 5_000_000
        static let imageResponseCap: Int64 = 10_000_000

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            // Each navigation honours the current user setting; defaults to ON
            // to preserve preview fidelity for legacy users.
            let allowJS = (UserDefaults.standard.object(forKey: "previewExecutesJavaScript") as? Bool) ?? true
            preferences.allowsContentJavaScript = allowJS

            if action.navigationType == .linkActivated {
                if let url = action.request.url {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel, preferences)
            } else {
                decisionHandler(.allow, preferences)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            let mimeType = (navigationResponse.response.mimeType ?? "").lowercased()
            let isHTML = mimeType.contains("html") || mimeType.contains("xml")
            let isImage = mimeType.hasPrefix("image/")

            guard isHTML || isImage else {
                // Anything else (application/pdf, octet-stream, video, audio,
                // …) would have WebKit start downloading the body. Refuse so
                // the static fallback card stays visible.
                decisionHandler(.cancel)
                return
            }

            let expected = navigationResponse.response.expectedContentLength
            let cap = isImage ? Coordinator.imageResponseCap : Coordinator.htmlResponseCap
            if expected > 0 && expected > cap {
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            // Ready stays false; caller keeps the static fallback visible.
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            // Ready stays false; caller keeps the static fallback visible.
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            // Do not flip the ready state on commit — some sites (e.g.
            // baidu.com) commit a navigation but then render blank or stall,
            // leaving the viewer staring at an empty webview. Wait for
            // didFinish which only fires after the document is fully loaded.
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pool?.markReadyImmediately()
        }
    }
}

private final class WebPreviewContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
}

struct WebPreviewView: NSViewRepresentable {
    let url: URL
    var onReadyStateChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = WebPreviewContainerView(frame: .zero)
        WebPreviewPool.shared.readinessHandler = onReadyStateChange
        WebPreviewPool.shared.attach(to: view)
        WebPreviewPool.shared.load(url)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        WebPreviewPool.shared.readinessHandler = onReadyStateChange
        WebPreviewPool.shared.attach(to: nsView)
        WebPreviewPool.shared.load(url)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        WebPreviewPool.shared.detach(from: nsView)
    }
}
