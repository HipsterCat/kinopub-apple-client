//
//  EpisodeSpoilers.swift
//  PiraticUI
//
//  Settings › Details › Spoilers, applied: an episode the viewer has not started keeps
//  its name, synopsis and still to itself (scout finding #16 — the switches existed and
//  were read nowhere). Started or watched episodes show everything.
//

import Foundation
import KinoPubBackend

public enum EpisodeSpoilers {
  public static let hideDescriptionsKey = "settings.details.spoilers.hideDescriptions"
  public static let hideTitlesKey = "settings.details.spoilers.hideTitles"
  public static let blurPreviewsKey = "settings.details.spoilers.blurPreviews"

  public static var hidesDescriptions: Bool { UserDefaults.standard.bool(forKey: hideDescriptionsKey) }
  public static var hidesTitles: Bool { UserDefaults.standard.bool(forKey: hideTitlesKey) }
  public static var blursPreviews: Bool { UserDefaults.standard.bool(forKey: blurPreviewsKey) }

  /// Not watched and not started: what is in it is still ahead of the viewer.
  public static func isAhead(_ episode: Episode) -> Bool {
    !episode.isWatched && episode.watchProgress.resumeFraction == nil
  }

  public static func hidesTitle(of episode: Episode) -> Bool { hidesTitles && isAhead(episode) }
  public static func hidesDescription(of episode: Episode) -> Bool { hidesDescriptions && isAhead(episode) }
  public static func blursStill(of episode: Episode) -> Bool { blursPreviews && isAhead(episode) }

  /// The still's URL marked for a blurred decode (`ArtworkPipeline` reads the mark, drops it
  /// and blurs). A mark rather than a flag on every view: the SwiftUI cards, the TVUIKit
  /// cells and the Info sheet all load through the pipeline by URL.
  public static func blurred(_ url: String) -> String {
    guard !url.isEmpty, !url.hasSuffix(markSuffix) else { return url }
    return url + markSuffix
  }

  public static func blurred(_ url: URL) -> URL {
    URL(string: blurred(url.absoluteString)) ?? url
  }

  static let fragment = "piratic-spoiler"
  private static let markSuffix = "#" + fragment

  /// The URL without the mark, and whether it had one.
  static func unmarked(_ url: URL) -> (url: URL, blurred: Bool) {
    guard url.fragment == fragment, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return (url, false)
    }
    components.fragment = nil
    return (components.url ?? url, true)
  }
}
