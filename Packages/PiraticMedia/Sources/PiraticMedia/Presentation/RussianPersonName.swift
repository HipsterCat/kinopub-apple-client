import Foundation

/// A Russian grammatical case a person's name can be put in.
public enum RussianCase: Int, Sendable, CaseIterable {
  /// «Ещё от Кевина Брайта», «При участии Майкла Че».
  case genitive = 0
  case dative = 1
  case accusative = 2
  /// «Ещё с Александром Незлобиным».
  case instrumental = 3
  case prepositional = 4
}

/// Declines a full name as kino.pub prints it («Дженнифер Энистон», «Сэмюэл Л. Джексон»,
/// «Жан-Клод Ван Дамм») — or says it cannot, and the caller keeps a wording that needs no case.
///
/// **Rules:** the [petrovich](https://github.com/petrovich/petrovich-rules) rule set (MIT,
/// © 2013 Petrovich Developers), shipped verbatim as `petrovich-rules.json` /
/// `petrovich-gender.json`; the algorithm follows petrovich-js
/// (exceptions by whole word, then the first suffix rule of the name's gender; `first_word`
/// rules only for the first half of a hyphenated name).
///
/// **Gender is the hard part**, and a wrong guess is worse than no case at all («Ещё с Тейлор
/// Свифтом»). petrovich's own suffix guess is built for Russian names and calls Тейлор, Шарлиз
/// and Кэри men, so a first name counts only when it is *known*: our lists below, petrovich's
/// exception lists, a patronymic, or a Russian `-а`/`-я` ending. Without a first name, a Russian
/// surname suffix (`-ов`, `-ская`…) decides. Otherwise the name is declined both ways, and used
/// only when both agree (Мишель Йео is «с Мишель Йео» either way; Мишель Уильямс is not).
public enum RussianPersonName {

  /// `name` in `grammaticalCase`, or nil when it cannot be declined safely: Latin letters, a
  /// single word (a band, a stage name), a gender that matters and is unknown.
  public static func inflect(_ name: String, to grammaticalCase: RussianCase) -> String? {
    let tokens = name.split(whereSeparator: \.isWhitespace).map(String.init)
    var roles: [Part?] = []
    for token in tokens {
      if isKept(token) {
        roles.append(nil)
      } else if isCyrillicWord(token) {
        roles.append(.firstname)
      } else {
        return nil
      }
    }
    let words = roles.indices.filter { roles[$0] != nil }
    guard let first = words.first, let last = words.last, words.count >= 2 else { return nil }
    roles[last] = .lastname
    for index in words.dropFirst().dropLast() where table.genderBySuffix(.middlename, of: tokens[index].lowercased()) != nil {
      roles[index] = .middlename
    }

    let patronymicGender = words.lazy
      .filter { roles[$0] == .middlename }
      .compactMap { table.genderBySuffix(.middlename, of: tokens[$0].lowercased()) }
      .first
    let firstNameKey = tokens[first].lowercased().split(separator: "-").first.map(String.init) ?? ""
    let gender = patronymicGender
      ?? firstNameGender(firstNameKey)
      ?? table.genderBySuffix(.lastname, of: tokens[last].lowercased())

    func build(_ gender: Gender) -> String? {
      var out: [String] = []
      for (token, role) in zip(tokens, roles) {
        guard let role else { out.append(token); continue }
        guard let word = table.inflect(token, part: role, gender: gender, case: grammaticalCase) else { return nil }
        out.append(word)
      }
      return out.joined(separator: " ")
    }

    if let gender { return build(gender) }
    let male = build(.male)
    return male == build(.female) ? male : nil
  }

  // MARK: - Gender of a first name

  static func firstNameGender(_ name: String) -> Gender? {
    // Our lists are spelled with «е»; petrovich's with «ё» where it belongs («пётр», «артём»).
    let plain = name.replacingOccurrences(of: "ё", with: "е")
    if Names.either.contains(plain) { return nil }
    if Names.male.contains(plain) { return .male }
    if Names.female.contains(plain) { return .female }
    if let listed = table.firstNameExceptions[name] ?? table.firstNameExceptions[plain] { return listed }
    if table.androgynousFirstNames.contains(name) { return nil }
    if name.hasSuffix("а") || name.hasSuffix("я") { return .female }
    return nil
  }

  /// First names petrovich does not list. Russian ones, so that «Иван Ургант» does not hang on
  /// the surname, and the foreign ones that fill the catalogue — the gender of a transcribed
  /// English name cannot be read from its ending.
  enum Names {
    static let male: Set<String> = Set("""
      александр алексей анатолий андрей антон аркадий арсений артем артур богдан борис вадим \
      валентин валерий василий вениамин виктор виталий владимир владислав всеволод вячеслав \
      гарик геннадий георгий герман глеб григорий давид даниил демьян денис дмитрий евгений егор \
      ефим иван игорь иннокентий иосиф кирилл лев леонид макар максим марат марк матвей мирон михаил \
      назар николай олег остап павел петр платон прохор родион роман ростислав руслан савелий \
      святослав семен серафим сергей станислав степан тарас тимофей тимур тихон федор филипп \
      эдуард эльдар юлиан юрий ян ярослав армен ашот резо \
      аарон адам адриан алан ален алек алекс альберт альфред альфонсо алехандро арнольд бен \
      бенедикт бенисио бернар билл боб брайан брэд бред брэдли брендан брендон брюс вигго вин \
      винс винсент вуди гай гари гэри гэвин генри гильермо говард грег даррен дэррен дастин \
      дензел дерек джаред джейк джейсон джеймс джек джефф джеральд джерри джим джимми джон \
      джонни джонатан джордж джозеф джош джошуа джуд джоэл дон дональд дуэйн дуглас дэвид девид \
      дэйв дэниел дэниэл дэн дэнни зак захари итан этан йен иэн кевин кеннет кен кит кифер \
      киану киллиан кларк клинт колин коннор кристофер кристоф кристиан крис курт кайл ларри \
      лиам леон лоуренс луис луи лукас льюис майк майкл макс мартин мэл мэтт мэттью мэтью натан \
      нейтан ник николас нил норман оливер оуэн оскар патрик педро питер пит пол ральф рассел \
      ридли рон рональд руперт рэй рэйф ричард райан роб роберт родни рой рис ринго сэмюэл \
      сэмюел саймон сет сильвестр скотт стив стивен стэнли стенли стэн тайка тед теренс тим \
      тимоти тоби тобиас тодд том томас тони тревор трой уилл уиллем уильям уолтер уоррен уэс \
      уэйн фил филип финн фрэнк фред хавьер хоакин хью хьюго хит хэнк чак чарльз чарли шон шейн \
      эд эдвард эдгар эдди эдриан элайджа элтон эндрю энди энтони эрик эштон юэн квентин \
      жан жак жерар жюльен люк ксавье венсан пьер франсуа дени антонио хосе хуан карлос диего \
      марчелло роберто паоло федерико энрико ларс свен ганс клаус вернер хаяо акира такеси джеки
      """.split(whereSeparator: \.isWhitespace).map(String.init))

    static let female: Set<String> = Set("""
      любовь гузель ассоль \
      скарлетт кейт кэйт мэрил шарлиз эмбер эмили кортни сигурни холли молли салли хайди кэти \
      кейти бетти дейзи лили рози руни зои зоуи марго николь изабель изабелль рейчел кирстен \
      кристен кирстин эвелин гвинет кейтлин кэтлин ширли шэрон шерон эбигейл элизабет маргарет \
      мег мэг мэгги мерседес кармен хелен элен эллен рут джуди джули люси кэрри бриттани тиффани \
      стефани мелани эль элль марион жюльет жюльетт джульетт софи вупи опра бейонсе адель эми \
      эмми кэрол кэролайн джейн сьюзан сюзан дайан диан вивьен джоди лорен гал наоми сирша энн \
      аннет аннетт бриджит брижит летиция
      """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Both — or the transcription hides which: never decides, even where petrovich would.
    static let either: Set<String> = Set("""
      саша женя валя мишель робин ким кэмерон морган джордан тейлор джейми кейси лесли эшли дрю \
      сэм рене ники джесси фрэнки билли бобби кэри келли блейк фрэнсис джин гленн габриэль \
      даниэль эван дакота терри
      """.split(whereSeparator: \.isWhitespace).map(String.init))
  }

  // MARK: - Tokens

  /// Words a name keeps as they are: an initial («Л.»), a particle («Ван», «де»), a generation
  /// mark («мл.»).
  private static func isKept(_ token: String) -> Bool {
    if keptWords.contains(token.lowercased()) { return true }
    return token.count == 2 && token.last == "." && token.first.map(isCyrillicLetter) == true
  }

  private static let keptWords: Set<String> = [
    "ван", "фон", "де", "ди", "да", "дю", "ле", "ла", "дель", "делла", "дер", "ден", "дос",
    "ибн", "бин", "эль", "аль", "тер", "цу", "мл.", "ст.", "младший", "старший",
  ]

  private static func isCyrillicWord(_ token: String) -> Bool {
    guard let first = token.first, isCyrillicLetter(first) else { return false }
    return token.allSatisfy { $0 == "-" || isCyrillicLetter($0) }
  }

  private static func isCyrillicLetter(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { (0x0400...0x04FF).contains($0.value) }
  }

  // MARK: - petrovich

  enum Part: String { case firstname, lastname, middlename }
  enum Gender: String { case male, female }

  static let table = Table.load()

  struct Table {
    struct Rule: Decodable {
      let gender: String
      let test: [String]
      let mods: [String]
      let tags: [String]?
    }

    struct PartRules: Decodable {
      let exceptions: [Rule]
      let suffixes: [Rule]
    }

    struct Rules: Decodable {
      let firstname: PartRules
      let lastname: PartRules
      let middlename: PartRules
    }

    struct GenderFile: Decodable {
      let gender: [String: [String: [String: [String]]]]
    }

    let rules: [Part: PartRules]
    /// Suffix → gender, per part, from `petrovich-gender.json`.
    let genderSuffixes: [Part: [(suffix: String, gender: Gender)]]
    let firstNameExceptions: [String: Gender]
    let androgynousFirstNames: Set<String>
    let androgynousLastNames: Set<String>

    static func load() -> Table {
      let decoder = JSONDecoder()
      guard let rulesURL = Bundle.module.url(forResource: "petrovich-rules", withExtension: "json"),
            let genderURL = Bundle.module.url(forResource: "petrovich-gender", withExtension: "json"),
            let rules = try? decoder.decode(Rules.self, from: Data(contentsOf: rulesURL)),
            let gender = try? decoder.decode(GenderFile.self, from: Data(contentsOf: genderURL)) else {
        assertionFailure("PiraticMedia's petrovich rules are missing or malformed")
        return Table(rules: [:], genderSuffixes: [:], firstNameExceptions: [:],
                     androgynousFirstNames: [], androgynousLastNames: [])
      }
      var suffixes: [Part: [(String, Gender)]] = [:]
      for part in [Part.firstname, .lastname, .middlename] {
        let table = gender.gender[part.rawValue]?["suffixes"] ?? [:]
        var pairs: [(String, Gender)] = []
        for (key, list) in table {
          guard let value = Gender(rawValue: key) else { continue }
          pairs += list.map { ($0, value) }
        }
        // Longest suffix wins: «ова» before «ов».
        suffixes[part] = pairs.sorted { $0.0.count > $1.0.count }
      }
      let firstExceptions = gender.gender["firstname"]?["exceptions"] ?? [:]
      var exceptions: [String: Gender] = [:]
      for (key, names) in firstExceptions {
        guard let value = Gender(rawValue: key) else { continue }
        for name in names { exceptions[name] = value }
      }
      return Table(
        rules: [.firstname: rules.firstname, .lastname: rules.lastname, .middlename: rules.middlename],
        genderSuffixes: suffixes,
        firstNameExceptions: exceptions,
        androgynousFirstNames: Set(firstExceptions["androgynous"] ?? []),
        androgynousLastNames: Set(gender.gender["lastname"]?["exceptions"]?["androgynous"] ?? []))
    }

    func genderBySuffix(_ part: Part, of word: String) -> Gender? {
      if part == .lastname, androgynousLastNames.contains(word) { return nil }
      return genderSuffixes[part]?.first { word.hasSuffix($0.suffix) }?.gender
    }

    /// One word (a hyphenated one chunk by chunk), keeping its capitals («ЛеБлан» → «ЛеБлана»).
    func inflect(_ word: String, part: Part, gender: Gender, case grammaticalCase: RussianCase) -> String? {
      let chunks = word.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
      var out: [String] = []
      for (index, chunk) in chunks.enumerated() {
        let lower = chunk.lowercased()
        guard let rule = rule(for: lower, part: part, gender: gender,
                              firstWord: index == 0 && chunks.count > 1) else { return nil }
        let inflected = Self.apply(rule.mods[grammaticalCase.rawValue], to: lower)
        out.append(Self.restoringCapitals(of: chunk, in: inflected))
      }
      return out.joined(separator: "-")
    }

    private func rule(for word: String, part: Part, gender: Gender, firstWord: Bool) -> Rule? {
      guard let rules = rules[part] else { return nil }
      func applies(_ rule: Rule) -> Bool {
        if rule.tags?.contains("first_word") == true, !firstWord { return false }
        return rule.gender == gender.rawValue || rule.gender == "androgynous"
      }
      if let rule = rules.exceptions.first(where: { applies($0) && $0.test.contains(word) }) {
        return rule
      }
      return rules.suffixes.first { rule in applies(rule) && rule.test.contains { word.hasSuffix($0) } }
    }

    /// A petrovich mod: «.» keeps the word; each leading «-» drops a letter, the rest is appended.
    static func apply(_ mod: String, to word: String) -> String {
      guard mod != "." else { return word }
      let dropped = mod.prefix { $0 == "-" }.count
      return String(word.dropLast(dropped)) + mod.dropFirst(dropped)
    }

    private static func restoringCapitals(of original: String, in inflected: String) -> String {
      let source = Array(original)
      return String(inflected.enumerated().map { index, character -> String in
        index < source.count && source[index].isUppercase ? character.uppercased() : String(character)
      }.joined())
    }
  }
}
