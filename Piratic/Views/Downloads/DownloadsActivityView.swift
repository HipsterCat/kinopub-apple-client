//
//  DownloadsActivityView.swift
//  Piratic
//
//  The Mac's view of downloads in flight, as the Apple TV app on the Mac has it
//  (Sasha, 2026-11-16): Window › Activity (⌥⌘L) — a «Downloads» list with a ring and a
//  pause button per row, Simultaneous Downloads and Pause Downloads at the foot — and the
//  download button at the top of the sidebar, which shows the same list in a popover.
//  macOS has no Dynamic Island or ongoing notification for this; these are its places.
//

#if os(macOS)
import SwiftUI
import PiraticUI

enum ActivityWindow {
  static let id = "activity"
}

/// Window › Activity.
struct DownloadsActivityView: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    VStack(spacing: 0) {
      if center.activities.isEmpty {
        Text("There’s no activity to display")
          .font(.title3)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        DownloadsActivityList(center: center)
      }
      Divider()
      DownloadsActivityFooter(center: center)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
    .frame(minWidth: 360, minHeight: 300)
  }
}

/// The «Downloads» section of rows — the window's body and the sidebar popover's.
/// Rows go as a Mac list's do (Sasha 2026-12-10, «кнопку убрать все и или свайп… выбор
/// по шифту»): a trackpad swipe, or ⇧/⌘-click to select and Delete or the context menu;
/// «Отменить все» in the header, as Safari's Downloads has Clear at its top.
struct DownloadsActivityList: View {
  @ObservedObject var center: DownloadsCenter
  /// The popover's header opens the Downloads page; nil in the Activity window.
  var openPage: (() -> Void)?
  @State private var selection = Set<String>()
  @State private var confirmsCancelAll = false

  var body: some View {
    List(selection: $selection) {
      Section {
        ForEach(center.activities) { activity in
          DownloadActivityRow(activity: activity, center: center)
            .tag(activity.id)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
              Button(role: .destructive) { center.cancel(activity) } label: {
                Label("Cancel Download", systemImage: "xmark")
              }
            }
        }
      } header: {
        header
      } footer: {
        DownloadsHeldBackNote(center: center)
      }
    }
    .listStyle(.inset)
    .contextMenu(forSelectionType: String.self) { ids in
      let picked = center.activities.filter { ids.contains($0.id) }
      if picked.count == 1, let activity = picked.first {
        DownloadActivityMenuItems(activity: activity, center: center)
      } else if !picked.isEmpty {
        Button(role: .destructive) { cancel(picked) } label: {
          Label("Downloads_CancelSelected".localized, systemImage: "xmark")
        }
        .systemDestructiveTint()
      }
    }
    .onDeleteCommand {
      cancel(center.activities.filter { selection.contains($0.id) })
    }
    .onChange(of: center.activities.map(\.id)) { _, ids in
      let live = Set(ids)
      if !selection.isSubset(of: live) { selection.formIntersection(live) }
    }
    .confirmationDialog("Downloads_CancelAllTitle".localized,
                        isPresented: $confirmsCancelAll, titleVisibility: .visible) {
      Button("Downloads_CancelAll".localized, role: .destructive) { cancel(center.activities) }
      Button("Cancel".localized, role: .cancel) {}
    } message: {
      Text("Downloads_CancelAllMessage".localized)
    }
  }

  private var header: some View {
    HStack {
      if let openPage {
        Button(action: openPage) {
          HStack(spacing: 3) {
            Text("Downloads")
            Image(systemName: "chevron.forward")
              .imageScale(.small)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("Downloads_OpenPage".localized))
      } else {
        Text("Downloads")
      }
      Spacer()
      if !center.activities.isEmpty {
        Button("Downloads_CancelAll".localized) { confirmsCancelAll = true }
          .buttonStyle(.borderless)
      }
    }
  }

  private func cancel(_ activities: [DownloadActivity]) {
    for activity in activities { center.cancel(activity) }
    selection.subtract(activities.map(\.id))
  }
}

/// Simultaneous Downloads and Pause / Resume Downloads, as the TV app's window ends.
struct DownloadsActivityFooter: View {
  @ObservedObject var center: DownloadsCenter

  var body: some View {
    HStack {
      // One word: the long label wrapped onto two lines in the popover (Sasha 2026-12-10).
      Toggle("Downloads_Simultaneous".localized, isOn: $center.simultaneous)
        .toggleStyle(.checkbox)
      Spacer()
      if center.isAnyActive || !center.hasActivity {
        Button("Pause Downloads") { center.pauseAll() }
          .disabled(!center.isAnyActive)
      } else {
        Button("Resume Downloads") { center.resumeAll() }
      }
    }
  }
}

/// The sidebar's toolbar item: the button while anything is downloading, nothing else.
struct MacSidebarDownloadsItem: View {
  @ObservedObject var center: DownloadsCenter
  /// Shows the Downloads page (the sidebar's «Загружено»).
  var openPage: () -> Void

  var body: some View {
    if center.hasActivity {
      SidebarDownloadsButton(center: center, openPage: openPage)
    }
  }
}

/// The arrow at the top of the sidebar, beside the window's buttons, as in the TV app:
/// there while something downloads, its ring filling; a click shows what is downloading.
struct SidebarDownloadsButton: View {
  @ObservedObject var center: DownloadsCenter
  var openPage: () -> Void
  @State private var showsPopover = false

  var body: some View {
    Button {
      showsPopover.toggle()
    } label: {
      ZStack {
        CircularProgressRing(progress: center.overallProgress, lineWidth: 1.6,
                             color: .accentColor, track: .secondary.opacity(0.45))
        Image(systemName: "arrow.down")
          .font(.system(size: 9, weight: .bold))
      }
      .frame(width: 18, height: 18)
    }
    .help("Downloads")
    .accessibilityLabel(Text("Downloads"))
    .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
      VStack(spacing: 0) {
        DownloadsActivityList(center: center) {
          showsPopover = false
          openPage()
        }
        Divider()
        DownloadsActivityFooter(center: center)
          .padding(.horizontal, 12)
          .padding(.vertical, 10)
      }
      .frame(width: 360, height: 320)
      // Watched since the last look: gone before the list shows them.
      .onAppear { DownloadsCleanup.cancelWatchedUnfinished(center: center) }
    }
  }
}

#endif
