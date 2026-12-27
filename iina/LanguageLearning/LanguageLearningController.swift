//
//  LanguageLearningController.swift
//  iina
//
//  Per-window coordinator for language learning mode.
//

import Cocoa

final class LanguageLearningController: NSObject, LearningOverlayDelegate {

  private weak var mainWindow: MainWindowController?
  private weak var player: PlayerCore!
  let overlay = LearningOverlayView()

  private var isAttached = false
  private var didHideNativeSubtitles = false
  private var wasNativeSubVisible = true

  private var currentVideoPath: String?
  private var currentVideoTitle: String = ""
  private var activeEntryID: UUID?
  private var pendingTranslations = Set<UUID>()

  init(mainWindow: MainWindowController) {
    self.mainWindow = mainWindow
    self.player = mainWindow.player
    super.init()
    overlay.delegate = self
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - Setup

  func setup() {
    guard !isAttached, let mainWindow = mainWindow, let cv = mainWindow.window?.contentView else { return }
    isAttached = true

    cv.addSubview(overlay, positioned: .above, relativeTo: mainWindow.videoViewContainer)
    NSLayoutConstraint.activate([
      overlay.leadingAnchor.constraint(equalTo: mainWindow.videoViewContainer.leadingAnchor),
      overlay.trailingAnchor.constraint(equalTo: mainWindow.videoViewContainer.trailingAnchor),
      overlay.topAnchor.constraint(equalTo: mainWindow.videoViewContainer.topAnchor),
      overlay.bottomAnchor.constraint(equalTo: mainWindow.videoViewContainer.bottomAnchor)
    ])

    player.observe(.iinaSubTextChanged) { [weak self] _ in
      self?.subTextChanged()
    }
    player.observe(.iinaFileLoaded) { [weak self] _ in
      self?.fileLoaded()
    }
    player.observe(.iinaSubVisibilityChanged) { [weak self] _ in
      self?.subVisibilityChanged()
    }
    NotificationCenter.default.addObserver(self, selector: #selector(sessionUpdated(_:)),
                                           name: .iinaLearningSessionUpdated, object: nil)

    overlay.setLearningEnabled(false)
    if let url = player.info.currentURL {
      updateCurrentVideo(url)
      if overlay.isLearningEnabled == false, LearningPreferences.isEnabledByDefault {
        setEnabled(true)
      }
    } else if LearningPreferences.isEnabledByDefault {
      setEnabled(true)
    }
  }

  var isEnabled: Bool {
    overlay.isLearningEnabled
  }

  func setEnabled(_ enabled: Bool) {
    guard isAttached, overlay.isLearningEnabled != enabled else { return }
    LearningPreferences.isEnabledByDefault = enabled

    if enabled {
      wasNativeSubVisible = player.mpv.getFlag(MPVOption.Subtitles.subVisibility)
      didHideNativeSubtitles = true
      player.mpv.setFlag(MPVOption.Subtitles.subVisibility, false)
      overlay.setLearningEnabled(true)
      if currentVideoPath == nil, let url = player.info.currentURL {
        updateCurrentVideo(url)
      }
      overlay.subtitleText = player.currentSubtitleText
      if let session = currentSession() {
        overlay.markedWords = session.markedWords
      }
    } else {
      activeEntryID = nil
      overlay.hidePopup()
      overlay.setLearningEnabled(false)
      overlay.subtitleText = ""
      overlay.markedWords = []
      if didHideNativeSubtitles {
        didHideNativeSubtitles = false
        player.mpv.setFlag(MPVOption.Subtitles.subVisibility, wasNativeSubVisible)
      }
    }
  }

  func toggle() {
    setEnabled(!overlay.isLearningEnabled)
  }

  // MARK: - Player events

  private func subTextChanged() {
    guard overlay.isLearningEnabled else { return }
    overlay.subtitleText = player.currentSubtitleText
  }

  private func subVisibilityChanged() {
    // Keep mpv's native subtitles hidden while our interactive overlay is active,
    // otherwise the same subtitle would be displayed twice.
    guard overlay.isLearningEnabled, didHideNativeSubtitles, player.info.isSubVisible else { return }
    player.mpv.setFlag(MPVOption.Subtitles.subVisibility, false)
  }

  private func fileLoaded() {
    guard let url = player.info.currentURL else {
      currentVideoPath = nil
      currentVideoTitle = ""
      activeEntryID = nil
      overlay.hidePopup()
      overlay.subtitleText = ""
      overlay.markedWords = []
      return
    }
    updateCurrentVideo(url)
  }

  private func updateCurrentVideo(_ url: URL) {
    let path = Self.videoKey(for: url)
    currentVideoPath = path
    let fallbackTitle = url.lastPathComponent
    let mediaTitle = player.mpv?.getString(MPVProperty.mediaTitle)?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let mediaTitle = mediaTitle, !mediaTitle.isEmpty, mediaTitle != fallbackTitle {
      currentVideoTitle = mediaTitle
    } else {
      currentVideoTitle = fallbackTitle
    }
    activeEntryID = nil
    overlay.hidePopup()
    if overlay.isLearningEnabled {
      let session = LearningStore.shared.session(forPath: path, title: currentVideoTitle)
      overlay.subtitleText = player.currentSubtitleText
      overlay.markedWords = session.markedWords
    } else {
      overlay.subtitleText = ""
    }
  }

  private static func videoKey(for url: URL) -> String {
    return url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
  }

  private func ensureVideoPath() -> String? {
    if let path = currentVideoPath { return path }
    fileLoaded()
    return currentVideoPath
  }

  private func currentSession() -> LearningSession? {
    guard let path = currentVideoPath else { return nil }
    return LearningStore.shared.session(forPath: path, title: currentVideoTitle)
  }

  private func currentSourceLanguage() -> String? {
    guard let raw = player.info.currentTrack(.sub)?.lang, !raw.isEmpty else { return nil }
    let code = LearningPreferences.languageCode(raw)
    if code == "auto" || code == "und" || code == "unknown" { return nil }
    return code
  }

  // MARK: - Word clicks

  func learningOverlay(_ overlay: LearningOverlayView, didClickWord word: String) {
    guard let path = ensureVideoPath() else { return }
    let sentence = LearningModels.flatten(LearningModels.cleanSubtitleText(player.currentSubtitleText))
    guard !sentence.isEmpty else { return }
    let normalized = LearningModels.normalize(word)
    guard !normalized.isEmpty else { return }

    let timestamp = player.mpv.getDouble(MPVProperty.timePos)
    var session = LearningStore.shared.session(forPath: path, title: currentVideoTitle)

    if let existing = session.entry(word: word, sentence: sentence) {
      activeEntryID = existing.id
      overlay.markedWords = session.markedWords
      if existing.hasTranslation {
        showPopup(for: existing, state: .loaded)
      } else {
        showPopup(for: existing, state: .loading)
        requestTranslation(for: existing)
      }
      return
    }

    let entry = LearningEntry(word: word, normalizedWord: normalized, sentence: sentence, timestamp: timestamp)
    session.entries.append(entry)
    activeEntryID = entry.id
    LearningStore.shared.save(session)
    overlay.markedWords = session.markedWords
    showPopup(for: entry, state: .loading)
    requestTranslation(for: entry)
  }

  func learningOverlayDidRequestClosePopup(_ overlay: LearningOverlayView) {
    activeEntryID = nil
  }

  func learningOverlayDidRequestRemoveEntry(_ overlay: LearningOverlayView) {
    guard let id = activeEntryID, let path = currentVideoPath else { return }
    var session = LearningStore.shared.session(forPath: path, title: currentVideoTitle)
    session.entries.removeAll { $0.id == id }
    activeEntryID = nil
    LearningStore.shared.save(session)
  }

  @objc private func sessionUpdated(_ notification: Notification) {
    guard let session = notification.object as? LearningSession, session.videoPath == currentVideoPath else { return }
    overlay.markedWords = session.markedWords

    guard let id = activeEntryID else { return }
    if let entry = session.entry(id: id) {
      if overlay.isPopupVisible, entry.hasTranslation {
        showPopup(for: entry, state: .loaded)
      }
    } else {
      activeEntryID = nil
      overlay.hidePopup()
    }
  }

  private func showPopup(for entry: LearningEntry, state: LookupPopupState) {
    let content = LookupPopupContent(
      word: entry.word,
      phonetic: entry.phonetic,
      partOfSpeech: entry.partOfSpeech,
      translation: entry.translation,
      contextualMeaning: entry.contextualMeaning,
      contextTranslation: entry.contextTranslation,
      sentence: entry.sentence,
      timestamp: entry.timestamp,
      isSaved: true,
      state: state
    )
    overlay.showPopup(content: content)
  }

  private func requestTranslation(for entry: LearningEntry) {
    let id = entry.id
    guard let path = currentVideoPath, pendingTranslations.insert(id).inserted else { return }
    let title = currentVideoTitle
    let source = currentSourceLanguage()
    TranslationService.shared.translate(word: entry.word, sentence: entry.sentence, sourceLanguage: source) { [weak self] result in
      self?.pendingTranslations.remove(id)
      var session = LearningStore.shared.session(forPath: path, title: title)
      guard let index = session.entries.firstIndex(where: { $0.id == id }) else { return }

      switch result {
      case .success(let translation):
        let hasAnything = !(translation.translation ?? "").isEmpty || !(translation.contextTranslation ?? "").isEmpty || !(translation.contextualMeaning ?? "").isEmpty
        guard hasAnything else {
          self?.showFailure(for: entry, message: "Пустой ответ переводчика")
          return
        }
        session.entries[index].translation = translation.translation ?? session.entries[index].translation
        session.entries[index].contextualMeaning = translation.contextualMeaning ?? session.entries[index].contextualMeaning
        session.entries[index].contextTranslation = translation.contextTranslation ?? session.entries[index].contextTranslation
        session.entries[index].partOfSpeech = translation.partOfSpeech ?? session.entries[index].partOfSpeech
        session.entries[index].phonetic = translation.phonetic ?? session.entries[index].phonetic
        session.entries[index].provider = translation.provider
        LearningStore.shared.save(session)

      case .failure(let error):
        self?.showFailure(for: entry, message: error.localizedDescription)
      }
    }
  }

  private func showFailure(for entry: LearningEntry, message: String) {
    guard activeEntryID == entry.id, overlay.isPopupVisible else { return }
    let content = LookupPopupContent(
      word: entry.word,
      phonetic: entry.phonetic,
      partOfSpeech: entry.partOfSpeech,
      translation: entry.translation,
      contextualMeaning: entry.contextualMeaning,
      contextTranslation: entry.contextTranslation,
      sentence: entry.sentence,
      timestamp: entry.timestamp,
      isSaved: true,
      state: .failed(message)
    )
    overlay.showPopup(content: content)
  }

  // MARK: - Menu actions

  func showSavedWordsWindow() {
    guard let path = ensureVideoPath() else { return }
    AppDelegate.shared.showLearningWordsWindow(forPath: path)
  }

  func exportMarkdown() {
    guard let session = currentSession() else { return }
    let filename = LearningExporter.suggestedFilename(for: session, ext: "md")
    Utility.quickSavePanel(title: "Экспорт в Markdown", filename: filename, types: ["md"],
                           sheetWindow: mainWindow?.window) { [weak self] url in
      do {
        try LearningExporter.markdown(for: session).write(to: url, atomically: true, encoding: .utf8)
      } catch {
        self?.presentError(title: "Не удалось сохранить файл", message: error.localizedDescription)
      }
    }
  }

  func exportJSON() {
    guard let session = currentSession() else { return }
    let filename = LearningExporter.suggestedFilename(for: session, ext: "json")
    Utility.quickSavePanel(title: "Экспорт в JSON", filename: filename, types: ["json"],
                           sheetWindow: mainWindow?.window) { [weak self] url in
      do {
        try LearningExporter.jsonData(for: session).write(to: url, options: .atomic)
      } catch {
        self?.presentError(title: "Не удалось сохранить файл", message: error.localizedDescription)
      }
    }
  }

  func clearSavedWords() {
    guard let path = ensureVideoPath() else { return }
    let alert = NSAlert()
    alert.messageText = "Очистить сохранённые слова?"
    alert.informativeText = "Все сохранённые слова для этого видео будут удалены."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Очистить")
    alert.addButton(withTitle: "Отмена")
    let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard response == .alertFirstButtonReturn else { return }
      self?.activeEntryID = nil
      self?.overlay.hidePopup()
      LearningStore.shared.clear(path: path)
    }
    if let window = mainWindow?.window {
      alert.beginSheetModal(for: window, completionHandler: handler)
    } else {
      handler(alert.runModal())
    }
  }

  private func presentError(title: String, message: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "OK")
    if let window = mainWindow?.window {
      alert.beginSheetModal(for: window, completionHandler: nil)
    } else {
      alert.runModal()
    }
  }
}
