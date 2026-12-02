//
//  MediaActionCopy.swift
//  PiraticUI
//
//  Human labels for media action controls. See `docs/product/media-actions.md`.
//

import Foundation
import KinoPubBackend
import PiraticMedia

public enum MediaActionCopy {

  /// Fresh Play on an episode, spoken: `Play S1, E1` / `1 сезон, 1 серия`. The capsule
  /// itself says only the verb (`playCaption`).
  public static func playEpisodeTitle(season: Int, episode: Int, seasonCount: Int? = nil) -> String {
    let format = localizedFormat("MediaAction_PlayEpisodeRef", fallback: "Play %@")
    return String(format: format, reference(season, episode, seasonCount))
  }

  /// Replay, spoken — EN `Replay S1, E1`; RU the episode phrase. The capsule says the verb.
  public static func replayEpisodeTitle(season: Int, episode: Int, seasonCount: Int? = nil) -> String {
    let format = localizedFormat("MediaAction_ReplayEpisodeRef", fallback: "Replay %@")
    return String(format: format, reference(season, episode, seasonCount))
  }

  /// Time left at the hero's length: `Ещё 53 мин` / `53 min left` (`RemainingText`).
  public static func remainingLabel(progress: Double, durationSeconds: Int) -> String {
    RemainingText(progress: progress, durationSeconds: durationSeconds)
      .formatted(MediaSurface.heroAction.runtimeLength)
  }

  /// Fresh Play on a non-episodic title.
  public static func playTitle(kind: MediaPresentationKind) -> String {
    switch kind {
    // A concert is played, not watched (Sasha, 2026-10-25).
    case .concert:
      return localizedFormat("MediaAction_Play", fallback: "Play")
    case .standup:
      let value = localized("MediaAction_WatchNow")
      return value == "MediaAction_WatchNow" ? "Watch Now" : value
    case .documentary, .fiction, .animation:
      return localized("Watch Movie")
    case .show:
      return localized("Play")
    }
  }

  /// A menu item does, where the hero's capsule says what is: «Отслеживать» / «Не
  /// отслеживать». Series only.
  public static func followMenuTitle(isFollowing: Bool) -> String {
    isFollowing ? localized("Stop Tracking") : localized("Track")
  }

  /// A version's play pill: kino.pub's name for it when there is one ("24 fps"), else
  /// «Смотреть» for the first and «Вторая версия» for the second.
  public static func versionTitle(name: String?, index: Int,
                                  kind: MediaPresentationKind = .fiction) -> String {
    if let name, !name.isEmpty { return name }
    switch index {
    case 0 where kind == .concert: return playTitle(kind: kind)
    case 0: return localizedFormat("Watch", fallback: "Watch")
    case 1: return localizedFormat("MediaAction_SecondVersion", fallback: "Second Version")
    default: return localizedFormat("MediaAction_ThirdVersion", fallback: "Third Version")
    }
  }

  /// «+ ещё 2» on the pill that stands for the versions without one.
  public static func moreVersionsTitle(_ count: Int) -> String {
    String(format: localizedFormat("+ %d more", fallback: "+ %d more"), count)
  }

  public static func followTitle(isFollowing: Bool) -> String {
    isFollowing
      ? localized("Tracking")
      : localized("Track")
  }

  /// Primary play capsule title for a given playback state + presentation kind.
  /// `isSeries` is the title's type, including before `seasons` has arrived: a known
  /// series must not say "Watch Movie" in that gap.
  public static func playCaption(
    playback: PlaybackButtonContent,
    kind: MediaPresentationKind,
    seasonCount: Int? = nil,
    isSeries: Bool = false
  ) -> (title: String, progress: Double?, accessibility: String) {
    switch playback {
    case .play(let season, let episode):
      if let season, let episode {
        // The verb alone, as the Apple TV app on iPhone: «Смотреть», never the episode —
        // so Play is one width before and after seasons arrive and doesn't jump on tvOS
        // (Sasha, 2026-12-02). Which episode is in the synopsis' lead
        // («1 сезон, 8 серия: Название.») and in VoiceOver's label.
        let spoken = playEpisodeTitle(season: season, episode: episode, seasonCount: seasonCount)
        return (localized("Play"), nil, spoken)
      }
      if isSeries {
        let title = localized("Play")
        return (title, nil, title)
      }
      let title = playTitle(kind: kind)
      return (title, nil, title)

    case .resume(let progress, let season, let episode, let durationSeconds):
      if let season, let episode {
        // «Продолжить» over its bar; the episode is in the synopsis' lead.
        let text = EpisodeText(season: season, number: episode, seasonCount: seasonCount)
        let spoken = text.accessibilityLabel()
        return (localized("Resume"), progress, localized("Resume") + " " + spoken)
      }
      let remaining = RemainingText(progress: progress, durationSeconds: durationSeconds)
      return (remaining.formatted(MediaSurface.heroAction.runtimeLength), progress,
              remaining.accessibilityLabel())

    case .playAgain(let season, let episode):
      if let season, let episode {
        let spoken = replayEpisodeTitle(season: season, episode: episode, seasonCount: seasonCount)
        return (localized("Play Again"), nil, spoken)
      }
      let title = localized("Play Again")
      return (title, nil, title)
    }
  }

  private static func reference(_ season: Int, _ episode: Int, _ seasonCount: Int?) -> String {
    EpisodeText(season: season, number: episode, seasonCount: seasonCount).text(for: .heroAction)
  }

  public static func localized(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), locale: interfaceLocale)
  }

  private static func localizedFormat(_ key: String, fallback: String) -> String {
    let value = String(localized: String.LocalizationValue(key), locale: interfaceLocale)
    return value == key ? fallback : value
  }

  /// In-app `selectedLanguage` — Foundation's process locale stays pinned until relaunch.
  private static var interfaceLocale: Locale {
    let code = UserDefaults.standard.string(forKey: "selectedLanguage")
      ?? Locale.current.language.languageCode?.identifier
      ?? "en"
    return Locale(identifier: code.hasPrefix("ru") ? "ru_RU" : "en_US")
  }
}
