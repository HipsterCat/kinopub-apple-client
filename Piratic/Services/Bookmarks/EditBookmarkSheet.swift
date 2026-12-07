//
//  EditBookmarkSheet.swift
//  Piratic
//
//  «Изменить закладку» — Safari's Edit Bookmark sheet, opened from the chevron of the
//  «Добавлено в Закладки ⌄» banner (Sasha, 2026-12-07, with Safari iOS screenshots):
//  the trash leading, the ✓ trailing, the title's card, «Папки» with the folder it is in
//  checked and «Показать все места…», which opens «Новая папка» and every folder.
//  One location, as in Safari: ✓ leaves the title in the checked folder alone.
//

#if !os(tvOS)
import SwiftUI
import KinoPubBackend
import PiraticUI

struct EditBookmarkSheet: View {
  let banner: BookmarkAddedBanner
  let onBanner: @MainActor (BookmarkAddedBanner) -> Void
  let onError: @MainActor (Error) -> Void

  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var folders = BookmarkFoldersStore.shared
  @State private var selected: Int
  @State private var showsAll = false
  @State private var newFolderPrompt = false
  @State private var newFolderName = ""
  @State private var isCreating = false

  init(banner: BookmarkAddedBanner,
       onBanner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
       onError: @escaping @MainActor (Error) -> Void) {
    self.banner = banner
    self.onBanner = onBanner
    self.onError = onError
    _selected = State(initialValue: banner.folderID)
  }

  var body: some View {
#if os(macOS)
    form
      .scrollBounceBehavior(.basedOnSize)
      .scrollEdgeEffectStyle(.soft, for: .top)
      .safeAreaBar(edge: .top) { macHeader }
      .frame(width: 420)
      .frame(minHeight: 340, idealHeight: showsAll ? 560 : 340)
      .onExitCommand { dismiss() }
      .folderPrompt(isPresented: $newFolderPrompt, name: $newFolderName, create: createFolder)
#else
    NavigationStack {
      form
        .navigationTitle(Text("Edit Bookmark"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(role: .destructive, action: remove) {
              Label("Remove from Bookmarks", systemImage: "trash")
            }
            .tint(.red)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(role: .confirm, action: apply)
          }
        }
    }
    .presentationDetents(showsAll ? [.large] : [.medium, .large])
    .folderPrompt(isPresented: $newFolderPrompt, name: $newFolderName, create: createFolder)
#endif
  }

  // MARK: - Form

  private var form: some View {
    Form {
      if let subject {
        Section { card(subject) }
      }
      if showsAll {
        newFolderSection
        Section {
          ForEach(orderedFolders, id: \.id) { folderRow($0) }
        } header: {
          Text("All Folders")
        } footer: {
#if os(macOS)
          HStack {
            Spacer()
            newFolderButton
          }
#endif
        }
      } else {
        Section {
          ForEach(checkedFolders) { folderRow($0) }
#if !os(macOS)
          if canPick {
            showAllButton
              .frame(maxWidth: .infinity)
          }
#endif
        } header: {
          Text("Folders")
        } footer: {
#if os(macOS)
          // On the Mac a button stands under its group, trailing, never in its box.
          if canPick {
            HStack {
              Spacer()
              showAllButton
            }
          }
#endif
        }
      }
    }
    .formStyle(.grouped)
    .animation(.default, value: showsAll)
  }

  @ViewBuilder
  private var newFolderSection: some View {
#if os(macOS)
    EmptyView()
#else
    Section {
      newFolderButton
    }
#endif
  }

  private var showAllButton: some View {
    Button("Show All Locations…") { showsAll = true }
  }

  private var newFolderButton: some View {
    Button {
      newFolderName = ""
      newFolderPrompt = true
    } label: {
      if isCreating {
        ProgressView().controlSize(.small)
      } else {
        Label("New Folder", systemImage: "folder.badge.plus")
      }
    }
    .disabled(isCreating)
  }

  private func card(_ subject: BookmarkSubject) -> some View {
    HStack(spacing: 14) {
      Group {
        if let url = subject.posterURL.flatMap(URL.init(string:)) {
          FallbackRemoteImage(urls: [url], contentMode: .fill, size: Self.posterSize)
        } else {
          Image(systemName: "film")
            .font(.title2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary)
        }
      }
      .frame(width: Self.posterSize.width, height: Self.posterSize.height)
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: subject.title)
          .font(.headline)
          .lineLimit(2)
        if let year = subject.year {
          Text(verbatim: String(year))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
  }

  private func folderRow(_ folder: Folder) -> some View {
    Button {
      selected = folder.id
    } label: {
      HStack(spacing: 12) {
        Image(systemName: folder.symbol)
          .font(.body.weight(.medium))
          .foregroundStyle(.tint)
          .frame(width: 28, height: 28)
          .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        Text(verbatim: folder.title)
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 0)
        if folder.id == selected {
          Image(systemName: "checkmark")
            .font(.body.weight(.semibold))
            .foregroundStyle(.tint)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(folder.id == selected ? .isSelected : [])
  }

#if os(macOS)
  /// The Info sheet's header: the trash on the xmark's glass circle leading, the title
  /// centred, the accent ✓ trailing. «Новая папка» stands under the folder list.
  private var macHeader: some View {
    HStack {
      Button(action: remove) {
        Label("Remove from Bookmarks", systemImage: "trash")
          .labelStyle(.iconOnly)
          .font(.title3.weight(.medium))
          .foregroundStyle(.red)
          .padding(9)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: Circle())
      .help(Text("Remove from Bookmarks"))
      Spacer(minLength: 0)
      Button(action: apply) {
        Label("Done", systemImage: "checkmark")
          .labelStyle(.iconOnly)
          .font(.title3.weight(.semibold))
          .foregroundStyle(.white)
          .padding(9)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .piraticGlass(in: Circle(), tint: .accentColor, interactive: true)
      .keyboardShortcut(.defaultAction)
      .help(Text("Done"))
    }
    .overlay {
      Text("Edit Bookmark")
        .font(.headline)
        .lineLimit(1)
        .padding(.horizontal, 96)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
  }
#endif

  // MARK: - Folders

  /// A row of the list: kino.pub's folders, or the device's own «Закладки».
  struct Folder: Identifiable {
    let id: Int
    let title: String
    let symbol: String
  }

  private static let posterSize = CGSize(width: 44, height: 66)

  private var subject: BookmarkSubject? {
    banner.subject ?? LocalBookmarkStore.shared.records[banner.itemID].map(BookmarkSubject.init(local:))
  }

  /// A TMDB title lives only in the device's list: nothing to move it to.
  private var canPick: Bool { !banner.isLocal }

  /// «Закладки» first, as Safari keeps its Bookmarks on top; the rest newest first.
  private var orderedFolders: [Folder] {
    if banner.isLocal {
      return [Folder(id: LocalBookmarkStore.folderID, title: BookmarkQuickAdd.defaultFolderTitle, symbol: "book")]
    }
    let all = folders.folders.recentlyUpdatedFirst()
    let main = BookmarkQuickAdd.defaultFolder(in: all)
    let rest = all.filter { $0.id != main?.id }
    return (main.map { [$0] } ?? []).map { Folder(id: $0.id, title: $0.title, symbol: "book") }
      + rest.map { Folder(id: $0.id, title: $0.title, symbol: "folder") }
  }

  /// The collapsed list: just the checked folder.
  private var checkedFolders: [Folder] {
    let rows = orderedFolders.filter { $0.id == selected }
    return rows.isEmpty
      ? [Folder(id: banner.folderID, title: banner.folderTitle, symbol: "book")]
      : rows
  }

  // MARK: - Actions

  private func apply() {
    defer { dismiss() }
    guard !banner.isLocal,
          let folder = folders.folders.first(where: { $0.id == selected }) else { return }
    BookmarkQuickAdd.relocate(itemID: banner.itemID, to: folder, banner: onBanner, onError: onError)
  }

  private func remove() {
    defer { dismiss() }
    if banner.isLocal {
      LocalBookmarkStore.shared.remove(banner.itemID)
      onBanner(BookmarkQuickAdd.removedBanner(itemID: banner.itemID, from: [LocalBookmarkStore.folderID]))
      return
    }
    guard !BookmarkQuickAdd.isMoving(banner.itemID) else { return }
    let current = BookmarkMembershipStore.shared.folderIDs(for: banner.itemID)
    BookmarkQuickAdd.removeAll(itemID: banner.itemID, from: current, update: { _ in }, onError: onError)
    onBanner(BookmarkQuickAdd.removedBanner(itemID: banner.itemID, from: current))
  }

  /// Safari's New Folder: made at once and checked; the title moves there on ✓.
  private func createFolder() {
    let title = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    newFolderName = ""
    guard !title.isEmpty else { return }
    isCreating = true
    Task {
      defer { isCreating = false }
      do {
        let services = BookmarkQuickAdd.Services.app
        let id = try await services.actions.createBookmarkFolder(title: title)
        _ = await BookmarkFoldersStore.shared.reload(using: services.content)
        selected = id
        showsAll = true
      } catch {
        onError(error)
      }
    }
  }
}

private extension View {
  func folderPrompt(isPresented: Binding<Bool>, name: Binding<String>,
                    create: @escaping () -> Void) -> some View {
    alert("New Folder", isPresented: isPresented) {
      TextField("Folder name", text: name)
      Button("Create", action: create)
      Button("Cancel", role: .cancel) {}
    }
  }
}
#endif
