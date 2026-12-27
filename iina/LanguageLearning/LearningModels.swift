//
//  LearningModels.swift
//  iina
//
//  Language learning mode: data models, persistence, export and preferences.
//

import Cocoa
import CryptoKit

// MARK: - Preferences

enum LearningPreferences {
  private static let targetLanguageKey = "ll.targetLanguage"
  private static let engineKey = "ll.engine"
  private static let apiBaseURLKey = "ll.apiBaseURL"
  private static let modelKey = "ll.model"
  private static let apiKeyKey = "ll.apiKey"
  private static let apiKeyService = KeychainAccess.ServiceName("IINA Translation API Key")
  private static let apiKeyAccount = "language-learning"
  private static let enabledKey = "ll.enabled"
  private static let chatGPTModelKey = "ll.chatgptModel"

  private static let registerDefaults: Void = {
    UserDefaults.standard.register(defaults: [
      targetLanguageKey: "Russian",
      engineKey: "free",
      apiBaseURLKey: "https://api.openai.com/v1",
      modelKey: "gpt-4o-mini",
      enabledKey: false,
      chatGPTModelKey: "gpt-6.2-sol"
    ])
  }()

  static func registerDefaultsIfNeeded() {
    _ = registerDefaults
  }

  /// Whether language learning mode is enabled for newly opened windows.
  static var isEnabledByDefault: Bool {
    get { _ = registerDefaults; return UserDefaults.standard.bool(forKey: enabledKey) }
    set { _ = registerDefaults; UserDefaults.standard.set(newValue, forKey: enabledKey) }
  }

  /// Human readable target language, e.g. "Russian".
  static var targetLanguage: String {
    get { _ = registerDefaults; return UserDefaults.standard.string(forKey: targetLanguageKey) ?? "Russian" }
    set { _ = registerDefaults; UserDefaults.standard.set(newValue, forKey: targetLanguageKey) }
  }

  /// "free", "ai", or "chatgpt".
  static var engine: String {
    get { _ = registerDefaults; return UserDefaults.standard.string(forKey: engineKey) ?? "free" }
    set { _ = registerDefaults; UserDefaults.standard.set(newValue, forKey: engineKey) }
  }

  /// OpenAI-compatible API base URL, e.g. https://api.openai.com/v1
  static var apiBaseURL: String {
    get { _ = registerDefaults; return UserDefaults.standard.string(forKey: apiBaseURLKey) ?? "https://api.openai.com/v1" }
    set { _ = registerDefaults; UserDefaults.standard.set(newValue, forKey: apiBaseURLKey) }
  }

  static var model: String {
    get { _ = registerDefaults; return UserDefaults.standard.string(forKey: modelKey) ?? "gpt-4o-mini" }
    set { _ = registerDefaults; UserDefaults.standard.set(newValue, forKey: modelKey) }
  }

  static var apiKey: String {
    if let legacyKey = UserDefaults.standard.string(forKey: apiKeyKey), !legacyKey.isEmpty {
      try? saveAPIKey(legacyKey)
      return legacyKey
    }
    return (try? KeychainAccess.read(username: apiKeyAccount, forService: apiKeyService).password) ?? ""
  }

  static func saveAPIKey(_ key: String) throws {
    if key.isEmpty {
      try KeychainAccess.delete(username: apiKeyAccount, forService: apiKeyService)
    } else {
      try KeychainAccess.write(username: apiKeyAccount, password: key, forService: apiKeyService)
    }
    UserDefaults.standard.removeObject(forKey: apiKeyKey)
  }

  /// Model used with the ChatGPT account.
  static var chatGPTModel: String {
    get { _ = registerDefaults; return UserDefaults.standard.string(forKey: chatGPTModelKey) ?? "gpt-6.2-sol" }
    set { _ = registerDefaults; UserDefaults.standard.set(newValue, forKey: chatGPTModelKey) }
  }

  /// Preferred width of the translation popup, in points.
  static let popupWidth: CGFloat = 400

  /// Maps common language names or ISO codes to a code suitable for translation APIs.
  static func languageCode(_ input: String?) -> String {
    guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return "auto"
    }
    let lower = raw.lowercased()
    let map: [String: String] = [
      "russian": "ru", "русский": "ru",
      "english": "en", "английский": "en",
      "ukrainian": "uk", "украинский": "uk",
      "spanish": "es", "испанский": "es",
      "french": "fr", "французский": "fr",
      "german": "de", "немецкий": "de",
      "italian": "it", "итальянский": "it",
      "portuguese": "pt", "португальский": "pt",
      "chinese": "zh-CN", "китайский": "zh-CN",
      "japanese": "ja", "японский": "ja",
      "korean": "ko", "корейский": "ko",
      "turkish": "tr", "турецкий": "tr",
      "polish": "pl", "польский": "pl",
      "dutch": "nl", "нидерландский": "nl",
      "arabic": "ar", "арабский": "ar",
      "hebrew": "he", "иврит": "he",
      "czech": "cs", "чешский": "cs"
    ]
    if let code = map[lower] { return code }
    // Short ISO codes (including 3-letter ones from mpv track list).
    let iso3: [String: String] = [
      "rus": "ru", "eng": "en", "ukr": "uk", "spa": "es", "fra": "fr", "fre": "fr",
      "deu": "de", "ger": "de", "ita": "it", "por": "pt", "zho": "zh-CN", "chi": "zh-CN",
      "jpn": "ja", "kor": "ko", "tur": "tr", "pol": "pl", "nld": "nl", "dut": "nl",
      "ara": "ar", "heb": "he", "ces": "cs", "cze": "cs"
    ]
    if let code = iso3[lower] { return code }
    return lower
  }
}

// MARK: - Models

struct LearningEntry: Codable, Identifiable, Equatable {
  var id: UUID
  /// The word exactly as clicked in the subtitle.
  var word: String
  /// Lowercased word used for matching and highlighting.
  var normalizedWord: String
  /// The whole subtitle cue in which the word was clicked.
  var sentence: String
  /// Translation of the word itself.
  var translation: String?
  /// Meaning / translation of the word specifically in this sentence.
  var contextualMeaning: String?
  /// Full translation of the sentence.
  var contextTranslation: String?
  var partOfSpeech: String?
  var phonetic: String?
  /// Playback position in seconds.
  var timestamp: Double
  var createdAt: Date
  /// "free", "ai", or "chatgpt".
  var provider: String?

  init(word: String, normalizedWord: String, sentence: String, timestamp: Double) {
    self.id = UUID()
    self.word = word
    self.normalizedWord = normalizedWord
    self.sentence = sentence
    self.timestamp = timestamp
    self.createdAt = Date()
  }

  var formattedTimestamp: String {
    LearningTime.format(timestamp)
  }

  var hasTranslation: Bool {
    !(translation ?? "").isEmpty || !(contextTranslation ?? "").isEmpty || !(contextualMeaning ?? "").isEmpty
  }
}

struct LearningSession: Codable {
  var version: Int = 1
  var videoPath: String
  var videoTitle: String
  var createdAt: Date = Date()
  var updatedAt: Date = Date()
  var entries: [LearningEntry] = []

  var markedWords: Set<String> {
    Set(entries.map { $0.normalizedWord })
  }

  func entry(id: UUID) -> LearningEntry? {
    entries.first { $0.id == id }
  }

  func entry(word: String, sentence: String) -> LearningEntry? {
    let normalized = LearningModels.normalize(word)
    return entries.first { $0.normalizedWord == normalized && $0.sentence == sentence }
  }
}

enum LearningTime {
  static func format(_ seconds: Double) -> String {
    guard seconds >= 0, let total = Int(exactly: seconds.rounded(.down)) else { return "00:00:00" }
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    return String(format: "%02ld:%02ld:%02ld", h, m, s)
  }
}

enum LearningModels {
  /// Normalizes a subtitle line: converts ASS line breaks, trims whitespace and collapses spaces.
  static func cleanSubtitleText(_ raw: String) -> String {
    var text = raw
    text = text.replacingOccurrences(of: "\\N", with: "\n")
    text = text.replacingOccurrences(of: "\\n", with: "\n")
    text = text.replacingOccurrences(of: "\\h", with: " ")
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Flattens a multi-line subtitle cue into one line suitable for a saved sentence.
  static func flatten(_ text: String) -> String {
    text
      .replacingOccurrences(of: "\\N", with: " ")
      .replacingOccurrences(of: "\\n", with: " ")
      .split(whereSeparator: { $0.isNewline })
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  static func normalize(_ word: String) -> String {
    word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
      .lowercased()
      .replacingOccurrences(of: "’", with: "'")
  }
}

// MARK: - Persistence

final class LearningStore {
  static let shared = LearningStore()

  private let directoryURL: URL
  private var cache: [String: LearningSession] = [:]
  private let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
  }()
  private let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()

  private init() {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    directoryURL = support
      .appendingPathComponent("com.colliderli.iina", isDirectory: true)
      .appendingPathComponent("LanguageLearning", isDirectory: true)
    try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
  }

  private func fileURL(forPath videoPath: String) -> URL {
    let digest = SHA256.hash(data: Data(videoPath.utf8))
    let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    return directoryURL.appendingPathComponent("session-\(hex).json")
  }

  /// Returns the session for the given video, loading it from disk or creating a new one.
  func session(forPath videoPath: String, title: String) -> LearningSession {
    if let cached = cache[videoPath] {
      return cached
    }
    let url = fileURL(forPath: videoPath)
    if let data = try? Data(contentsOf: url), var loaded = try? decoder.decode(LearningSession.self, from: data) {
      loaded.videoPath = videoPath
      if !title.isEmpty {
        loaded.videoTitle = title
      }
      cache[videoPath] = loaded
      return loaded
    }
    let session = LearningSession(videoPath: videoPath, videoTitle: title.isEmpty ? URL(fileURLWithPath: videoPath).lastPathComponent : title)
    cache[videoPath] = session
    return session
  }

  func save(_ session: LearningSession) {
    var updated = session
    updated.updatedAt = Date()
    cache[updated.videoPath] = updated
    do {
      let data = try encoder.encode(updated)
      try data.write(to: fileURL(forPath: updated.videoPath), options: .atomic)
    } catch {
      Logger.log("Language learning: failed to save session: \(error)", level: .error)
    }
    NotificationCenter.default.post(name: .iinaLearningSessionUpdated, object: updated)
  }

  func removeEntry(id: UUID, fromPath videoPath: String) {
    guard var session = cache[videoPath],
          let index = session.entries.firstIndex(where: { $0.id == id }) else { return }
    session.entries.remove(at: index)
    save(session)
  }

  func clear(path videoPath: String) {
    guard var session = cache[videoPath] else { return }
    session.entries.removeAll()
    save(session)
  }
}

// MARK: - Export

enum LearningExporter {
  static func suggestedFilename(for session: LearningSession, ext: String) -> String {
    let base = URL(fileURLWithPath: session.videoPath).deletingPathExtension().lastPathComponent
    let safe = base.isEmpty ? "vocabulary" : base
    return "\(safe) — словарик.\(ext)"
  }

  static func markdown(for session: LearningSession) -> String {
    var lines: [String] = []
    lines.append("# \(session.videoTitle)")
    lines.append("")
    if let url = URL(string: session.videoPath), url.isFileURL {
      lines.append("*Файл:* `\(url.path)`")
      lines.append("")
    }
    lines.append("Слов: **\(session.entries.count)**")
    lines.append("")

    let sorted = session.entries.sorted { $0.timestamp < $1.timestamp }
    for (index, entry) in sorted.enumerated() {
      var heading = "## \(index + 1). \(entry.word)"
      if let phonetic = entry.phonetic, !phonetic.isEmpty {
        heading += " \(phonetic)"
      }
      lines.append(heading)
      lines.append("")
      if let translation = entry.translation, !translation.isEmpty {
        lines.append("- **Перевод:** \(translation)")
      } else {
        lines.append("- **Перевод:** _нет данных_")
      }
      if let meaning = entry.contextualMeaning, !meaning.isEmpty {
        lines.append("- **В этом контексте:** \(meaning)")
      }
      lines.append("- **Предложение:** \(entry.sentence)")
      if let contextTranslation = entry.contextTranslation, !contextTranslation.isEmpty {
        lines.append("- **Перевод предложения:** \(contextTranslation)")
      }
      lines.append("- **Время:** \(entry.formattedTimestamp)")
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  static func jsonData(for session: LearningSession) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(session)
  }
}
