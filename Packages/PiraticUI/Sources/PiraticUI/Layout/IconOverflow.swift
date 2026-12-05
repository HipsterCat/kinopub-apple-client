import Foundation

/// How many icons of a row to draw before folding the rest into a «+N» label.
///
/// «+1» is never worth it: the label is as wide as the one icon it hides, so a row one over
/// the limit draws every icon, and only N ≥ 2 folds.
public enum IconOverflow {
  /// The icons to draw out of `total`, given room for `limit` icons plus a «+N» label.
  public static func shownCount(total: Int, limit: Int) -> Int {
    total <= limit + 1 ? total : limit
  }
}
