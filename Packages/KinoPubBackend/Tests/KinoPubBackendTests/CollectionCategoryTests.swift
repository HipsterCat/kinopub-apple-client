//
//  CollectionCategoryTests.swift
//

import XCTest
@testable import KinoPubBackend

final class CollectionCategoryTests: XCTestCase {

  func testCatalogLoadsEveryCategoryInKpappOrder() {
    let catalog = CollectionCategory.catalog
    XCTAssertEqual(catalog.count, 38)
    XCTAssertEqual(catalog.first?.title, "Антологии")
    XCTAssertEqual(catalog.last?.title, "Другие")
    XCTAssertEqual(catalog.reduce(0) { $0 + $1.collections.count }, 531)
  }

  func testLooksUpACollectionsCategory() {
    XCTAssertEqual(CollectionCategory.containing(collectionID: 33)?.title, "Комиксы")
    // Its anchor is malformed in kpapp's page; the title was recovered by hand.
    XCTAssertEqual(CollectionCategory.containing(collectionID: 231)?.title, "Суб-жанры")
    XCTAssertNil(CollectionCategory.containing(collectionID: 999_999))
  }

  func testDisplayTitlePrefersSashasNamesThenTypesets() {
    // The worker's copy carries kino.pub's raw names; the snapshot's win.
    XCTAssertEqual(CollectionCategory.displayTitle(forCollectionID: 182, serverTitle: "Фильмы - головоломки"),
                   "Фильмы-головоломки")
    XCTAssertEqual(CollectionCategory.displayTitle(forCollectionID: 310, serverTitle: "В озвучке Goblina"),
                   "Гоблин, Дмитрий Пучков")
    XCTAssertEqual(CollectionCategory.displayTitle(forCollectionID: 999_999, serverTitle: "Фильмы - о будущем "),
                   "Фильмы — о будущем")
  }
}
