//
//  PlaybackAudioSession.swift
//  Piratic
//
//  The audio session video playback needs, activated around a `PlayerManager`.
//

#if os(iOS) || os(visionOS) || os(tvOS)
import AVFoundation
import UIKit
import PiraticLogging
import OSLog

/// **Why the iPhone player was silent.** An app that never configures its session gets
/// `.soloAmbient`, and that category is *obeys the Ring/Silent switch* by definition: with
/// the switch down there is no sound and no way to turn any on, because the volume buttons
/// are moving the ringer, not media. `.playback` is the category for media that is the
/// point of the app — it plays through the silent switch, takes the media volume, and is
/// the category Picture in Picture and background audio are only granted with.
///
/// `.longFormVideo` is the routing policy for a video app (AirPlay 2 video routes rather
/// than mirroring). **Apple API limitation:** `AVAudioSession.RouteSharingPolicy.longFormVideo`
/// is `API_UNAVAILABLE(tvos)` in the tvOS 26 SDK — the constant does not compile there at
/// all, so the policy is iOS-only rather than merely attempted everywhere. Re-probe on the
/// next SDK. Where it is available it is still only attempted: a policy the device refuses
/// must not cost us the category.
enum PlaybackAudioSession {

  /// One serial queue for every category / activation change: they used to be separate
  /// detached tasks, and the hero preview's `.ambient` landing after a film's `.playback`
  /// would have silenced the film.
  private static let queue = DispatchQueue(label: "piratic.audio-session", qos: .userInitiated)

  /// Off the main thread on purpose: `setActive` blocks on the audio daemon, and UIKit
  /// says so out loud ("This method can lead to UI unresponsiveness if called on the main
  /// thread") — the call used to come straight from `preparePlayback`, which is main-actor.
  static func activate() {
    queue.async {
      wanted = true
      attemptActivation()
    }
  }

  /// Whether a film still wants the session: set by `activate`, cleared by `deactivate`.
  /// Touched only on `queue`.
  nonisolated(unsafe) private static var wanted = false
  /// The `didBecomeActive` observer waiting to retry a refused activation. Only on `queue`.
  nonisolated(unsafe) private static var retryObserver: NSObjectProtocol?

  /// A session cannot go active while the app is not in front: opened from a Siri
  /// Suggestion or a notification, or left for another app during the start, the call fails
  /// with «Session activation failed» and the film stayed on the ambient preview's session
  /// — no sound past the silent switch, and AVFoundation holding back the load (Sasha's log,
  /// 2026-12-05). Such a refusal is retried once the app is active again.
  private static func attemptActivation() {
    let session = AVAudioSession.sharedInstance()
    do {
      try setPlaybackCategory(on: session)
      try session.setActive(true)
      if retryObserver != nil {
        Logger.app.info("Audio session active after retry")
      }
      clearRetry()
    } catch {
      Logger.app.error("Audio session activation failed: \(error.localizedDescription); retrying when the app is active")
      guard retryObserver == nil else { return }
      retryObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
      ) { _ in
        queue.async {
          guard wanted else { return clearRetry() }
          attemptActivation()
        }
      }
    }
  }

  private static func clearRetry() {
    if let retryObserver { NotificationCenter.default.removeObserver(retryObserver) }
    retryObserver = nil
  }

  private static func setPlaybackCategory(on session: AVAudioSession) throws {
#if os(iOS) || os(visionOS)
    do {
      try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
      return
    } catch {
      Logger.app.debug("Long-form video policy refused: \(error.localizedDescription)")
    }
#endif
    try session.setCategory(.playback, mode: .moviePlayback)
  }

#if os(iOS) || os(visionOS)
  /// The muted trailer behind the title hero: `.ambient` mixes with whatever is already
  /// playing (music, a podcast) instead of stopping it, which a muted `AVPlayer` under
  /// `.playback` or the default `.soloAmbient` still does. Not activated here: the
  /// player does that itself. Only asked for while no film is up (`TrailerPreviewModel`
  /// holds while `PlaybackSession` has a manager), and the queue keeps a film's
  /// `.playback` that comes after it from being overtaken.
  static func prepareAmbientPreview() {
    queue.async {
      let session = AVAudioSession.sharedInstance()
      guard session.category != .ambient else { return }
      do {
        try session.setCategory(.ambient, mode: .default)
      } catch {
        Logger.app.debug("Ambient category refused: \(error.localizedDescription)")
      }
    }
  }
#endif

  /// Handing the session back is what lets whatever was playing before us resume. Called
  /// when a stream is torn down, never merely when it pauses. Off-main like `activate`.
  static func deactivate() {
    queue.async {
      wanted = false
      clearRetry()
      do {
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      } catch {
        // Routine: the session refuses to go inactive while any of our audio is still
        // winding down. The next `activate()` re-establishes it either way.
        Logger.app.debug("Audio session deactivation skipped: \(error.localizedDescription)")
      }
    }
  }
}
#endif
