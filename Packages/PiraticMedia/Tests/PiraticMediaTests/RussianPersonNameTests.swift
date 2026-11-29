//
//  RussianPersonNameTests.swift
//
//  Names as kino.pub prints them, in the cases the title page's person shelves use:
//  «Ещё от Кевина Брайта», «Ещё с Александром Незлобиным». Nil means the shelf keeps a
//  wording that needs no case, which is the right answer whenever a guess could be wrong.
//

import XCTest
@testable import PiraticMedia

final class RussianPersonNameTests: XCTestCase {

  private func gen(_ name: String) -> String? { RussianPersonName.inflect(name, to: .genitive) }
  private func ins(_ name: String) -> String? { RussianPersonName.inflect(name, to: .instrumental) }

  /// Sasha's examples (2026-11-30).
  func testSashasExamples() {
    XCTAssertEqual(gen("Майкл Че"), "Майкла Че")
    XCTAssertEqual(ins("Александр Незлобин"), "Александром Незлобиным")
    XCTAssertEqual(gen("Кевин Брайт"), "Кевина Брайта")
    XCTAssertEqual(gen("Гари Хэлворсон"), "Гари Хэлворсона")
    XCTAssertEqual(ins("Дженнифер Энистон"), "Дженнифер Энистон")
  }

  func testRussianNames() {
    XCTAssertEqual(ins("Никита Михалков"), "Никитой Михалковым")
    XCTAssertEqual(gen("Фёдор Бондарчук"), "Фёдора Бондарчука")
    XCTAssertEqual(ins("Светлана Ходченкова"), "Светланой Ходченковой")
    XCTAssertEqual(gen("Данила Козловский"), "Данилы Козловского")
    XCTAssertEqual(ins("Илья Найшуллер"), "Ильёй Найшуллером")
    XCTAssertEqual(ins("Лев Толстой"), "Львом Толстым")
    XCTAssertEqual(gen("Пётр Фёдоров"), "Петра Фёдорова")
    XCTAssertEqual(ins("Павел Деревянко"), "Павлом Деревянко")
    XCTAssertEqual(ins("Любовь Аксёнова"), "Любовью Аксёновой")
    XCTAssertEqual(gen("Юлия Снигирь"), "Юлии Снигирь")
    XCTAssertEqual(ins("Чулпан Хаматова"), "Чулпан Хаматовой")
    XCTAssertEqual(gen("Гоша Куценко"), "Гоши Куценко")
    XCTAssertEqual(gen("Резо Гигинеишвили"), "Резо Гигинеишвили")
  }

  /// A woman's consonant surname does not decline; a man's does.
  func testForeignNamesFollowGender() {
    XCTAssertEqual(ins("Том Холланд"), "Томом Холландом")
    XCTAssertEqual(ins("Скарлетт Йоханссон"), "Скарлетт Йоханссон")
    XCTAssertEqual(gen("Мэрил Стрип"), "Мэрил Стрип")
    XCTAssertEqual(gen("Шарлиз Терон"), "Шарлиз Терон")
    XCTAssertEqual(ins("Эмма Стоун"), "Эммой Стоун")
    XCTAssertEqual(gen("Кейт Мара"), "Кейт Мары")
    XCTAssertEqual(gen("Фрэнк Синатра"), "Фрэнка Синатры")
    XCTAssertEqual(gen("Элайджа Вуд"), "Элайджи Вуда")
    XCTAssertEqual(gen("Никола Тесла"), "Николы Теслы")
    XCTAssertEqual(ins("Джим Керри"), "Джимом Керри")
    XCTAssertEqual(gen("Квентин Тарантино"), "Квентина Тарантино")
    XCTAssertEqual(ins("Бенедикт Камбербэтч"), "Бенедиктом Камбербэтчем")
  }

  func testCompoundNames() {
    XCTAssertEqual(gen("Луис Си Кей"), "Луиса Си Кея")
    XCTAssertEqual(ins("Сэмюэл Л. Джексон"), "Сэмюэлом Л. Джексоном")
    XCTAssertEqual(gen("Жан-Клод Ван Дамм"), "Жан-Клода Ван Дамма")
    XCTAssertEqual(gen("Пол Томас Андерсон"), "Пола Томаса Андерсона")
    XCTAssertEqual(ins("Хелена Бонем Картер"), "Хеленой Бонем Картер")
    XCTAssertEqual(gen("Роберт Дауни мл."), "Роберта Дауни мл.")
    XCTAssertEqual(gen("Кэтрин Зета-Джонс"), "Кэтрин Зеты-Джонс")
    XCTAssertEqual(gen("Мэтт ЛеБлан"), "Мэтта ЛеБлана")
  }

  /// Either gender reads the same: no gender needed.
  func testIndeclinableNeedsNoGender() {
    XCTAssertEqual(gen("Леонардо ДиКаприо"), "Леонардо ДиКаприо")
    XCTAssertEqual(ins("Хаяо Миядзаки"), "Хаяо Миядзаки")
  }

  /// Unknown gender with a surname that would change, a band, a single word, Latin letters:
  /// nil, never a guess.
  func testUnsureIsNil() {
    XCTAssertNil(ins("Мишель Уильямс"))
    XCTAssertNil(ins("Мишель Йео"), "Мишеля / Мишели — the first name itself depends on gender")
    XCTAssertNil(ins("Тейлор Свифт"))
    XCTAssertNil(ins("Кэри Маллиган"))
    XCTAssertNil(ins("Робин Райт"))
    XCTAssertNil(gen("Руки Вверх"))
    XCTAssertNil(gen("Сектор Газа"))
    XCTAssertNil(gen("Мадонна"))
    XCTAssertNil(gen("Louis C.K."))
    XCTAssertNil(gen(""))
  }
}
