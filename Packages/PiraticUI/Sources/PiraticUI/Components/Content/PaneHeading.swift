//
//  PaneHeading.swift
//  PiraticUI
//
//  The heading of a page that is a column beside a list of its own (Genres, a title's
//  Cast & Crew on the Mac and iPad), as Music's Artists has it: the name in large bold
//  type on the content's margin, the page's own buttons at its trailing end, a hairline
//  under both (Sasha, 2026-12-01: «обрати внимание … разделение полоски сверху»).
//

import SwiftUI

public struct PaneHeading<Accessory: View>: View {
  private let title: Text
  private let accessory: Accessory

  /// The grid's margin under it, so the heading and its line start on the first column.
  @Environment(\.shelfGridInset) private var inset

  public init(_ title: Text, @ViewBuilder accessory: () -> Accessory) {
    self.title = title
    self.accessory = accessory()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 12) {
        title
          .font(.largeTitle.bold())
          .foregroundStyle(.primary)
          .lineLimit(2)
          .accessibilityAddTraits(.isHeader)
          .frame(maxWidth: .infinity, alignment: .leading)
        accessory
      }
      Divider()
    }
    .padding(.horizontal, inset)
    .padding(.top, 12)
    .padding(.bottom, 16)
  }
}

public extension PaneHeading where Accessory == EmptyView {
  init(_ title: Text) {
    self.init(title) { EmptyView() }
  }
}

#Preview("Pane heading") {
  VStack(alignment: .leading, spacing: 0) {
    PaneHeading(Text(verbatim: "Боевик"))
    PaneHeading(Text(verbatim: "Ханна Уоддингем")) {
      Button {} label: { Image(systemName: "ellipsis") }
        .buttonBorderShape(.circle)
        .buttonStyle(.bordered)
    }
  }
  .frame(width: 700)
}
