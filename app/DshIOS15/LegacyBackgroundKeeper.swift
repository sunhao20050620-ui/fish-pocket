import AVFoundation
import Combine
import Foundation
import OSLog

/// Keeps this process eligible to run while all windows are in the background.
@MainActor
final class LegacyBackgroundKeeper: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = LegacyBackgroundKeeper()

    @Published private(set) var enabled: Bool
    @Published private(set) var audioUnavailable = false

    private static let settingsKey = "legacyBackgroundKeepAlive"
    private static let log = Logger(subsystem: "com.wsw.dsh-ios.legacy15", category: "keepalive")
    private var backgrounded = false
    private var interrupted = false
    private var audioSessionActive = false
    private var player: AVAudioPlayer?

    private override init() {
        enabled = UserDefaults.standard.bool(forKey: Self.settingsKey)
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(audioInterrupted(_:)),
                           name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(audioReset(_:)),
                           name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.settingsKey)
        audioUnavailable = false
        if enabled && backgrounded { startAudio() }
        if !enabled { stopAudio() }
    }

    func setBackgrounded(_ backgrounded: Bool) {
        guard backgrounded != self.backgrounded else { return }
        if backgrounded {
            self.backgrounded = true
            if enabled { startAudio() }
        } else {
            stop()
        }
    }

    /// Release the audio now, including when the process has no remaining scene.
    func stop() {
        backgrounded = false
        stopAudio()
    }

    private func startAudio() {
        guard enabled, backgrounded, player == nil, !interrupted else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            let player = try AVAudioPlayer(data: Self.silence)
            player.delegate = self
            player.numberOfLoops = -1
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            audioSessionActive = true
            guard player.play() else {
                failAudio()
                return
            }
            self.player = player
            audioUnavailable = false
            Self.log.notice("Background audio started")
        } catch {
            failAudio()
        }
    }

    private func stopAudio() {
        interrupted = false
        if let player {
            player.delegate = nil
            player.stop()
            self.player = nil
            Self.log.notice("Background audio stopped")
        }
        if audioSessionActive {
            audioSessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func failAudio() {
        stopAudio()
        audioUnavailable = true
        Self.log.error("Background audio unavailable")
    }

    @objc private nonisolated func audioInterrupted(_ notification: Notification) {
        guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        DispatchQueue.main.async { [weak self] in
            self?.handleInterruption(began: type == .began, shouldResume: shouldResume)
        }
    }

    private func handleInterruption(began: Bool, shouldResume: Bool) {
        guard enabled, backgrounded else { return }
        if began {
            guard player != nil else { return }
            // The system already deactivated this session.
            audioSessionActive = false
            stopAudio()
            interrupted = true
        } else if interrupted {
            interrupted = false
            if shouldResume { startAudio() } else { failAudio() }
        }
    }

    @objc private nonisolated func audioReset(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.backgrounded, self.enabled else { return }
            self.audioSessionActive = false
            self.failAudio()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let identifier = ObjectIdentifier(player)
        DispatchQueue.main.async { [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == identifier else { return }
            self.failAudio()
        }
    }

    /// One second of zero, 16-bit mono PCM in WAV format. No bundled asset is needed.
    private static let silence: Data = {
        let sampleRate: UInt32 = 8_000
        let bytes = sampleRate * 2
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            Swift.withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(bytes + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)) // PCM header length
        append(UInt16(1)) // PCM format
        append(UInt16(1)) // mono
        append(sampleRate)
        append(bytes) // byte rate
        append(UInt16(2)) // bytes per frame
        append(UInt16(16)) // bits per sample
        data.append(contentsOf: "data".utf8)
        append(bytes)
        data.append(Data(count: Int(bytes)))
        return data
    }()
}
