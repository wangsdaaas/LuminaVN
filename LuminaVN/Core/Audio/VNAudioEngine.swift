import Foundation
import AVFoundation

@MainActor
final class VNAudioEngine {
    static let audioExtensions = ["ogg", "wav", "mp3", "m4a", "aac", "caf"]

    private var bgmPlayer: AVAudioPlayer?
    private var sePlayers: [Int: AVAudioPlayer] = [:]
    private(set) var currentBGMPath: String?
    private var bgmVolume: Float = 0.85
    private var seVolume: Float = 0.90

    init() {
        configureAudioSession()
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Non-fatal in simulator or restricted audio states
        }
    }

    func updateVolumes(bgm: Double, se: Double) {
        self.bgmVolume = Float(max(0, min(1, bgm)))
        self.seVolume = Float(max(0, min(1, se)))
        bgmPlayer?.volume = bgmVolume
        for player in sePlayers.values {
            player.volume = seVolume
        }
    }

    func playBGM(from vfs: VirtualFileSystem, path: String, loop: Bool = true, fadeInDuration: TimeInterval = 0) {
        let normalized = VNPathNormalizer.normalize(path)
        if currentBGMPath == normalized, bgmPlayer?.isPlaying == true {
            return
        }
        stopBGM(fadeOutDuration: 0)
        guard let raw = vfs.readFile(path, candidateExtensions: Self.audioExtensions),
              let playable = prepareAudioData(raw) else {
            return
        }
        do {
            let player = try AVAudioPlayer(data: playable)
            player.numberOfLoops = loop ? -1 : 0
            if fadeInDuration > 0.05 {
                player.volume = 0.01
                player.prepareToPlay()
                player.play()
                player.setVolume(bgmVolume, fadeDuration: fadeInDuration)
            } else {
                player.volume = bgmVolume
                player.prepareToPlay()
                player.play()
            }
            bgmPlayer = player
            currentBGMPath = normalized
        } catch {
            currentBGMPath = nil
        }
    }

    func stopBGM(fadeOutDuration: TimeInterval = 0) {
        guard let player = bgmPlayer else {
            currentBGMPath = nil
            return
        }
        if fadeOutDuration > 0.05 {
            player.setVolume(0, fadeDuration: fadeOutDuration)
            let captured = player
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeOutDuration) {
                captured.stop()
            }
        } else {
            player.stop()
        }
        bgmPlayer = nil
        currentBGMPath = nil
    }

    func playSE(from vfs: VirtualFileSystem, path: String, channel: Int = 0, loop: Bool = false) {
        stopSE(channel: channel)
        guard let raw = vfs.readFile(path, candidateExtensions: Self.audioExtensions),
              let playable = prepareAudioData(raw) else {
            return
        }
        do {
            let player = try AVAudioPlayer(data: playable)
            player.numberOfLoops = loop ? -1 : 0
            player.volume = seVolume
            player.prepareToPlay()
            player.play()
            sePlayers[channel] = player
        } catch {
            // Ignore malformed audio clips
        }
    }

    func stopSE(channel: Int? = nil) {
        if let ch = channel {
            sePlayers[ch]?.stop()
            sePlayers.removeValue(forKey: ch)
        } else {
            for p in sePlayers.values { p.stop() }
            sePlayers.removeAll()
        }
    }

    func stopAll() {
        stopBGM()
        stopSE()
    }

    /// Converts OGG Vorbis data into PCM WAV via OggBridge when needed; passes WAV/MP3/M4A directly.
    private func prepareAudioData(_ data: Data) -> Data? {
        if data.count >= 4,
           data[0] == 0x4F, data[1] == 0x67, data[2] == 0x67, data[3] == 0x53 { // "OggS"
            return data.withUnsafeBytes { rawBuf -> Data? in
                guard let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return nil
                }
                var outLen: Int = 0
                guard let wavPtr = lumina_ogg_decode_to_wav(ptr, data.count, &outLen) else {
                    return nil
                }
                defer { lumina_free_buffer(wavPtr) }
                return Data(bytes: wavPtr, count: outLen)
            }
        }
        return data
    }
}
