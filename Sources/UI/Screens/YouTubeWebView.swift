import SwiftUI
import UIKit
import WebKit

/// Observable controller managing an embedded m.youtube.com WKWebView session.
@Observable
@MainActor
final class YouTubeWebController: NSObject, WKNavigationDelegate {
    let webView: WKWebView

    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var pageTitle = "YouTube"
    private var hasLoadedInitialPage = false

    private static let homeURL = URL(string: "https://m.youtube.com")

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.allowsBackForwardNavigationGestures = true
        self.webView = view

        super.init()
        view.navigationDelegate = self
    }

    func loadHomeIfNeeded() {
        guard !hasLoadedInitialPage else { return }
        hasLoadedInitialPage = true
        loadHome()
    }

    func loadHome() {
        guard let url = Self.homeURL else { return }
        webView.load(URLRequest(url: url))
    }

    func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    func goForward() {
        if webView.canGoForward {
            webView.goForward()
        }
    }

    func reload() {
        webView.reload()
    }

    private func syncNavigationState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
        if let title = webView.title, !title.isEmpty {
            pageTitle = title
        }
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            self?.syncNavigationState()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            self?.syncNavigationState()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor [weak self] in
            self?.syncNavigationState()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor [weak self] in
            self?.syncNavigationState()
        }
    }
}

/// Embedded True-Black YouTube Web browser tab with compact navigation controls above FloatingTabDock.
struct YouTubeWebView: View {
    let audioEngine: AudioEngineManager
    let isVisible: Bool
    var accentColor: Color = OLEDTheme.accentDefault

    @State private var controller = YouTubeWebController()

    var body: some View {
        VStack(spacing: 0) {
            topControlBar

            WKWebViewRepresentable(webView: controller.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(OLEDTheme.canvas)
                .padding(.bottom, 84)
        }
        .background(OLEDTheme.canvas.ignoresSafeArea())
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible {
                NowPlayingManager.shared.activateAudioSession()
                if audioEngine.isPlaying {
                    audioEngine.pause()
                }
                controller.loadHomeIfNeeded()
            }
        }
    }

    private var topControlBar: some View {
        HStack(spacing: 12) {
            Button {
                HapticsManager.shared.selectionTick()
                controller.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.canGoBack ? .white : .white.opacity(0.3))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(!controller.canGoBack)

            Button {
                HapticsManager.shared.selectionTick()
                controller.goForward()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.canGoForward ? .white : .white.opacity(0.3))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(!controller.canGoForward)

            Spacer()

            HStack(spacing: 6) {
                if controller.isLoading {
                    ProgressView()
                        .tint(accentColor)
                        .scaleEffect(0.75)
                }
                Text(controller.pageTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                HapticsManager.shared.selectionTick()
                controller.loadHome()
            } label: {
                Image(systemName: "house")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.selectionTick()
                controller.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(OLEDTheme.canvas)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(OLEDTheme.hairline)
                .frame(height: 0.5)
        }
    }
}

private struct WKWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
