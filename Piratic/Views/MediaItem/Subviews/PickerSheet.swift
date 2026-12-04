//
//  PickerSheet.swift
//  Piratic
//
//  The title page's list sheet, one control for every "pick one of these" it asks:
//  Choose a Version, and Download's seasons → episodes (Sasha, 2026-12-03: «надо
//  переиспользовать тот же контрол, где версии на выбор предлагались, однако в виде
//  пейджа, как у Эпл»). A row is a picture, an optional eyebrow, a title, a subtitle and
//  a trailing control; a page is a system list in a navigation stack with the sheet's
//  close button, so a second page is a push with the system Back.
//
//  iOS / iPadOS / macOS. tvOS keeps its own compact version sheet.
//

import SwiftUI
import PiraticUI

#if !os(tvOS)

/// The picture beside a row: an episode's or a version's still, or a season's poster.
enum PickerSheetThumb {
  case still
  case poster

  /// The height both shapes share, so poster rows and still rows line up.
  static let height: CGFloat = 54

  var size: CGSize {
    switch self {
    case .still: CGSize(width: Self.height * 16 / 9, height: Self.height)
    case .poster: CGSize(width: Self.height * 2 / 3, height: Self.height)
    }
  }

  var cornerRadius: CGFloat {
    switch self {
    case .still: 10
    case .poster: 6
    }
  }
}

/// One row of a picker sheet. `trailing` is the row's own control (a download button,
/// a chevron is the list's when the row is a `NavigationLink`).
struct PickerSheetRow<Trailing: View>: View {
  let thumbURL: URL?
  var thumb: PickerSheetThumb = .still
  /// Small caps above the title, as the TV app's «СЕРИЯ 1».
  var eyebrow: String? = nil
  let title: String
  var subtitle: String? = nil
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      CachedRemoteImage(
        url: thumbURL,
        size: thumb.size,
        contentMode: .fill,
        placeholder: { Color.secondary.opacity(0.2) },
        failure: { Color.secondary.opacity(0.2) }
      )
      .frame(width: thumb.size.width, height: thumb.size.height)
      .clipShape(RoundedRectangle(cornerRadius: thumb.cornerRadius, style: .continuous))
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        if let eyebrow {
          Text(eyebrow)
            .font(.caption)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Text(title)
          .font(.body)
          .foregroundStyle(.primary)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
        if let subtitle {
          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      trailing()
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
  }
}

extension PickerSheetRow where Trailing == EmptyView {
  init(thumbURL: URL?, thumb: PickerSheetThumb = .still, eyebrow: String? = nil,
       title: String, subtitle: String? = nil) {
    self.init(thumbURL: thumbURL, thumb: thumb, eyebrow: eyebrow, title: title,
              subtitle: subtitle, trailing: { EmptyView() })
  }
}

extension View {
  /// A picker sheet page's chrome: its title in the bar and the sheet's close button, on
  /// the root and on every pushed page alike (the TV app keeps the cross on the episodes
  /// page beside Back).
  func pickerSheetPage(_ title: String, close: @escaping () -> Void) -> some View {
    modifier(PickerSheetPageChrome(title: title, close: close))
  }
}

private struct PickerSheetPageChrome: ViewModifier {
  let title: String
  let close: () -> Void

  func body(content: Content) -> some View {
    content
      .navigationTitle(Text(verbatim: title))
#if os(iOS) || os(visionOS)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(role: .close, action: close)
        }
      }
#else
      // A Mac sheet draws no `.cancellationAction` toolbar item (macOS 27.2, see
      // `sheetCloseAndSave`): the dialog's own push button in a bar at the bottom.
      .safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(spacing: 0) {
          Divider()
          HStack {
            Spacer()
            Button(action: close) { SheetCloseLabel() }
              .keyboardShortcut(.cancelAction)
          }
          .controlSize(.large)
          .padding(16)
        }
        .background(.bar)
      }
#endif
  }
}

#endif
