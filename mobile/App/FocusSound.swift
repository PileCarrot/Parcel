import AVFoundation
import SwiftUI
import UserNotifications

/// Sound under a focus session. The files are synthesized by Tools/make_sounds.swift, so there is nothing to license.
enum FocusSound: String, CaseIterable, Identifiable {
    case off, bamboo, hearth, calm
    static let key = "parcel.focus.sound"
    var id: Self { self }
    var label: String {
        switch self {
        case .off: "不放声音"
        case .bamboo: "风吹竹林"
        case .hearth: "雪夜炉火"
        case .calm: "轻音乐"
        }
    }
}

/// The sound when a session ends, in the notification and in the app. Synthesized by Tools/make_sounds.swift too.
enum FocusChime: String, CaseIterable, Identifiable {
    case cheer = "chime-cheer", bowl = "focus-end", bells = "chime-bells", wind = "chime-wind", marimba = "chime-marimba", off
    static let key = "parcel.focus.chime"
    static var current: FocusChime { UserDefaults.standard.string(forKey: key).flatMap(FocusChime.init) ?? .cheer }
    var id: Self { self }
    var label: String {
        switch self {
        case .cheer: "欢快"
        case .bowl: "铜钵"
        case .bells: "当当当当"
        case .wind: "风铃"
        case .marimba: "木琴"
        case .off: "不出声"
        }
    }
    var notificationSound: UNNotificationSound? {
        self == .off ? nil : UNNotificationSound(named: UNNotificationSoundName(rawValue + ".caf"))
    }
}

/// Plays the chosen sound only while the timer runs: it fades out on pause, on 结束 and when time is up.
@MainActor
final class FocusAudio {
    static let shared = FocusAudio()
    private var player: AVAudioPlayer?
    private var loaded = FocusSound.off
    private var generation = 0
    private var endTask: Task<Void, Never>?
    private var chimePlayer: AVAudioPlayer?

    /// One end-of-session chime, over whatever else is playing.
    func chime(_ chime: FocusChime = .current) {
        guard chime != .off, let url = Bundle.main.url(forResource: chime.rawValue, withExtension: "caf"),
              let next = try? AVAudioPlayer(contentsOf: url) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        chimePlayer = next
        next.play()
    }

    func sync(_ session: FocusSession?, sound: FocusSound) {
        endTask?.cancel()
        generation += 1
        guard sound != .off, session?.mode == .work, let deadline = session?.deadline, deadline > .now else { fadeOut(); return }
        if loaded != sound || player == nil {
            player?.stop()
            player = nil
            guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "m4a"),
                  let next = try? AVAudioPlayer(contentsOf: url) else { loaded = .off; return }
            next.numberOfLoops = -1
            next.volume = 0
            player = next
            loaded = sound
        }
        // Mixes with other audio and keeps going when the screen locks (UIBackgroundModes: audio).
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        guard let player else { return }
        if !player.isPlaying { player.play() }
        player.setVolume(0.8, fadeDuration: 1.5)
        let mine = generation
        endTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled, self?.generation == mine else { return }
            self?.fadeOut()
        }
    }

    private func fadeOut() {
        guard let player, player.isPlaying else { return }
        player.setVolume(0, fadeDuration: 1.5)
        let mine = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            // Unless the timer started again meanwhile.
            guard let self, self.generation == mine, self.player === player else { return }
            player.pause()
            // The end chime may still be ringing.
            if self.chimePlayer?.isPlaying != true {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}
