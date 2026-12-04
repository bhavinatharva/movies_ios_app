//
//  GlobalPlayerManager.swift

//
//  Created by Antigravity on 14/05/26.
//

import SwiftUI
import Combine
import AVFoundation
#if canImport(TVVLCKit)
import TVVLCKit
#elseif canImport(MobileVLCKit)
import MobileVLCKit
#else
public protocol VLCMediaPlayerDelegate: AnyObject {}
public class VLCMediaPlayer {
    public weak var delegate: VLCMediaPlayerDelegate?
    public var media: VLCMedia?
    public var isPlaying: Bool = false
    public var state: VLCMediaPlayerState = .stopped
    public var time: VLCTime = VLCTime()
    public func play() {}
    public func pause() {}
    public func stop() {}
}
public class VLCMedia {
    public var length: VLCTime = VLCTime()
    public init(url: URL) {}
    public func addOptions(_ options: [AnyHashable: Any]) {}
}
public class VLCTime {
    public var intValue: Int32 = 0
    public init() {}
    public init(int: Int32) {
        self.intValue = int
    }
}
public enum VLCMediaPlayerState {
    case stopped, opening, buffering, ended, error, playing, paused
}
#endif

#if canImport(KSPlayer)
import KSPlayer
#endif

@MainActor
final class GlobalPlayerManager: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    static let shared = GlobalPlayerManager()
    
    // AVPlayer
    @Published var player: AVPlayer = AVPlayer()
    
    // VLC Player
    @Published var vlcPlayer = VLCMediaPlayer()
    @Published var isUsingVLC: Bool = false
    
    // KSPlayer
    @Published var isUsingKSPlayer: Bool = false
    @Published var ksPlayerUrl: URL?
    
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var isMinimized: Bool = false
    
    // Playback state
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isUserSeeking: Bool = false
    
    // Metadata for the Mini-Player & Global Full Screen Player
    @Published var currentTitle: String?
    @Published var currentArtwork: String?
    @Published var streamId: String?
    @Published var subtitle: String?
    @Published var isLive: Bool = false
    @Published var nextEpisodeTitle: String?
    @Published var onPlayNext: (() -> Void)?
    
    // Skip Intro state
    @Published var currentIntroMarker: IntroMarker? = nil
    @Published var showSkipIntro: Bool = false
    
    private let introService: IntroMarkerServiceProtocol = DummyIntroMarkerService.shared
    
    @Published var playbackError: String?
    
    var currentUrl: URL?
    private var currentHeaders: [String: String]?
    private var retryCount: Int = 0
    private var setupTask: Task<Void, Never>?
    
    // Internal observation
    private var timeObserver: Any?
    private var itemObservation: AnyCancellable?
    private var statusObservation: AnyCancellable?
    private var notificationObservers: [NSObjectProtocol] = []
    
    private override init() {
        super.init()
        setupAudioSession()
        setupObservers()
        vlcPlayer.delegate = self
    }
    
    private func setupAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Failed to setup audio session: \(error)")
        }
    }
    
    private func setupObservers() {
        let timeScale = CMTimeScale(NSEC_PER_SEC)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: timeScale), queue: .main) { [weak self] time in
            guard let self = self else { return }
            
            // Skip UI updates if app is in background to prevent PiP lag and hangs
            guard UIApplication.shared.applicationState == .active else { return }
            
            if !self.isUserSeeking {
                self.currentTime = time.seconds
                
                if !self.isLive, let marker = self.currentIntroMarker {
                    let isWithinIntro = time.seconds >= marker.start && time.seconds < marker.end
                    if self.showSkipIntro != isWithinIntro {
                        self.showSkipIntro = isWithinIntro
                    }
                } else if self.showSkipIntro {
                    self.showSkipIntro = false
                }
            }
            if let d = self.player.currentItem?.duration {
                let seconds = d.seconds
                if seconds.isFinite && seconds > 0 { self.duration = seconds }
            }
        }
        
        statusObservation = player.publisher(for: \.timeControlStatus).sink { [weak self] status in
            guard let self = self, !self.isUsingVLC else { return }
            self.isPlaying = (status == .playing || status == .waitingToPlayAtSpecifiedRate)
            self.isBuffering = (status == .waitingToPlayAtSpecifiedRate)
        }
        
        let nc = NotificationCenter.default
        notificationObservers.append(
            nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
                guard let self = self,
                      let item = notification.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? item.error
                self.handleAVPlayerFailure(error: err, item: item, url: self.currentUrl)
            }
        )
        notificationObservers.append(
            nc.addObserver(forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main) { [weak self] notification in
                guard let self = self,
                      let item = notification.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                print("GlobalPlayerManager: Playback stalled for \(self.currentUrl?.absoluteString ?? "unknown")")
                if self.isLive && self.retryCount < 3, let url = self.currentUrl {
                    self.retryCount += 1
                    self.isBuffering = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self = self, self.currentUrl == url else { return }
                        self.player.play()
                    }
                }
            }
        )
        notificationObservers.append(
            nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] notification in
                guard let self = self,
                      let item = notification.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                if !self.isLive {
                    self.isPlaying = false
                    self.isBuffering = false
                }
            }
        )
        notificationObservers.append(
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
                guard let self = self,
                      let userInfo = notification.userInfo,
                      let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                if type == .began {
                    if self.isUsingVLC { self.vlcPlayer.pause() } else { self.player.pause() }
                    self.isPlaying = false
                } else if type == .ended {
                    if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt,
                       AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume) {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        if self.isUsingVLC { self.vlcPlayer.play() } else { self.player.play() }
                        self.isPlaying = true
                    }
                }
            }
        )
        notificationObservers.append(
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
                guard let self = self,
                      let userInfo = notification.userInfo,
                      let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
                if reason == .oldDeviceUnavailable {
                    if self.isUsingVLC { self.vlcPlayer.pause() } else { self.player.pause() }
                    self.isPlaying = false
                }
            }
        )
    }
    
    func play(url: URL, title: String?, artwork: String?, isLive: Bool = false, streamId: String? = nil, subtitle: String? = nil, nextEpisodeTitle: String? = nil, headers: [String: String]? = nil, onPlayNext: (() -> Void)? = nil) {
        setupTask?.cancel()
        setupTask = nil
        
        guard isValidStreamURL(url) else {
            self.currentUrl = url
            self.playbackError = "Invalid stream URL. Please check the playlist or channel link."
            self.isPlaying = false
            self.isBuffering = false
            return
        }
        
        #if canImport(KSPlayer)
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = KSAVPlayer.self
        KSOptions.isAutoPlay = true
        #if targetEnvironment(simulator)
        KSOptions.hardwareDecode = false
        #endif
        #endif
        
        self.currentUrl = url
        self.currentHeaders = headers
        self.isLive = isLive
        self.retryCount = 0
        self.currentTitle = title
        self.currentArtwork = artwork
        self.streamId = streamId
        self.subtitle = subtitle
        self.nextEpisodeTitle = nextEpisodeTitle
        self.onPlayNext = onPlayNext
        self.isBuffering = true
        
        setupNewItem(url: url)
        
        self.isMinimized = false
    }
    
    private func isValidStreamURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        let allowedSchemes = ["http", "https", "rtsp", "rtmp", "file"]
        guard allowedSchemes.contains(scheme) else { return false }
        if scheme != "file" {
            return url.host != nil && !(url.host?.isEmpty ?? true)
        }
        return true
    }
    
    private func buildAssetOptions(for url: URL) -> [String: Any] {
        var headers = currentHeaders ?? [:]
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        }
        var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        if let cookies = HTTPCookieStorage.shared.cookies(for: url), !cookies.isEmpty {
            options[AVURLAssetHTTPCookiesKey] = cookies
        }
        return options
    }
    
    private func buildVLCOptions() -> [AnyHashable: Any] {
        var options: [AnyHashable: Any] = [
            "network-caching": 3000,
            "avcodec-hw": "none",
            "drop-late-frames": "",
            "skip-frames": ""
        ]
        if let headers = currentHeaders {
            for (key, value) in headers {
                let lower = key.lowercased()
                if lower == "user-agent" {
                    options["http-user-agent"] = value
                } else if lower == "referer" || lower == "referrer" {
                    options["http-referrer"] = value
                }
            }
        }
        return options
    }
    
    private func setupNewItem(url: URL) {
        playbackError = nil
        isBuffering = true
        let options = buildAssetOptions(for: url)
        
        setupTask?.cancel()
        setupTask = Task { [weak self] in
            guard let self = self else { return }
            let streamIdentifier = self.streamId ?? ""
            let marker = await self.introService.fetchIntroMarker(for: streamIdentifier)
            let streamType = await IPTVContentDetector.detectStreamType(from: url)
            
            guard !Task.isCancelled, self.currentUrl == url else { return }
            
            self.currentIntroMarker = marker
            self.showSkipIntro = false
            
            #if canImport(KSPlayer)
            print("GlobalPlayerManager: KSPlayer imported, routing stream to KSPlayer.")
            self.isUsingKSPlayer = true
            self.isUsingVLC = false
            self.ksPlayerUrl = url
            self.isBuffering = false
            return
            #endif
            
            if !streamType.isNativelySupported {
                print("GlobalPlayerManager: Stream type \(streamType) is not natively supported. Using VLCMediaPlayer.")
                self.startVLCPlayback(url: url)
                return
            }
            
            // Stop VLC if it was previously active
            if self.isUsingVLC {
                self.vlcPlayer.stop()
                self.isUsingVLC = false
            }
            
            let asset = AVURLAsset(url: url, options: options)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = self.isLive ? 1.0 : 10.0
            
            self.itemObservation?.cancel()
            self.itemObservation = item.publisher(for: \.status).sink { [weak self] status in
                guard let self = self, self.currentUrl == url else { return }
                switch status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.playbackError = nil
                case .failed:
                    self.handleAVPlayerFailure(error: item.error, item: item, url: url)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
            
            self.player.automaticallyWaitsToMinimizeStalling = true
            self.player.replaceCurrentItem(with: item)
            self.player.play()
        }
    }
    
    private func startVLCPlayback(url: URL) {
        player.pause()
        itemObservation?.cancel()
        itemObservation = nil
        player.replaceCurrentItem(with: nil)
        
        isUsingVLC = true
        isBuffering = true
        let media = VLCMedia(url: url)
        media.addOptions(buildVLCOptions())
        vlcPlayer.media = media
        
        // Delay play to allow SwiftUI to mount VLCPlayerRepresentable and set the drawable
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self = self, self.currentUrl == url, self.isUsingVLC else { return }
            self.vlcPlayer.play()
        }
    }
    
    private func handleAVPlayerFailure(error: Error?, item: AVPlayerItem?, url: URL?) {
        guard let url = url, self.currentUrl == url else { return }
        let diagnosedMessage = diagnoseError(error, item: item)
        print("GlobalPlayerManager AVPlayer Error: \(diagnosedMessage) | raw: \(error?.localizedDescription ?? "nil")")
        
        if let errorLog = item?.errorLog() {
            for event in errorLog.events {
                print("GlobalPlayerManager ErrorLog: status=\(event.errorStatusCode) domain=\(event.errorDomain) comment=\(event.errorComment ?? "")")
            }
        }
        
        if isLive && retryCount < 3 {
            retryCount += 1
            print("GlobalPlayerManager: Retrying live stream (\(retryCount)/3)...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, self.currentUrl == url else { return }
                self.setupNewItem(url: url)
            }
        } else {
            print("GlobalPlayerManager: AVPlayer failed, falling back to VLCMediaPlayer")
            self.playbackError = nil
            self.startVLCPlayback(url: url)
        }
    }
    
    private func diagnoseError(_ error: Error?, item: AVPlayerItem?) -> String {
        if let errorLog = item?.errorLog(), let lastEvent = errorLog.events.last {
            switch lastEvent.errorStatusCode {
            case 401, 403:
                return "Stream authentication failed (HTTP \(lastEvent.errorStatusCode))."
            case 404:
                return "Stream not found (HTTP 404)."
            case 500...599:
                return "Stream server error (HTTP \(lastEvent.errorStatusCode))."
            default:
                break
            }
        }
        
        if let nsError = error as NSError? {
            if nsError.domain == NSURLErrorDomain {
                switch nsError.code {
                case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                    return "No internet connection. Please check your network."
                case NSURLErrorTimedOut:
                    return "Connection timed out while loading the stream."
                case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                    return "Could not resolve stream server address."
                case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid:
                    return "SSL/TLS security error connecting to stream."
                case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
                    return "Invalid stream URL."
                default:
                    break
                }
            } else if nsError.domain == AVFoundationErrorDomain {
                switch nsError.code {
                case AVError.fileFormatNotRecognized.rawValue, AVError.failedToParse.rawValue:
                    return "Unsupported stream format or invalid playlist."
                case AVError.contentIsNotAuthorized.rawValue:
                    return "Stream is not authorized for playback."
                default:
                    break
                }
            }
            return nsError.localizedDescription
        }
        return "Playback failed."
    }
    
    func stop() {
        setupTask?.cancel()
        setupTask = nil
        if isUsingKSPlayer {
            ksPlayerUrl = nil
            isUsingKSPlayer = false
        } else if isUsingVLC {
            vlcPlayer.stop()
        } else {
            player.pause()
            itemObservation?.cancel()
            itemObservation = nil
            player.replaceCurrentItem(with: nil)
        }
        self.isPlaying = false
        self.isBuffering = false
        self.isMinimized = false
        self.playbackError = nil
        self.currentIntroMarker = nil
        self.showSkipIntro = false
        self.currentTitle = nil
        self.currentArtwork = nil
        self.currentUrl = nil
        self.currentHeaders = nil
        self.isUsingVLC = false
    }
    
    func togglePlayPause() {
        if isUsingVLC {
            if vlcPlayer.isPlaying {
                vlcPlayer.pause()
                isPlaying = false
            } else {
                vlcPlayer.play()
                isPlaying = true
            }
        } else {
            if player.timeControlStatus == .playing || player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                player.pause()
                isPlaying = false
            } else {
                player.play()
                isPlaying = true
            }
        }
    }
    
    func mediaPlayerStateChanged(_ aNotification: Notification!) {
        guard isUsingVLC else { return }
        
        // Use DispatchQueue.main.async to ensure we're updating on the main thread
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isPlaying = self.vlcPlayer.isPlaying
            
            switch self.vlcPlayer.state {
            case .opening, .buffering:
                self.isBuffering = true
            case .playing:
                self.isBuffering = false
                self.playbackError = nil
            case .error:
                self.isBuffering = false
                self.playbackError = "Unable to play this stream. The format may be unsupported or the stream is offline."
                self.isPlaying = false
            case .ended, .stopped:
                self.isBuffering = false
                self.isPlaying = false
            default:
                break
            }
        }
    }
    
    func mediaPlayerTimeChanged(_ aNotification: Notification!) {
        guard isUsingVLC else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if !self.isUserSeeking {
                self.currentTime = Double(self.vlcPlayer.time.intValue) / 1000.0
                let totalLength = Double(self.vlcPlayer.media?.length.intValue ?? 0) / 1000.0
                if totalLength > 0 {
                    self.duration = totalLength
                }
            }
        }
    }
    
    func minimize() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            isMinimized = true
        }
    }
    
    func maximize() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            isMinimized = false
        }
    }
}
