import Foundation
import ImageIO
import MediaPlayer
import UIKit

@MainActor
final class NowPlayingManager {
    struct Handlers: Sendable {
        var onPlay: @MainActor @Sendable () -> Void
        var onPause: @MainActor @Sendable () -> Void
        var onTogglePlayPause: @MainActor @Sendable () -> Void
        var onNextTrack: @MainActor @Sendable () -> Void
        var onPreviousTrack: @MainActor @Sendable () -> Void
        var onSeek: @MainActor @Sendable (TimeInterval) -> Void
    }

    private var isConfigured = false
    private let artworkCache: NSCache<NSString, MPMediaItemArtwork> = {
        let cache = NSCache<NSString, MPMediaItemArtwork>()
        cache.countLimit = 30
        return cache
    }()

    func configureRemoteCommands(_ handlers: Handlers) {
        guard !isConfigured else { return }
        isConfigured = true

        let commandCenter = MPRemoteCommandCenter.shared()

        // Enable only the core transport controls (Previous, Play/Pause, Next) and scrubber position.
        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { _ in
            Task { @MainActor in handlers.onPlay() }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { _ in
            Task { @MainActor in handlers.onPause() }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in handlers.onTogglePlayPause() }
            return .success
        }

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { _ in
            Task { @MainActor in handlers.onNextTrack() }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { _ in
            Task { @MainActor in handlers.onPreviousTrack() }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = positionEvent.positionTime
            Task { @MainActor in handlers.onSeek(targetTime) }
            return .success
        }

        // Explicitly disable unused commands so CarPlay does not display extra buttons.
        let disabledCommands: [MPRemoteCommand] = [
            commandCenter.skipForwardCommand,
            commandCenter.skipBackwardCommand,
            commandCenter.seekForwardCommand,
            commandCenter.seekBackwardCommand,
            commandCenter.changePlaybackRateCommand,
            commandCenter.ratingCommand,
            commandCenter.likeCommand,
            commandCenter.dislikeCommand,
            commandCenter.bookmarkCommand
        ]
        for command in disabledCommands {
            command.isEnabled = false
        }
    }

    func update(
        track: Track?,
        elapsedTime: TimeInterval,
        duration: TimeInterval,
        isPlaying: Bool
    ) {
        guard let track else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.displayArtist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if duration > 0 && duration.isFinite {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }

        if let artwork = loadArtwork(for: track) {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private lazy var fallbackArtwork: MPMediaItemArtwork = {
        let image = Self.makeFallbackArtworkImage(size: CGSize(width: 600, height: 600))
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }()

    private func loadArtwork(for track: Track) -> MPMediaItemArtwork? {
        let key = track.id as NSString
        if let cached = artworkCache.object(forKey: key) {
            return cached
        }
        guard let url = track.resolvedArtworkURL,
              let image = Self.downsampledImage(at: url, maxPixelSize: 600),
              image.size.width > 0,
              image.size.height > 0 else {
            return fallbackArtwork
        }
        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        artworkCache.setObject(artwork, forKey: key)
        return artwork
    }

    static func makeFallbackArtworkImage(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            let colors = [
                UIColor(red: 1.0, green: 0.56, blue: 0.05, alpha: 1.0).cgColor,
                UIColor(red: 1.0, green: 0.29, blue: 0.20, alpha: 1.0).cgColor
            ] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0.0, 1.0]
            ) {
                ctx.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: rect.maxX, y: rect.maxY),
                    options: []
                )
            } else {
                UIColor.systemOrange.setFill()
                ctx.fill(rect)
            }

            let symbolPointSize = min(size.width, size.height) * 0.42
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .semibold)
            if let note = UIImage(systemName: "music.note", withConfiguration: symbolConfig)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let noteSize = note.size
                let origin = CGPoint(
                    x: (size.width - noteSize.width) * 0.5,
                    y: (size.height - noteSize.height) * 0.5
                )
                note.draw(in: CGRect(origin: origin, size: noteSize))
            }
        }
    }

    private static func downsampledImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
