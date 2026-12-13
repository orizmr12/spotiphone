import SwiftData
import SwiftUI
import UIKit
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// Observable controller managing an embedded m.youtube.com WKWebView session as a seamless audio/media backend.
@Observable
@MainActor
final class YouTubeWebController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let shared = YouTubeWebController()

    let webView: WKWebView

    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var pageTitle = "YouTube"
    var detectedVideoID: String?
    var detectedTitle: String = ""
    var detectedArtist: String = ""
    var detectedDuration: TimeInterval = 0

    var onStateUpdate: (@MainActor (_ videoID: String, _ isPlaying: Bool, _ currentTime: TimeInterval, _ duration: TimeInterval) -> Void)?
    var onVideoEnded: (@MainActor (_ videoID: String) -> Void)?

    private var hasLoadedInitialPage = false
    private var targetVideoID: String?
    private var pendingStartOffset: TimeInterval = 0
    private var shouldAutoPlayOnLoad = false

    private static let homeURL = URL(string: "https://m.youtube.com")

    private override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let userScript = WKUserScript(
            source: Self.bridgeJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(userScript)

        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.allowsBackForwardNavigationGestures = true
        self.webView = view

        super.init()
        config.userContentController.add(WeakScriptMessageHandler(delegate: self), name: "spotiphoneBridge")
        view.navigationDelegate = self
    }

    func loadHomeIfNeeded() {
        guard !hasLoadedInitialPage else { return }
        hasLoadedInitialPage = true
        loadHome()
    }

    func loadHome() {
        guard let url = Self.homeURL else { return }
        targetVideoID = nil
        pendingStartOffset = 0
        shouldAutoPlayOnLoad = false
        webView.load(URLRequest(url: url))
    }

    func loadVideo(videoID: String, startOffset: TimeInterval = 0) {
        hasLoadedInitialPage = true
        targetVideoID = videoID
        pendingStartOffset = max(0, startOffset)
        shouldAutoPlayOnLoad = true

        if detectedVideoID == videoID {
            let script = """
            (function(){
                var v = document.querySelector('video');
                if (!v) return;
                if (\(pendingStartOffset) > 0.5) { v.currentTime = \(pendingStartOffset); }
                v.muted = false;
                v.play().catch(function(){});
            })();
            """
            pendingStartOffset = 0
            shouldAutoPlayOnLoad = false
            webView.evaluateJavaScript(script, completionHandler: nil)
            return
        }

        if let watchURL = URL(string: "https://m.youtube.com/watch?v=\(videoID)") {
            webView.load(URLRequest(url: watchURL))
        }
    }

    func play() {
        webView.evaluateJavaScript("document.querySelector('video')?.play().catch(function(){});", completionHandler: nil)
    }

    func pause() {
        shouldAutoPlayOnLoad = false
        webView.evaluateJavaScript("document.querySelector('video')?.pause();", completionHandler: nil)
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, seconds)
        webView.evaluateJavaScript(
            "var v = document.querySelector('video'); if (v && isFinite(\(clamped))) { v.currentTime = \(clamped); }",
            completionHandler: nil
        )
    }

    func setPlaybackRate(_ rate: Float) {
        let clamped = min(2.0, max(0.5, rate))
        webView.evaluateJavaScript(
            "var v = document.querySelector('video'); if (v) { v.playbackRate = \(clamped); }",
            completionHandler: nil
        )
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

    // MARK: - Bridge Handling

    private func handleBridgeMessage(_ body: Any) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String else {
            return
        }

        let videoID = (dict["videoId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (dict["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (dict["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isPlaying = dict["isPlaying"] as? Bool ?? false
        let currentTime = dict["currentTime"] as? Double ?? 0
        let duration = dict["duration"] as? Double ?? 0

        if !videoID.isEmpty {
            detectedVideoID = videoID
            if !title.isEmpty {
                detectedTitle = InnerTubeService.sanitizeTitle(title)
            }
            if !artist.isEmpty {
                detectedArtist = artist
            }
            if duration.isFinite && duration > 0 {
                detectedDuration = duration
            }
        } else if type == "state" && !(dict["onWatch"] as? Bool ?? false) {
            detectedVideoID = nil
        }

        if shouldAutoPlayOnLoad,
           let targetVideoID,
           videoID == targetVideoID {
            let offset = pendingStartOffset
            shouldAutoPlayOnLoad = false
            pendingStartOffset = 0
            let playScript = """
            (function(){
                var v = document.querySelector('video');
                if (!v) return;
                if (\(offset) > 0.5 && Math.abs((v.currentTime || 0) - \(offset)) > 1.0) {
                    v.currentTime = \(offset);
                }
                v.muted = false;
                v.play().catch(function(){});
            })();
            """
            webView.evaluateJavaScript(playScript, completionHandler: nil)
        }

        switch type {
        case "state":
            onStateUpdate?(videoID, isPlaying, currentTime, duration)
        case "ended":
            onVideoEnded?(videoID)
        default:
            break
        }
    }

    private func syncNavigationState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
        if let title = webView.title, !title.isEmpty {
            pageTitle = title
        }
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor [weak self] in
            self?.handleBridgeMessage(body)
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

    private static let bridgeJavaScript = """
    (function() {
        if (window.__spotiphoneHooked) return;
        window.__spotiphoneHooked = true;

        var hookedVideo = null;
        var lastSentAt = 0;

        function currentVideoId() {
            try {
                var u = new URL(window.location.href);
                if (u.pathname.indexOf('/watch') === 0) {
                    return u.searchParams.get('v') || '';
                }
                if (u.pathname.indexOf('/shorts/') === 0) {
                    return u.pathname.split('/')[2] || '';
                }
            } catch (e) {}
            return '';
        }

        function currentMeta() {
            var titleEl = document.querySelector('h2.slim-video-information-title, .slim-video-information-title, h1.title, yt-formatted-string.ytd-watch-metadata');
            var title = titleEl ? (titleEl.textContent || '').trim() : (document.title || '').replace(/ - YouTube$/, '').trim();
            var artistEl = document.querySelector('.slim-owner-icon-and-title .yt-core-attributed-string, ytm-slim-owner-renderer a, #owner-name a');
            var artist = artistEl ? (artistEl.textContent || '').trim() : 'YouTube';
            return { title: title, artist: artist };
        }

        function postMsg(type, force) {
            var now = Date.now();
            if (!force && now - lastSentAt < 240) return;
            lastSentAt = now;

            var v = document.querySelector('video');
            var vid = currentVideoId();
            var meta = currentMeta();
            var duration = (v && isFinite(v.duration)) ? v.duration : 0;
            var currentTime = (v && isFinite(v.currentTime)) ? v.currentTime : 0;
            var isPlaying = Boolean(v && !v.paused && !v.ended && v.readyState >= 2);

            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spotiphoneBridge) {
                window.webkit.messageHandlers.spotiphoneBridge.postMessage({
                    type: type,
                    onWatch: vid.length > 0,
                    videoId: vid,
                    title: meta.title,
                    artist: meta.artist,
                    isPlaying: isPlaying,
                    currentTime: currentTime,
                    duration: duration
                });
            }
        }

        function attachVideo(v) {
            if (!v || v === hookedVideo) return;
            hookedVideo = v;
            ['play', 'pause', 'playing', 'durationchange', 'seeked'].forEach(function(evt) {
                v.addEventListener(evt, function() { postMsg('state', true); }, { passive: true });
            });
            v.addEventListener('timeupdate', function() { postMsg('state', false); }, { passive: true });
            v.addEventListener('ended', function() { postMsg('ended', true); }, { passive: true });
        }

        setInterval(function() {
            var v = document.querySelector('video');
            if (v && v !== hookedVideo) {
                attachVideo(v);
            }
            postMsg('state', false);
        }, 500);
    })();
    """
}

/// Embedded True-Black YouTube Web browser tab with Brave-Playlist-style "+ Save" to Spotiphone library.
struct YouTubeWebView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Track.dateAdded, order: .reverse) private var storedTracks: [Track]

    let audioEngine: AudioEngineManager
    let isVisible: Bool
    var accentColor: Color = OLEDTheme.accentDefault

    @State private var controller = YouTubeWebController.shared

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
                if audioEngine.isPlaying && !audioEngine.isWebPlaybackActive {
                    audioEngine.pause()
                }
                controller.loadHomeIfNeeded()
            }
        }
    }

    private var isCurrentVideoSaved: Bool {
        guard let videoID = controller.detectedVideoID else { return false }
        return storedTracks.contains { $0.source == .youtubeInnerTube(videoID: videoID) }
    }

    private var topControlBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticsManager.shared.selectionTick()
                controller.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.canGoBack ? .white : .white.opacity(0.3))
                    .frame(width: 30, height: 30)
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
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .disabled(!controller.canGoForward)

            HStack(spacing: 6) {
                if controller.isLoading {
                    ProgressView()
                        .tint(accentColor)
                        .scaleEffect(0.7)
                }
                Text(controller.pageTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let videoID = controller.detectedVideoID, !videoID.isEmpty {
                Button {
                    saveDetectedVideoToLibrary(videoID: videoID)
                } label: {
                    Label(isCurrentVideoSaved ? "Saved" : "Save", systemImage: isCurrentVideoSaved ? "checkmark" : "plus")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isCurrentVideoSaved ? accentColor : .black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(isCurrentVideoSaved ? accentColor.opacity(0.18) : accentColor)
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                HapticsManager.shared.selectionTick()
                controller.loadHome()
            } label: {
                Image(systemName: "house")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.selectionTick()
                controller.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(OLEDTheme.canvas)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(OLEDTheme.hairline)
                .frame(height: 0.5)
        }
    }

    private func saveDetectedVideoToLibrary(videoID: String) {
        if isCurrentVideoSaved {
            HapticsManager.shared.selectionTick()
            return
        }

        let cleanTitle = controller.detectedTitle.isEmpty
            ? InnerTubeService.sanitizeTitle(controller.pageTitle)
            : controller.detectedTitle
        let cleanArtist = controller.detectedArtist.isEmpty ? "YouTube" : controller.detectedArtist

        let track = Track(
            title: cleanTitle.isEmpty ? "YouTube Track" : cleanTitle,
            artist: cleanArtist,
            album: "YouTube",
            duration: controller.detectedDuration,
            source: .youtubeInnerTube(videoID: videoID),
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
        )
        modelContext.insert(track)
        try? modelContext.save()
        HapticsManager.shared.swipeQueueConfirm()
    }
}

private struct WKWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
