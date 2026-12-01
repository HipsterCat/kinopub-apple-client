//
//  NavigationLinkProvider.swift
//  Piratic
//
//  Created by Kirill Kunst on 31.07.2023.
//

import Foundation
import KinoPubBackend
import PiraticMetadata

protocol NavigationLinkProvider {
  func link(for item: MediaItem) -> any Hashable
  func player(for item: any PlayableItem) -> any Hashable
  func trailerPlayer(for item: any PlayableItem) -> any Hashable
  func seasons(for seasons: [Season]) -> any Hashable
  func season(for season: Season) -> any Hashable
  /// Where a name in the credits leads: the catalog narrowed to that person.
  func person(for person: MediaPerson) -> any Hashable
  /// A collection shelf's header — the collection's own page.
  func collection(_ collection: Collection) -> any Hashable
  /// A detail page's Ratings and Reviews block — the same content, unclamped.
  func ratingsAndReviews(_ payload: RatingsAndReviews) -> any Hashable
  /// A detail page's cast rail — the full cast & crew company.
  func castAndCrew(_ payload: CastAndCrew) -> any Hashable
  /// A detail page's «Награды и фестивали» — every award, grouped by prize.
  func awards(_ payload: TitleAwards) -> any Hashable
  /// A detail page's «Трейлеры и видео» — every video, in a grid.
  func videos(_ payload: TitleVideos) -> any Hashable
}

/// One provider for every tab stack — destinations are always `Route`.
struct AppRoutesLinkProvider: NavigationLinkProvider {
  func link(for item: MediaItem) -> any Hashable { Route.details(item) }
  func player(for item: any PlayableItem) -> any Hashable { Route.player(item, token: UUID()) }
  func trailerPlayer(for item: any PlayableItem) -> any Hashable { Route.trailerPlayer(item, token: UUID()) }
  func seasons(for seasons: [Season]) -> any Hashable { Route.seasons(seasons) }
  func season(for season: Season) -> any Hashable { Route.season(season) }
  func person(for person: MediaPerson) -> any Hashable { Route.person(person) }
  func collection(_ collection: Collection) -> any Hashable { Route.collection(collection) }
  func ratingsAndReviews(_ payload: RatingsAndReviews) -> any Hashable {
    Route.ratingsAndReviews(payload)
  }
  func castAndCrew(_ payload: CastAndCrew) -> any Hashable {
    Route.castAndCrew(payload)
  }
  func awards(_ payload: TitleAwards) -> any Hashable {
    Route.awards(payload)
  }
  func videos(_ payload: TitleVideos) -> any Hashable {
    Route.titleVideos(payload)
  }
}

typealias MainRoutesLinkProvider = AppRoutesLinkProvider
typealias CatalogRoutesLinkProvider = AppRoutesLinkProvider
typealias SearchRoutesLinkProvider = AppRoutesLinkProvider
typealias BookmarksRoutesLinkProvider = AppRoutesLinkProvider
typealias DownloadsRoutesLinkProvider = AppRoutesLinkProvider
