#if os(tvOS)
//
//  TVUIKitCardText.swift
//  PiraticUI
//
//  The single line under a tvOS tile.
//
//  **One label** (user decision, 2026-08-11, reverting the two-line attempt of the day
//  before): `configuration.secondaryText` did not render on screen, so the second line
//  bought nothing and cost a wider tile. Treat the tile as having one line and pack what
//  matters into it. Everything else — year, country, genre — waits for a real decision
//  about where card metadata lives, not for another subtitle experiment.
//
//  No dates down here either: an announced episode says so in its top-corner badge, and
//  repeating it under the artwork is the same fact twice.
//

import Foundation
import PiraticMedia

public enum TVUIKitCardText {

  /// Continue Watching and history: which episode, then which episode it *is*.
  /// `S2 E4 ∙ Episode Name`, and just the title when there is no episode context.
  ///
  /// `artworkShowsTitle`: the tile's picture is a cover with the name lettered on it
  /// (the worker served it in `ru` / `en`), so the « ∙ Title» half would say it twice —
  /// «8: Раздели фантазию», not «8: Раздели фантазию ∙ Бегущий по лезвию 2099» (Sasha,
  /// 2026-12-01). A caption that is only the title (a film, a concert) keeps it: there
  /// is nothing else to say under the tile.
  public static func caption(for card: MediaCard, artworkShowsTitle: Bool = false) -> String? {
    let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let overlay = card.overlayLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
          !overlay.isEmpty else {
      return title.isEmpty ? nil : title
    }
    return title.isEmpty || artworkShowsTitle ? overlay : "\(overlay) ∙ \(title)"
  }
}
#endif
