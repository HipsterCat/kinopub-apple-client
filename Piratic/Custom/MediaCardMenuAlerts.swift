//
//  MediaCardMenuAlerts.swift
//  Piratic
//

import SwiftUI
import PiraticUI

extension View {
  /// Presents the New Folder alert driven by `MediaCardMenuCoordinator`, and the HUD
  /// its bookmark toggles show (the same one the detail page's Bookmark menu shows).
  /// Also hosts the Change Images sheet a card's menu opens.
  func mediaCardNewFolderAlert(_ menu: MediaCardMenuCoordinator) -> some View {
    hudToast(Binding(get: { menu.hudToast }, set: { menu.hudToast = $0 }))
    .bookmarkAddedBanner(Binding(get: { menu.bookmarkBanner }, set: { menu.bookmarkBanner = $0 })) {
      menu.report($0)
    }
    .sheet(item: Binding(get: { menu.imagePickerTarget }, set: { menu.imagePickerTarget = $0 })) { target in
      TitleImagePickerSheet(target: target,
                            images: AppContext.shared.metadataService.images,
                            onSaved: {},
                            initialKind: target.initialKind)
    }
    .alert("New Folder", isPresented: Binding(
      get: { menu.newFolderItemID != nil },
      set: { if !$0 { menu.cancelNewFolder() } }
    )) {
      TextField("Folder name", text: Binding(
        get: { menu.newFolderName },
        set: { menu.newFolderName = $0 }
      ))
      Button("Create") { menu.confirmNewFolder() }
      Button("Cancel", role: .cancel) { menu.cancelNewFolder() }
    }
  }
}

extension View {
  /// The sidebar's «New Folder» (Mail's button in a section header): the same alert the
  /// card menus show, without a title to add.
  func newBookmarkFolderPrompt(isPresented: Binding<Bool>,
                               name: Binding<String>,
                               create: @escaping (String) -> Void) -> some View {
    alert("New Folder", isPresented: isPresented) {
      TextField("Folder name", text: name)
      Button("Create") { create(name.wrappedValue) }
      Button("Cancel", role: .cancel) {}
    }
  }
}
