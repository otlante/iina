//
//  LearningSettingsWindowController.swift
//  iina
//
//  Settings for language learning mode: translation engine, target language,
//  OpenAI-compatible API key mode and "Sign in with ChatGPT" (OSS flow).
//

import Cocoa

final class LearningSettingsWindowController: NSWindowController {

  private let enginePopup = NSPopUpButton()
  private let targetField = NSTextField()
  private let baseURLField = NSTextField()
  private let modelField = NSTextField()
  private let apiKeyField = NSSecureTextField()
  private let chatGPTModelField = NSTextField()
  private let chatGPTStatusLabel = NSTextField(wrappingLabelWithString: "")
  private let loginButton = NSButton(title: "Войти через ChatGPT", target: nil, action: nil)
  private let logoutButton = NSButton(title: "Выйти", target: nil, action: nil)
  private let statusLabel = NSTextField(wrappingLabelWithString: "")
  private let testButton = NSButton(title: "Проверить перевод", target: nil, action: nil)
  private let saveButton = NSButton(title: "Сохранить", target: nil, action: nil)
  private let cancelButton = NSButton(title: "Закрыть", target: nil, action: nil)

  private var isWaitingForLogin = false

  init() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 630),
                          styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
    window.title = "Изучение языка — перевод"
    window.center()
    super.init(window: window)
    setupUI()
    loadPreferences()
    NotificationCenter.default.addObserver(self, selector: #selector(refreshAccountUI),
                                           name: NSApplication.didBecomeActiveNotification, object: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  private func label(_ text: String) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 13)
    label.alignment = .right
    return label
  }

  private func setupUI() {
    guard let contentView = window?.contentView else { return }
    LearningPreferences.registerDefaultsIfNeeded()

    enginePopup.addItems(withTitles: [
      "Бесплатный онлайн-переводчик (без ключа)",
      "AI по API-ключу (OpenAI-совместимый)",
      "AI через аккаунт ChatGPT"
    ])
    enginePopup.target = self
    enginePopup.action = #selector(engineChanged(_:))

    targetField.placeholderString = "Russian"
    baseURLField.placeholderString = "https://api.openai.com/v1"
    modelField.placeholderString = "gpt-4o-mini"
    apiKeyField.placeholderString = "sk-…"
    chatGPTModelField.placeholderString = "gpt-6.2-sol"

    let fieldWidth: CGFloat = 420
    [enginePopup, targetField, baseURLField, modelField, apiKeyField, chatGPTModelField].forEach {
      $0.translatesAutoresizingMaskIntoConstraints = false
      $0.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
    }

    chatGPTStatusLabel.font = .systemFont(ofSize: 12)
    chatGPTStatusLabel.preferredMaxLayoutWidth = fieldWidth
    chatGPTStatusLabel.stringValue = ChatGPTAuthManager.shared.statusText

    [loginButton, logoutButton].forEach {
      $0.bezelStyle = .rounded
      $0.target = self
      $0.translatesAutoresizingMaskIntoConstraints = false
    }
    loginButton.action = #selector(signInWithChatGPT(_:))
    logoutButton.action = #selector(signOutOfChatGPT(_:))

    let accountButtons = NSStackView(views: [loginButton, logoutButton, NSView()])
    accountButtons.orientation = .horizontal
    accountButtons.spacing = 8
    accountButtons.translatesAutoresizingMaskIntoConstraints = false

    let accountStack = NSStackView(views: [chatGPTStatusLabel, accountButtons])
    accountStack.orientation = .vertical
    accountStack.alignment = .leading
    accountStack.spacing = 6
    accountStack.translatesAutoresizingMaskIntoConstraints = false

    let grid = NSGridView(views: [
      [label("Движок перевода:"), enginePopup],
      [label("Целевой язык:"), targetField],
      [label("API Base URL:"), baseURLField],
      [label("Модель API:"), modelField],
      [label("API-ключ:"), apiKeyField],
      [label("Модель ChatGPT:"), chatGPTModelField],
      [label("Аккаунт ChatGPT:"), accountStack]
    ])
    grid.rowSpacing = 10
    grid.columnSpacing = 12
    grid.column(at: 0).xPlacement = .trailing
    grid.translatesAutoresizingMaskIntoConstraints = false

    let hint = NSTextField(wrappingLabelWithString: "Бесплатный режим переводит слово и предложение через онлайн-переводчик Google и берёт транскрипцию из dictionaryapi.dev. Режим «AI по API-ключу» использует Chat Completions API: подойдут OpenAI, OpenRouter, локальный Ollama (http://localhost:11434/v1) и другие совместимые сервисы. Режим «AI через аккаунт ChatGPT» использует официальный вход Sign in with ChatGPT для open-source приложений: запросы идут через ваш тариф ChatGPT, API-ключ не нужен. Ключи и токены хранятся локально в настройках приложения.")
    hint.font = .systemFont(ofSize: 11.5)
    hint.textColor = .secondaryLabelColor
    hint.preferredMaxLayoutWidth = 650
    hint.translatesAutoresizingMaskIntoConstraints = false

    statusLabel.font = .systemFont(ofSize: 12)
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.preferredMaxLayoutWidth = 650
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.stringValue = ""

    [testButton, cancelButton, saveButton].forEach {
      $0.bezelStyle = .rounded
      $0.target = self
      $0.translatesAutoresizingMaskIntoConstraints = false
    }
    testButton.action = #selector(testTranslation(_:))
    cancelButton.action = #selector(closeWindow(_:))
    saveButton.action = #selector(saveAndClose(_:))
    saveButton.keyEquivalent = "\r"

    let buttonsStack = NSStackView(views: [testButton, NSView(), cancelButton, saveButton])
    buttonsStack.orientation = .horizontal
    buttonsStack.spacing = 10
    buttonsStack.translatesAutoresizingMaskIntoConstraints = false
    buttonsStack.setHuggingPriority(.defaultLow, for: .horizontal)

    contentView.addSubview(grid)
    contentView.addSubview(hint)
    contentView.addSubview(statusLabel)
    contentView.addSubview(buttonsStack)

    NSLayoutConstraint.activate([
      grid.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
      grid.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),

      hint.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),
      hint.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
      hint.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),

      statusLabel.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
      statusLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
      statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),

      buttonsStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
      buttonsStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
      buttonsStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -18),
      buttonsStack.topAnchor.constraint(greaterThanOrEqualTo: statusLabel.bottomAnchor, constant: 10)
    ])
  }

  private func selectedEngine() -> String {
    switch enginePopup.indexOfSelectedItem {
    case 1: return "ai"
    case 2: return "chatgpt"
    default: return "free"
    }
  }

  private func loadPreferences() {
    targetField.stringValue = LearningPreferences.targetLanguage
    baseURLField.stringValue = LearningPreferences.apiBaseURL
    modelField.stringValue = LearningPreferences.model
    apiKeyField.stringValue = LearningPreferences.apiKey
    chatGPTModelField.stringValue = LearningPreferences.chatGPTModel
    switch LearningPreferences.engine {
    case "ai": enginePopup.selectItem(at: 1)
    case "chatgpt": enginePopup.selectItem(at: 2)
    default: enginePopup.selectItem(at: 0)
    }
    updateFieldState()
    refreshAccountUI()
  }

  private func updateFieldState() {
    let engine = selectedEngine()
    let ai = engine == "ai"
    let chatgpt = engine == "chatgpt"
    baseURLField.isEnabled = ai
    modelField.isEnabled = ai
    apiKeyField.isEnabled = ai
    chatGPTModelField.isEnabled = chatgpt
    loginButton.isEnabled = chatgpt && !isWaitingForLogin
    logoutButton.isEnabled = chatgpt && !isWaitingForLogin && ChatGPTAuthManager.shared.isSignedIn
  }

  @objc private func refreshAccountUI() {
    if isWaitingForLogin {
      chatGPTStatusLabel.stringValue = "Ожидание входа в браузере… Завершите вход на открывшейся странице OpenAI."
      chatGPTStatusLabel.textColor = .secondaryLabelColor
    } else {
      chatGPTStatusLabel.stringValue = ChatGPTAuthManager.shared.statusText
      chatGPTStatusLabel.textColor = ChatGPTAuthManager.shared.isSignedIn
        ? (ChatGPTAuthManager.shared.hasPlanScope ? .systemGreen : .systemOrange)
        : .secondaryLabelColor
    }
    updateFieldState()
  }

  private func storePreferences() -> Bool {
    if selectedEngine() == "ai" {
      do {
        try LearningPreferences.saveAPIKey(apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
      } catch {
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = "Не удалось сохранить API-ключ в Связке ключей macOS."
        return false
      }
    }
    LearningPreferences.targetLanguage = {
      let value = targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return value.isEmpty ? "Russian" : value
    }()
    LearningPreferences.engine = selectedEngine()
    LearningPreferences.apiBaseURL = {
      let value = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return value.isEmpty ? "https://api.openai.com/v1" : value
    }()
    LearningPreferences.model = {
      let value = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return value.isEmpty ? "gpt-4o-mini" : value
    }()
    LearningPreferences.chatGPTModel = {
      let value = chatGPTModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return value.isEmpty ? "gpt-6.2-sol" : value
    }()
    return true
  }

  @objc private func engineChanged(_ sender: Any?) {
    updateFieldState()
  }

  @objc private func closeWindow(_ sender: Any?) {
    window?.close()
  }

  @objc private func saveAndClose(_ sender: Any?) {
    guard storePreferences() else { return }
    window?.close()
  }

  @objc private func signInWithChatGPT(_ sender: Any?) {
    guard storePreferences() else { return }
    isWaitingForLogin = true
    refreshAccountUI()
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.stringValue = ""
    ChatGPTAuthManager.shared.signInWithBrowser { [weak self] result in
      guard let self = self else { return }
      self.isWaitingForLogin = false
      self.refreshAccountUI()
      switch result {
      case .success:
        self.statusLabel.textColor = .systemGreen
        self.statusLabel.stringValue = "Вход через ChatGPT выполнен."
      case .failure(let error):
        self.statusLabel.textColor = .systemRed
        self.statusLabel.stringValue = "Ошибка входа: \(error.localizedDescription)"
      }
    }
  }

  @objc private func signOutOfChatGPT(_ sender: Any?) {
    logoutButton.isEnabled = false
    ChatGPTAuthManager.shared.signOut { [weak self] revoked in
      guard let self = self else { return }
      self.refreshAccountUI()
      self.statusLabel.textColor = revoked ? .secondaryLabelColor : .systemOrange
      self.statusLabel.stringValue = revoked ? "Вы вышли из аккаунта ChatGPT." : "Вы вышли локально; не удалось подтвердить отзыв сессии на сервере."
    }
  }

  @objc private func testTranslation(_ sender: Any?) {
    guard storePreferences() else { return }
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.stringValue = "Перевод…"
    testButton.isEnabled = false
    TranslationService.shared.translate(word: "hello", sentence: "Hello, how are you?", sourceLanguage: "en") { [weak self] result in
      guard let self = self else { return }
      self.testButton.isEnabled = true
      switch result {
      case .success(let translation):
        var parts: [String] = []
        if let word = translation.translation, !word.isEmpty { parts.append("hello → \(word)") }
        if let sentence = translation.contextTranslation, !sentence.isEmpty { parts.append("предложение → \(sentence)") }
        if let meaning = translation.contextualMeaning, !meaning.isEmpty { parts.append("в контексте → \(meaning)") }
        self.statusLabel.textColor = .systemGreen
        self.statusLabel.stringValue = "OK: " + parts.joined(separator: "  ·  ")
      case .failure(let error):
        self.statusLabel.textColor = .systemRed
        self.statusLabel.stringValue = "Ошибка: \(error.localizedDescription)"
      }
    }
  }
}
