#if os(tvOS)
//
//  MediaItemTVPage.swift
//  Piratic
//
//  The tvOS detail page under the hero: `MediaItemTVSections` says what is on it, one
//  `TVEmbeddedPage` draws it, and this is what a Select on any of it does.
//
//  Navigation goes through the same hook the TVUIKit rails use (`mediaNavigation`), a card
//  that was cut short opens the shared info popup (the clipped thing is the trigger), a
//  hidden spoiler shows itself in place, and the stills open a gallery.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI

struct MediaItemTVPage: View {
  @ObservedObject var model: MediaItemModel
  /// One coordinator for every poster row on the page, shared with the page above it.
  @ObservedObject var cardMenu: MediaCardMenuCoordinator

  @Environment(NavigationState.self) private var navigationState
  @Environment(\.mediaNavigation) private var mediaNavigation
  @EnvironmentObject private var authState: AuthState

  @State private var revealedFacts: Set<String> = []
  @State private var popup: Popup?
  @State private var selectedReview: Review?
  @State private var showsGallery = false

  /// What the info popup holds. Content comes from the model at the moment of the tap, so
  /// a popup is only the id of the thing that was selected.
  enum Popup: Identifiable, Equatable {
    case fact(text: String)
    case spec(id: String)

    var id: String {
      switch self {
      case .fact(let text): return "fact.\(text.hashValue)"
      case .spec(let id): return "spec.\(id)"
      }
    }
  }

  private var input: MediaItemTVSections.Input {
    .init(mediaItem: model.mediaItem,
          metadata: model.externalMetadata,
          likeCount: model.likeCount,
          dislikeCount: model.dislikeCount,
          myVote: model.myVote,
          relatedRows: model.relatedRows,
          authorGroup: model.authorGroup,
          castGroup: model.castGroup,
          revealedFacts: revealedFacts,
          skipPreview: model.skipPreview,
          watchOffers: model.watchOffers,
          watchCountry: model.watchCountry,
          kinoPubCatalogID: model.kinoPubCatalogID,
          kinoPubConnected: authState.userState == .authorized,
          collectionAwards: model.collectionAwards,
          characters: model.characters,
          concertMusic: model.concertMusic)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
      TVEmbeddedPage(
        sections: MediaItemTVSections.make(input),
        accessibilityID: "piratic.page.detail",
        onSelect: { _, item in select(item) },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(for: card,
                                        surface: .shelf,
                                        menu: cardMenu,
                                        pushRoute: { navigationState.push($0) },
                                        openURL: { _ in })
        }
      )
      // Without a full-width focus section Up from the right side of a row can miss the
      // hero and jump to the tab bar — the engine searches straight up.
      .focusSection()

      // Where the title came from and when — and the metadata debug log, a dev tool.
      MediaItemInfoColumns.InfoFooter(mediaItem: model.mediaItem,
                                      attribution: model.externalMetadata.attribution,
                                      tmdbId: model.externalMetadata.tmdbId,
                                      isSeries: model.mediaItem.isSeries,
                                      debugLog: model.externalMetadata.debugLog)
        .padding(.horizontal, MediaItemLayout.horizontalInset)
        // HIG: 60 pt from the bottom of the screen, which is where the page ends.
        .padding(.bottom, 60)
    }
    .infoPopup(popupTitle, isPresented: popupBinding) { popupContent }
    .mediaReviewSheet($selectedReview, item: model.mediaItem)
    .fullScreenCover(isPresented: $showsGallery) {
      StillsGallery(stills: model.externalMetadata.stills)
    }
  }

  // MARK: - Select

  private func select(_ item: TVPageItem) {
    switch item {
    case .card(let card):
      let destination = model.relatedItem(forCardID: card.id)
        .map { model.linkProvider.link(for: $0) } ?? Route.detailsById(card.id)
      mediaNavigation?(destination)

    case .person(let card):
      if card.id.hasPrefix(MediaItemTVSections.ID.performerPrefix) {
        guard let performer = MediaItemTVSections.performer(for: card, in: model.concertMusic,
                                                            sourceItemID: model.mediaItem.id) else { return }
        mediaNavigation?(model.linkProvider.person(for: performer))
        return
      }
      if card.id.hasPrefix(MediaItemTVSections.ID.characterPrefix) {
        guard let voice = MediaItemTVSections.voicePerson(for: card, in: model.characters,
                                                          sourceItemID: model.mediaItem.id) else { return }
        mediaNavigation?(model.linkProvider.person(for: voice))
        return
      }
      guard let person = MediaItemTVSections.person(from: card,
                                                   metadata: model.externalMetadata,
                                                   sourceItemID: model.mediaItem.id) else { return }
      mediaNavigation?(model.linkProvider.person(for: person))

    case .info(let card):
      select(card)

    // The pills of type, year, country and genre that opened a narrowed search are gone: the
    // table under the page says what they said.
    case .chip, .feature, .hero, .masthead, .groupTitle, .placeholder, .tile:
      break
    }
  }

  private func select(_ card: TVPageInfoCard) {
    switch card {
    case .rating(let rating):
      // kino.pub's own score is the one the viewer can add to — once: votes are one-shot.
      if rating.id == MediaItemTVSections.ID.kinoPubScore {
        model.askToVote()
      }

    case .reviews:
      // The reviews' own words are read on a page of their own, and this card is the way in.
      openRatingsAndReviews(.all)

    case .scoreSummary(let summary):
      openRatingsAndReviews(summary.kind == .viewers ? .viewers : .critics)

    case .review(let review):
      selectedReview = review.presentation.review

    case .fact(let fact):
      if fact.isHidden {
        revealedFacts.insert(fact.id)
      } else {
        popup = .fact(text: fact.text)
      }

    case .gallery:
      showsGallery = true

    case .spec(let spec):
      // Select reads a card in full only where there is more to read; the others are for focus.
      if spec.opensInPopup { popup = .spec(id: spec.id) }

    case .track(let track):
      // A service on «Где смотреть»: its own Apple TV app, where JustWatch has the link. There
      // is no browser on Apple TV, so a service with only a web page opens nothing.
      // A song with a time plays from it, as YouTube's chapters (Sasha, 2026-11-29).
      if track.id.hasPrefix(MediaItemTVSections.ID.songPrefix) {
        guard let index = Int(track.id.dropFirst(MediaItemTVSections.ID.songPrefix.count)),
              let song = SetlistTrack.tracks(of: model.mediaItem).first(where: { $0.id == index })
        else { break }
        song.play(in: model.mediaItem) { mediaNavigation?(model.linkProvider.player(for: $0)) }
        break
      }
      if track.id == MediaItemTVSections.ID.kinoPubWatch, let id = model.kinoPubCatalogID {
        if authState.userState == .authorized {
          mediaNavigation?(Route.detailsById(id))
        } else {
          SourceConnection.shared.connectKinoPub()
        }
        break
      }
      guard track.id.hasPrefix(MediaItemTVSections.ID.watchPrefix) else { break }
      let id = String(track.id.dropFirst(MediaItemTVSections.ID.watchPrefix.count))
      // soap4.me's film plays in our player, on a device allowed to (Sasha, 2026-11-30).
      if let offer = model.watchOffers?.first(where: { $0.provider.id == id }), model.playsSoap4meInApp(offer) {
        Task { @MainActor in
          if let video = await model.soap4mePlayMovie() {
            mediaNavigation?(model.linkProvider.trailerPlayer(for: video))
          }
        }
        break
      }
      if let link = model.watchOffers?.first(where: { $0.provider.id == id })?.tvos {
        UIApplication.shared.open(link)
      }
    }
  }

  private func openRatingsAndReviews(_ tab: RatingsTab) {
    mediaNavigation?(model.linkProvider.ratingsAndReviews(
      RatingsAndReviews(item: model.mediaItem, metadata: model.externalMetadata,
                        likeCount: model.likeCount, dislikeCount: model.dislikeCount, tab: tab)))
  }

  // MARK: - Popup

  private var popupBinding: Binding<Bool> {
    Binding(get: { popup != nil }, set: { if !$0 { popup = nil } })
  }

  private var popupTitle: Text {
    switch popup {
    case .fact:
      return Text("MediaItem_FactsTitle")
    case .spec(let id):
      return Text(specTitle(id))
    case nil:
      return Text("")
    }
  }

  @ViewBuilder
  private var popupContent: some View {
    switch popup {
    case .fact(let text):
      Text(text)
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(Color.Piratic.text)
        .multilineTextAlignment(.leading)
    case .spec(let id):
      if let spec = fullSpec(id) {
        SpecPopupBody(spec: spec)
      }
    case nil:
      EmptyView()
    }
  }

  /// A card with everything in it — every language, every name, not the ones that fit.
  private func fullSpec(_ id: String) -> TVPageInfoCard.Spec? {
    var full = input
    full.showsEveryLanguage = true
    for section in MediaItemTVSections.specifications(full) + MediaItemTVSections.creditsAsText(full) {
      for group in section.groups {
        for case .info(.spec(let spec)) in group.items where spec.id == id { return spec }
      }
    }
    return nil
  }

  private func specTitle(_ id: String) -> String {
    fullSpec(id)?.title ?? ""
  }
}

// MARK: - Popup bodies

/// A specification column as a list, nothing folded.
private struct SpecPopupBody: View {
  let spec: TVPageInfoCard.Spec

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(spec.rows, id: \.id) { row in
        HStack(spacing: 12) {
          switch row.leading {
          case .symbol(let name)?: Image(systemName: name).foregroundStyle(.secondary)
          case nil: EmptyView()
          }
          Text(row.text)
            .font(font(for: row.style))
            .foregroundStyle(row.style == .caption || row.style == .detail ? Color.secondary : Color.Piratic.text)
            // Words wrap in full; nothing is cut.
            .fixedSize(horizontal: false, vertical: true)
          if let secondary = row.secondary {
            Text(secondary).font(.caption).foregroundStyle(.secondary)
          }
          ForEach(row.badges, id: \.self) { badge in
            Text(badge)
              .font(.caption2.weight(.bold))
              .padding(.horizontal, 6)
              .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.Piratic.text, lineWidth: 1.5))
          }
        }
        .padding(.top, row.style == .language || row.style == .caption ? 8 : 0)
      }
    }
  }

  private func font(for style: TVPageInfoCard.Spec.Row.Style) -> Font {
    switch style {
    case .caption, .detail: return .caption
    case .language: return .body.weight(.medium)
    default: return .body
    }
  }
}

// MARK: - Gallery

/// The title's stills, one to a page: Left and Right turn it (a swipe on the remote's
/// surface is the same move), Menu closes it. Paged by hand rather than by a page-style
/// `TabView` — that pages on swipes only, and a D-pad press went nowhere.
private struct StillsGallery: View {
  let stills: [StillImage]
  @State private var page = 0

  var body: some View {
    ZStack(alignment: .bottom) {
      Color.black.ignoresSafeArea()
      if stills.indices.contains(page) {
        CachedRemoteImage(url: stills[page].url, contentMode: .fit,
                          placeholder: { ProgressView() },
                          failure: {
                            Image(systemName: "photo.badge.exclamationmark")
                              .font(.largeTitle)
                              .foregroundStyle(.secondary)
                          })
          .id(page)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(60)
          .transition(.opacity)
      }
      Text("\(page + 1) / \(stills.count)")
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.bottom, 24)
    }
    .animation(.easeOut(duration: 0.2), value: page)
    // Nothing here is a control; a focusable surface is what receives the remote's moves.
    .focusable()
    .onMoveCommand { direction in
      switch direction {
      case .left: page = max(page - 1, 0)
      case .right: page = min(page + 1, max(stills.count - 1, 0))
      default: break
      }
    }
  }
}
#endif
