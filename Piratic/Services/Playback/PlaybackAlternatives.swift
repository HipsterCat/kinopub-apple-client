//
//  PlaybackAlternatives.swift
//  Piratic
//

import Foundation
import KinoPubBackend

/// Other sources for a film or an episode that failed to play, offered as buttons in the
/// player's «Не удалось загрузить» alert. Nothing switches by itself (Sasha, 2026-12-11:
/// «переключение … ужасно будет работать … надо предлагать человеку при ошибке другие
/// источники»): the viewer picks one, and it plays in the same player.
///
/// The detail page knows what each source has (`MediaItemModel.playbackAlternatives`), the
/// player only the item that failed: the page registers its title here and the player asks
/// by the failed item's title id. A page that is gone offers nothing.
@MainActor
final class PlaybackAlternatives {
  static let shared = PlaybackAlternatives()

  /// What picking a source ends in: the video and the mode it plays in, or why not.
  enum Outcome {
    case play(any PlayableItem, WatchMode)
    case failed(String)
  }

  struct Alternative: Identifiable {
    /// The source: «filmix», «soap4me», «kinopub».
    let id: String
    /// The button: «Смотреть на Filmix».
    let title: String
    let resolve: @MainActor () async -> Outcome
  }

  private var providers: [Int: @MainActor (any PlayableItem) -> [Alternative]] = [:]

  /// The page of `titleID` offers these; a later page of the same title replaces them.
  func register(titleID: Int, provider: @escaping @MainActor (any PlayableItem) -> [Alternative]) {
    guard titleID != 0 else { return }
    providers[titleID] = provider
  }

  func alternatives(for item: any PlayableItem) -> [Alternative] {
    providers[item.metadata.id]?(item) ?? []
  }
}
