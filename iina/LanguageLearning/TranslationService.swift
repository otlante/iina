//
//  TranslationService.swift
//  iina
//
//  Translates subtitle words and sentences using one of:
//   - free online translator (Google translate + dictionaryapi.dev for English phonetics)
//   - OpenAI-compatible Chat Completions API with an API key
//   - ChatGPT account (Codex backend, OAuth login)
//

import Foundation

struct TranslationResult {
  var translation: String?
  var contextualMeaning: String?
  var contextTranslation: String?
  var partOfSpeech: String?
  var phonetic: String?
  var provider: String
}

enum TranslationError: LocalizedError {
  case invalidConfiguration(String)
  case network(String)
  case invalidResponse(String)

  var errorDescription: String? {
    switch self {
    case .invalidConfiguration(let message), .network(let message), .invalidResponse(let message):
      return message
    }
  }
}

/// Small HTTP client backed by `/usr/bin/curl`.
///
/// Keeps the same network behavior for the free provider and loopback AI servers.
enum CurlHTTP {
  private static func quoted(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\r", with: "\\r")
      .replacingOccurrences(of: "\n", with: "\\n")
      .replacingOccurrences(of: "\t", with: "\\t")
    return "\"\(escaped)\""
  }

  static func request(url: String, method: String = "GET", headers: [String: String] = [:],
                      body: Data? = nil, timeout: Int = 30,
                      completion: @escaping (_ status: Int, _ data: Data) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
      // Secrets and subtitle text belong on stdin, never in the process argument list.
      process.arguments = ["--disable", "--silent", "--max-time", "\(timeout)",
                           "--proto", "=https,http", "--write-out", "\n%{http_code}", "--config", "-"]
      var config = ["url = \(quoted(url))", "request = \(quoted(method))"]
      for (key, value) in headers {
        guard !value.contains(where: \.isNewline) else {
          completion(0, Data())
          return
        }
        config.append("header = \(quoted("\(key): \(value)"))")
      }
      if let body {
        config.append("data-binary = \(quoted(String(decoding: body, as: UTF8.self)))")
      }

      let inputPipe = Pipe()
      let outputPipe = Pipe()
      process.standardInput = inputPipe
      process.standardOutput = outputPipe
      process.standardError = FileHandle.nullDevice
      do {
        try process.run()
      } catch {
        completion(0, Data())
        return
      }
      try? inputPipe.fileHandleForWriting.write(contentsOf: Data((config.joined(separator: "\n") + "\n").utf8))
      try? inputPipe.fileHandleForWriting.close()
      let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0,
            let text = String(data: data, encoding: .utf8),
            let newline = text.range(of: "\n", options: .backwards) else {
        completion(0, data)
        return
      }
      let statusText = text[newline.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
      let status = Int(statusText) ?? 0
      let responseBody = Data(text[..<newline.lowerBound].utf8)
      completion(status, responseBody)
    }
  }
}

final class TranslationService {
  static let shared = TranslationService()

  private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 25
    config.timeoutIntervalForResource = 45
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
  }()

  private init() {}

  /// Translates `word` and `sentence`. Completion is always called on the main queue.
  func translate(word: String, sentence: String, sourceLanguage: String?,
                 completion: @escaping (Result<TranslationResult, Error>) -> Void) {
    LearningPreferences.registerDefaultsIfNeeded()
    switch LearningPreferences.engine {
    case "chatgpt":
      translateWithChatGPT(word: word, sentence: sentence, completion: completion)
    case "ai":
      translateWithAPIKey(word: word, sentence: sentence, completion: completion)
    default:
      translateWithFreeServices(word: word, sentence: sentence, sourceLanguage: sourceLanguage, completion: completion)
    }
  }

  // MARK: - Free services

  private func translateWithFreeServices(word: String, sentence: String, sourceLanguage: String?,
                                        completion: @escaping (Result<TranslationResult, Error>) -> Void) {
    let target = LearningPreferences.languageCode(LearningPreferences.targetLanguage)
    let source = LearningPreferences.languageCode(sourceLanguage)

    let group = DispatchGroup()
    let lock = NSLock()
    var wordTranslation: String?
    var sentenceTranslation: String?
    var phonetic: String?
    var partOfSpeech: String?

    group.enter()
    freeTranslateText(word, source: source, target: target) { result in
      lock.lock()
      wordTranslation = result
      lock.unlock()
      group.leave()
    }

    group.enter()
    freeTranslateText(sentence, source: source, target: target) { result in
      lock.lock()
      sentenceTranslation = result
      lock.unlock()
      group.leave()
    }

    let wordForDictionary = LearningModels.normalize(word)
    if source == "en" || source == "auto" {
      group.enter()
      lookupEnglishDictionary(word: wordForDictionary) { (dictPhonetic, dictPartOfSpeech) in
        lock.lock()
        phonetic = dictPhonetic
        partOfSpeech = dictPartOfSpeech
        lock.unlock()
        group.leave()
      }
    }

    group.notify(queue: .main) {
      lock.lock()
      let resultWord = wordTranslation
      let resultSentence = sentenceTranslation
      let resultPhonetic = phonetic
      let resultPartOfSpeech = partOfSpeech
      lock.unlock()

      if resultWord == nil && resultSentence == nil {
        completion(.failure(TranslationError.network("Онлайн-переводчик недоступен. Проверьте интернет или выберите AI-режим в настройках перевода.")))
        return
      }
      let result = TranslationResult(translation: resultWord,
                                     contextualMeaning: nil,
                                     contextTranslation: resultSentence,
                                     partOfSpeech: resultPartOfSpeech,
                                     phonetic: resultPhonetic,
                                     provider: "free")
      completion(.success(result))
    }
  }

  private func freeTranslateText(_ text: String, source: String, target: String,
                                 completion: @escaping (String?) -> Void) {
    googleTranslate(text, host: "translate.googleapis.com", source: source, target: target) { result in
      if let result = result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
        completion(result)
        return
      }
      // Try the alternate Google host and one retry before giving up.
      self.googleTranslate(text, host: "clients5.google.com", source: source, target: target) { alternate in
        if let alternate = alternate?.trimmingCharacters(in: .whitespacesAndNewlines), !alternate.isEmpty {
          completion(alternate)
          return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
          self.googleTranslate(text, host: "translate.googleapis.com", source: source, target: target) { retry in
            if let retry = retry?.trimmingCharacters(in: .whitespacesAndNewlines), !retry.isEmpty {
              completion(retry)
            } else {
              completion(nil)
            }
          }
        }
      }
    }
  }

  private func googleTranslate(_ text: String, host: String, source: String, target: String,
                               completion: @escaping (String?) -> Void) {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.path = "/translate_a/single"
    components.queryItems = [
      URLQueryItem(name: "client", value: "gtx"),
      URLQueryItem(name: "sl", value: source),
      URLQueryItem(name: "tl", value: target),
      URLQueryItem(name: "dt", value: "t"),
      URLQueryItem(name: "q", value: text)
    ]
    guard let url = components.url else {
      completion(nil)
      return
    }
    CurlHTTP.request(url: url.absoluteString,
                     headers: ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"],
                     timeout: 12) { status, data in
      guard (200..<300).contains(status),
            let json = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
        completion(nil)
        return
      }
      if let segments = json.first as? [[Any]] {
        let translated = segments.compactMap { $0.first as? String }.joined()
        completion(translated.isEmpty ? nil : translated)
        return
      }
      if let strings = json.first as? [String] {
        let translated = strings.joined()
        completion(translated.isEmpty ? nil : translated)
        return
      }
      completion(nil)
    }
  }

  private func lookupEnglishDictionary(word: String, completion: @escaping (String?, String?) -> Void) {
    let sanitized = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    guard !sanitized.isEmpty,
          let encoded = sanitized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          let url = URL(string: "https://api.dictionaryapi.dev/api/v2/entries/en/\(encoded)") else {
      completion(nil, nil)
      return
    }
    session.dataTask(with: url) { data, response, error in
      guard error == nil, let data = data,
            let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            let first = entries.first else {
        completion(nil, nil)
        return
      }
      var phonetic: String?
      if let phonetics = first["phonetics"] as? [[String: Any]] {
        for item in phonetics {
          if let text = item["text"] as? String, !text.isEmpty {
            phonetic = text
            break
          }
        }
      }
      if phonetic == nil, let direct = first["phonetic"] as? String, !direct.isEmpty {
        phonetic = direct
      }
      var partOfSpeech: String?
      if let meanings = first["meanings"] as? [[String: Any]],
         let firstMeaning = meanings.first,
         let pos = firstMeaning["partOfSpeech"] as? String {
        partOfSpeech = pos
      }
      completion(phonetic, partOfSpeech)
    }.resume()
  }

  // MARK: - Prompts

  private func makePrompts(word: String, sentence: String) -> (system: String, user: String) {
    let target = LearningPreferences.targetLanguage
    let system = """
    Ты — помощник в изучении иностранных языков по фильмам и сериалам. Тебе дают слово и предложение из субтитров. \
    Дай точный перевод слова, объясни его значение именно в этом предложении и переведи всё предложение на указанный язык. \
    Отвечай ТОЛЬКО валидным JSON-объектом без markdown и пояснений. Обязательно верни все пять ключей: \
    "wordTranslation" (обязательный краткий перевод самого слова, 1–3 варианта, даже если слово служебное), \
    "contextualMeaning" (что слово значит именно здесь, кратко), \
    "contextTranslation" (естественный перевод всего предложения), \
    "partOfSpeech" (часть речи), \
    "phonetic" (IPA-транскрипция слова, если известна, иначе пустая строка).
    """
    let user = """
    Целевой язык перевода: \(target).
    Слово: "\(word)"
    Предложение: "\(sentence)"
    """
    return (system, user)
  }

  private func makeResult(from object: [String: Any], provider: String) -> TranslationResult {
    return TranslationResult(
      translation: TranslationService.nonEmptyString(object["wordTranslation"]),
      contextualMeaning: TranslationService.nonEmptyString(object["contextualMeaning"]),
      contextTranslation: TranslationService.nonEmptyString(object["contextTranslation"]),
      partOfSpeech: TranslationService.nonEmptyString(object["partOfSpeech"]),
      phonetic: TranslationService.nonEmptyString(object["phonetic"]),
      provider: provider
    )
  }

  // MARK: - AI via API key (OpenAI-compatible)

  private func translateWithAPIKey(word: String, sentence: String,
                                    completion: @escaping (Result<TranslationResult, Error>) -> Void) {
    let base = LearningPreferences.apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let key = LearningPreferences.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = LearningPreferences.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let components = URLComponents(string: base), let host = components.host?.lowercased(),
          !host.isEmpty, components.user == nil, components.password == nil,
          components.query == nil, components.fragment == nil,
          let url = URL(string: base + "/chat/completions") else {
      completion(.failure(TranslationError.invalidConfiguration("Укажите корректный API Base URL в настройках перевода")))
      return
    }
    let isLocalEndpoint = ["localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(host)
    guard components.scheme?.lowercased() == "https" || (isLocalEndpoint && components.scheme?.lowercased() == "http") else {
      completion(.failure(TranslationError.invalidConfiguration("Для удалённого API укажите HTTPS-адрес")))
      return
    }
    guard !key.isEmpty || isLocalEndpoint else {
      completion(.failure(TranslationError.invalidConfiguration("Укажите API-ключ в настройках перевода")))
      return
    }
    guard !model.isEmpty else {
      completion(.failure(TranslationError.invalidConfiguration("Укажите модель в настройках перевода")))
      return
    }

    let prompts = makePrompts(word: word, sentence: sentence)
    let body: [String: Any] = [
      "model": model,
      "messages": [
        ["role": "system", "content": prompts.system],
        ["role": "user", "content": prompts.user]
      ]
    ]
    guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
      completion(.failure(TranslationError.invalidConfiguration("Не удалось сформировать запрос")))
      return
    }

    var headers = [
      "Content-Type": "application/json",
      "Accept": "application/json"
    ]
    if !key.isEmpty {
      headers["Authorization"] = "Bearer \(key)"
    }
    CurlHTTP.request(url: url.absoluteString, method: "POST", headers: headers, body: bodyData, timeout: 60) { status, data in
      DispatchQueue.main.async {
        guard (200..<300).contains(status) else {
          if status == 0 {
            completion(.failure(TranslationError.network("Ошибка сети или таймаут запроса к AI-сервису")))
            return
          }
          var message = "HTTP \(status)"
          if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorObject = json["error"] as? [String: Any], let apiMessage = errorObject["message"] as? String {
              message += ": \(apiMessage)"
            } else if let apiMessage = json["error"] as? String {
              message += ": \(apiMessage)"
            } else if let detail = json["detail"] as? String {
              message += ": \(detail)"
            }
          } else if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            message += ": \(text.prefix(300))"
          }
          completion(.failure(TranslationError.network(message)))
          return
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
          completion(.failure(TranslationError.invalidResponse("Неожиданный формат ответа API")))
          return
        }
        guard let object = TranslationService.parseAIJSONObject(content) else {
          completion(.failure(TranslationError.invalidResponse("Не удалось разобрать ответ модели: \(content.prefix(200))")))
          return
        }
        completion(.success(self.makeResult(from: object, provider: "ai")))
      }
    }
  }

  // MARK: - AI via ChatGPT account (Codex backend)

  private func translateWithChatGPT(word: String, sentence: String,
                                    completion: @escaping (Result<TranslationResult, Error>) -> Void) {
    ChatGPTAuthManager.shared.withValidAccessToken { [weak self] authResult in
      guard let self = self else { return }
      switch authResult {
      case .failure(let error):
        completion(.failure(error))
      case .success(let auth):
        self.requestChatGPTTranslation(auth: auth, word: word, sentence: sentence, completion: completion)
      }
    }
  }

  private func requestChatGPTTranslation(auth: ChatGPTAuthData, word: String, sentence: String,
                                         completion: @escaping (Result<TranslationResult, Error>) -> Void) {
    let model = LearningPreferences.chatGPTModel
    let prompts = makePrompts(word: word, sentence: sentence)
    let body: [String: Any] = [
      "model": model,
      "instructions": prompts.system,
      "input": [
        [
          "role": "user",
          "content": prompts.user
        ]
      ],
      "store": false,
      "stream": true
    ]
    guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
      completion(.failure(TranslationError.invalidConfiguration("Не удалось сформировать запрос")))
      return
    }
    let headers = [
      "Content-Type": "application/json",
      "Accept": "text/event-stream",
      "Authorization": "Bearer \(auth.accessToken)"
    ]

    CurlHTTP.request(url: "https://api.openai.com/v1/responses",
                     method: "POST", headers: headers, body: bodyData, timeout: 90) { status, data in
      DispatchQueue.main.async {
        guard (200..<300).contains(status) else {
          if status == 0 {
            completion(.failure(TranslationError.network("Ошибка сети или таймаут запроса к ChatGPT")))
            return
          }
          var message = "HTTP \(status)"
          if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorObject = json["error"] as? [String: Any], let apiMessage = errorObject["message"] as? String {
              message += ": \(apiMessage)"
            } else if let detail = json["detail"] as? String {
              message += ": \(detail)"
            } else if let error = json["error"] as? String {
              message += ": \(error)"
            }
          } else if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            message += ": \(text.prefix(300))"
          }
          if status == 401 {
            message += ". Войдите в аккаунт ChatGPT заново в настройках перевода."
          }
          completion(.failure(TranslationError.network(message)))
          return
        }
        let content = TranslationService.parseChatGPTEventStream(data)
        guard let text = content.text, !text.isEmpty else {
          let reason = content.error ?? "пустой ответ"
          completion(.failure(TranslationError.invalidResponse("ChatGPT не вернул текст перевода (\(reason))")))
          return
        }
        guard let object = TranslationService.parseAIJSONObject(text) else {
          completion(.failure(TranslationError.invalidResponse("Не удалось разобрать ответ модели: \(text.prefix(200))")))
          return
        }
        completion(.success(self.makeResult(from: object, provider: "chatgpt")))
      }
    }
  }

  private static func parseChatGPTEventStream(_ data: Data) -> (text: String?, error: String?) {
    guard let raw = String(data: data, encoding: .utf8) else { return (nil, "нечитаемый ответ") }
    var deltas = ""
    var completedText: String?
    var errorMessage: String?
    for line in raw.split(whereSeparator: { $0.isNewline }) {
      guard line.hasPrefix("data:") else { continue }
      let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      guard !payload.isEmpty, payload != "[DONE]",
            let eventData = payload.data(using: .utf8),
            let event = try? JSONSerialization.jsonObject(with: eventData) as? [String: Any] else { continue }
      let type = event["type"] as? String ?? ""
      switch type {
      case "response.output_text.delta":
        if let delta = event["delta"] as? String { deltas += delta }
      case "response.completed":
        if let response = event["response"] as? [String: Any],
           let output = response["output"] as? [[String: Any]] {
          for item in output {
            if let content = item["content"] as? [[String: Any]] {
              for part in content {
                if let text = part["text"] as? String { completedText = (completedText ?? "") + text }
              }
            }
          }
        }
      case "response.failed":
        if let response = event["response"] as? [String: Any],
           let error = response["error"] as? [String: Any],
           let message = error["message"] as? String {
          errorMessage = message
        } else {
          errorMessage = "response.failed"
        }
      case "error":
        if let message = event["message"] as? String {
          errorMessage = message
        } else if let error = event["error"] as? [String: Any], let message = error["message"] as? String {
          errorMessage = message
        } else {
          errorMessage = "error"
        }
      default:
        break
      }
    }
    if let errorMessage { return (nil, errorMessage) }
    return (completedText ?? (deltas.isEmpty ? nil : deltas), nil)
  }

  // MARK: - Helpers

  private static func nonEmptyString(_ value: Any?) -> String? {
    guard let string = value as? String else { return nil }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func parseAIJSONObject(_ raw: String) -> [String: Any]? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("```") {
      if let newline = text.firstIndex(of: "\n") {
        text = String(text[text.index(after: newline)...])
      }
      if let closing = text.range(of: "```", options: .backwards) {
        text = String(text[..<closing.lowerBound])
      }
    }
    if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
      text = String(text[start...end])
    }
    guard let data = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
}
