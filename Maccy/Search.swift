import AppKit
import Defaults
import Fuse

class Search {
  enum Mode: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
    case exact
    case fuzzy
    case regexp
    case mixed

    var id: Self { self }

    var description: String {
      switch self {
      case .exact:
        return NSLocalizedString("Exact", tableName: "GeneralSettings", comment: "")
      case .fuzzy:
        return NSLocalizedString("Fuzzy", tableName: "GeneralSettings", comment: "")
      case .regexp:
        return NSLocalizedString("Regex", tableName: "GeneralSettings", comment: "")
      case .mixed:
        return NSLocalizedString("Mixed", tableName: "GeneralSettings", comment: "")
      }
    }
  }

  struct SearchResult: Equatable {
    var score: Double?
    var object: Searchable
    var ranges: [Range<String.Index>] = []
  }

  typealias Searchable = HistoryItemDecorator

  struct Filters {
    var kinds: Set<HistoryItem.Kind> = []
    var applications: [String] = []

    var isEmpty: Bool { kinds.isEmpty && applications.isEmpty }

    // Kinds and applications are each a union, and both have to match.
    func matches(kind: HistoryItem.Kind, application: String?) -> Bool {
      if !kinds.isEmpty && !kinds.contains(kind) {
        return false
      }

      guard !applications.isEmpty else {
        return true
      }

      guard let application else {
        return false
      }

      // Spaces are ignored, as a query word cannot contain them, so
      // "app:GoogleChrome" matches "Google Chrome". Not localized, so "FIN"
      // still matches "Finder" in the Turkish locale.
      let name = application.filter { !$0.isWhitespace }
      return applications.contains { name.range(of: $0, options: .caseInsensitive) != nil }
    }
  }

  private static let kindPrefix = "type:"
  private static let applicationPrefix = "app:"

  private let fuse = Fuse(threshold: 0.7) // threshold found by trial-and-error
  private let fuzzySearchLimit = 5_000

  func search(string: String, within: [Searchable]) -> [SearchResult] {
    let (filters, string) = Self.splitFilters(from: string)
    let within = filters.isEmpty ? within : filter(within, by: filters)

    guard !string.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }

    switch Defaults[.searchMode] {
    case .mixed:
      return mixedSearch(string: string, within: within)
    case .regexp:
      return simpleSearch(string: string, within: within, options: .regularExpression)
    case .fuzzy:
      return fuzzySearch(string: string, within: within)
    default:
      return simpleSearch(string: string, within: within, options: .caseInsensitive)
    }
  }

  // Application names are looked up once per bundle rather than once per item.
  private func filter(_ items: [Searchable], by filters: Filters) -> [Searchable] {
    var applications: [String: String?] = [:]

    return items.filter { item in
      var application: String?
      if filters.applications.isEmpty {
        application = nil
      } else if item.item.universalClipboard {
        application = item.application
      } else if let bundle = item.item.application {
        if let cached = applications[bundle] {
          application = cached
        } else {
          application = item.application
          applications[bundle] = application
        }
      }

      return filters.matches(kind: item.item.kind, application: application)
    }
  }

  // Takes the "type:image" and "app:safari" words out of the query and returns
  // the filters they name along with the rest of the query. A word naming an
  // unknown kind is left in the query, so a partially typed prefix still
  // searches for itself.
  private static func splitFilters(from string: String) -> (Filters, String) {
    guard string.range(of: kindPrefix, options: .caseInsensitive) != nil ||
          string.range(of: applicationPrefix, options: .caseInsensitive) != nil else {
      return (Filters(), string)
    }

    var filters = Filters()
    let words = string.split(separator: " ", omittingEmptySubsequences: false).filter { word in
      if let value = value(of: word, prefix: kindPrefix),
         let kind = HistoryItem.Kind(rawValue: value.lowercased()) {
        filters.kinds.insert(kind)
        return false
      } else if let value = value(of: word, prefix: applicationPrefix) {
        filters.applications.append(value)
        return false
      }

      return true
    }

    guard !filters.isEmpty else {
      return (filters, string)
    }

    return (filters, words.joined(separator: " ").trimmingCharacters(in: .whitespaces))
  }

  // The filter menu toggles the same words that can be typed, so the query
  // stays the only place where filters are kept.
  static func filters(in query: String) -> Filters {
    return splitFilters(from: query).0
  }

  static func word(for kind: HistoryItem.Kind) -> String {
    return kindPrefix + kind.rawValue
  }

  static func word(forApplication name: String) -> String {
    return applicationPrefix + name.filter { !$0.isWhitespace }
  }

  static func contains(_ word: String, in query: String) -> Bool {
    return query.split(separator: " ").contains { $0.caseInsensitiveCompare(word) == .orderedSame }
  }

  // Removes the word if the query has it, otherwise adds it after the other
  // filters. A trailing space is kept after a filter, so typing goes on with
  // a new word.
  static func toggling(_ word: String, in query: String) -> String {
    var words = query.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    if contains(word, in: query) {
      words.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
    } else {
      let index = words.lastIndex { isFilter($0) }.map { $0 + 1 } ?? 0
      words.insert(word, at: index)
    }

    return joined(words)
  }

  static func removingFilters(from query: String) -> String {
    let words = query.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    return joined(words.filter { !isFilter($0) })
  }

  private static func joined(_ words: [String]) -> String {
    let query = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard let last = query.split(separator: " ").last, isFilter(String(last)) else {
      return query
    }

    return query + " "
  }

  private static func isFilter(_ word: String) -> Bool {
    let word = Substring(word)
    if let value = value(of: word, prefix: kindPrefix) {
      return HistoryItem.Kind(rawValue: value.lowercased()) != nil
    }

    return value(of: word, prefix: applicationPrefix) != nil
  }

  private static func value(of word: Substring, prefix: String) -> String? {
    guard word.count > prefix.count,
          word.prefix(prefix.count).lowercased() == prefix else {
      return nil
    }

    return String(word.dropFirst(prefix.count))
  }

  private func fuzzySearch(string: String, within: [Searchable]) -> [SearchResult] {
    let pattern = fuse.createPattern(from: string)
    let searchResults: [SearchResult] = within.compactMap { item in
      fuzzySearch(for: pattern, in: item.title, of: item)
    }
    let sortedResults = searchResults.sorted(by: { ($0.score ?? 0) < ($1.score ?? 0) })
    return sortedResults
  }

  private func fuzzySearch(
    for pattern: Fuse.Pattern?,
    in searchString: String,
    of item: Searchable
  ) -> SearchResult? {
    var searchString = searchString
    if searchString.count > fuzzySearchLimit {
      // shortcut to avoid slow search
      let stopIndex = searchString.index(searchString.startIndex, offsetBy: fuzzySearchLimit)
      searchString = "\(searchString[...stopIndex])"
    }

    if let fuzzyResult = fuse.search(pattern, in: searchString) {
      return SearchResult(
        score: fuzzyResult.score,
        object: item,
        ranges: fuzzyResult.ranges.map {
          let startIndex = searchString.startIndex
          let lowerBound = searchString.index(startIndex, offsetBy: $0.lowerBound)
          let upperBound = searchString.index(startIndex, offsetBy: $0.upperBound + 1)

          return lowerBound..<upperBound
        }
      )
    } else {
      return nil
    }
  }

  private func simpleSearch(
    string: String,
    within: [Searchable],
    options: NSString.CompareOptions
  ) -> [SearchResult] {
    return within.compactMap { simpleSearch(for: string, in: $0.title, of: $0, options: options) }
  }

  private func simpleSearch(
    for string: String,
    in searchString: String,
    of item: Searchable,
    options: NSString.CompareOptions
  ) -> SearchResult? {
    if let range = searchString.range(of: string, options: options, range: nil, locale: nil) {
      return SearchResult(object: item, ranges: [range])
    } else {
      return nil
    }
  }

  private func mixedSearch(string: String, within: [Searchable]) -> [SearchResult] {
    var results = simpleSearch(string: string, within: within, options: .caseInsensitive)
    guard results.isEmpty else {
      return results
    }

    results = simpleSearch(string: string, within: within, options: .regularExpression)
    guard results.isEmpty else {
      return results
    }

    results = fuzzySearch(string: string, within: within)
    guard results.isEmpty else {
      return results
    }

    return []
  }
}
