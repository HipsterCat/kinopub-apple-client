import Foundation
import KinoPubBackend

class SeasonModel: ObservableObject {

  public var season: Season
  public var linkProvider: NavigationLinkProvider

  init(season: Season, linkProvider: NavigationLinkProvider) {
    self.season = season
    self.linkProvider = linkProvider
  }
  
  func filledEpisode(_ episode: Episode) -> Episode {
    episode.stamped(season: season.number, mediaId: season.mediaId, seriesTitle: episode.seriesTitle)
  }
}
