//
//  LearningSessionWindowController.swift
//  iina
//
//  Window listing all saved words for the current video with translations and context.
//

import Cocoa

final class LearningSessionWindowController: NSWindowController, NSWindowDelegate {

  private var currentPath: String?

  private let titleLabel = NSTextField(labelWithString: "Сохранённые слова")
  private let subtitleLabel = NSTextField(labelWithString: "")
  private let countLabel = NSTextField(labelWithString: "")
  private let scrollView = NSScrollView()
  private let documentView = FlippedView()
  private let cardsStack = NSStackView()
  private let exportMarkdownButton = NSButton(title: "Экспорт в Markdown", target: nil, action: nil)
  private let exportJSONButton = NSButton(title: "Экспорт в JSON", target: nil, action: nil)
  private let clearButton = NSButton(title: "Очистить…", target: nil, action: nil)

  init() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    window.title = "Словарь видео"
    window.minSize = NSSize(width: 620, height: 380)
    window.setFrameAutosaveName("LearningSessionWindow")
    window.center()
    super.init(window: window)
    window.delegate = self
    setupUI()
    NotificationCenter.default.addObserver(self, selector: #selector(sessionUpdated(_:)),
                                           name: .iinaLearningSessionUpdated, object: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  private func setupUI() {
    guard let contentView = window?.contentView else { return }

    titleLabel.font = .systemFont(ofSize: 24, weight: .semibold)
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
    subtitleLabel.textColor = .secondaryLabelColor
    countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    countLabel.textColor = .secondaryLabelColor
    countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let headerStack = NSStackView(views: [subtitleLabel, titleLabel])
    headerStack.orientation = .vertical
    headerStack.alignment = .leading
    headerStack.spacing = 4
    headerStack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(headerStack)
    countLabel.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(countLabel)

    let footer = NSVisualEffectView()
    footer.material = .headerView
    footer.blendingMode = .withinWindow
    footer.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(footer)
    let separator = NSBox()
    separator.boxType = .separator
    separator.translatesAutoresizingMaskIntoConstraints = false
    footer.addSubview(separator)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.contentView = FlippedClipView()
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.contentView.drawsBackground = false
    contentView.addSubview(scrollView)

    documentView.translatesAutoresizingMaskIntoConstraints = true
    documentView.autoresizingMask = []
    scrollView.documentView = documentView
    scrollView.contentView.postsBoundsChangedNotifications = false

    cardsStack.orientation = .vertical
    cardsStack.alignment = .leading
    cardsStack.spacing = 12
    cardsStack.translatesAutoresizingMaskIntoConstraints = false
    documentView.addSubview(cardsStack)

    NSLayoutConstraint.activate([
      headerStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 22),
      headerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
      headerStack.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -16),
      countLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
      countLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

      scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 14),
      scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

      cardsStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 4),
      cardsStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 24),
      cardsStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -24),
      footer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      footer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      footer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      footer.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
      separator.topAnchor.constraint(equalTo: footer.topAnchor),
      separator.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: footer.trailingAnchor)
    ])

    [exportMarkdownButton, exportJSONButton, clearButton].forEach {
      $0.bezelStyle = .rounded
      $0.translatesAutoresizingMaskIntoConstraints = false
      $0.target = self
      footer.addSubview($0)
    }
    exportMarkdownButton.action = #selector(exportMarkdown(_:))
    exportJSONButton.action = #selector(exportJSON(_:))
    clearButton.action = #selector(clearWords(_:))
    clearButton.contentTintColor = .systemRed

    NSLayoutConstraint.activate([
      exportMarkdownButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 24),
      exportMarkdownButton.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -12),
      exportJSONButton.leadingAnchor.constraint(equalTo: exportMarkdownButton.trailingAnchor, constant: 8),
      exportJSONButton.centerYAnchor.constraint(equalTo: exportMarkdownButton.centerYAnchor),
      clearButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -24),
      clearButton.centerYAnchor.constraint(equalTo: exportMarkdownButton.centerYAnchor),
      exportMarkdownButton.topAnchor.constraint(equalTo: footer.topAnchor, constant: 12)
    ])
  }

  // MARK: - Data

  func show(forPath path: String) {
    let resetScroll = currentPath != path
    currentPath = path
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    window?.layoutIfNeeded()
    scrollView.layoutSubtreeIfNeeded()
    reloadUI(resetScroll: resetScroll)
  }

  private func session() -> LearningSession? {
    guard let path = currentPath else { return nil }
    let fallbackTitle: String
    if let url = URL(string: path), !url.isFileURL {
      fallbackTitle = url.lastPathComponent
    } else {
      fallbackTitle = URL(fileURLWithPath: path).lastPathComponent
    }
    return LearningStore.shared.session(forPath: path, title: fallbackTitle)
  }

  private func reloadUI(resetScroll: Bool = false) {
    let previousOffset = resetScroll ? 0 : scrollView.contentView.bounds.minY
    cardsStack.arrangedSubviews.forEach { view in
      cardsStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }

    let visibleWidth = max(320, scrollView.contentSize.width > 0 ? scrollView.contentSize.width : ((window?.contentView?.bounds.width ?? 860)))
    let visibleHeight = scrollerHeight()
    documentView.frame = NSRect(x: 0, y: 0, width: visibleWidth, height: visibleHeight)

    defer {
      window?.layoutIfNeeded()
      cardsStack.layoutSubtreeIfNeeded()
      let neededHeight = cardsStack.fittingSize.height + 20
      documentView.frame = NSRect(x: 0, y: 0, width: visibleWidth, height: max(visibleHeight, neededHeight))
      scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(previousOffset, max(0, neededHeight - visibleHeight))))
      scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    guard let session = session() else {
      titleLabel.stringValue = "Сохранённые слова"
      subtitleLabel.stringValue = ""
      return
    }

    titleLabel.stringValue = session.videoTitle
    titleLabel.toolTip = session.videoTitle
    subtitleLabel.stringValue = "Сохранённые слова"
    let sorted = session.entries.sorted { $0.timestamp < $1.timestamp }
    countLabel.stringValue = sorted.isEmpty ? "" : "Всего: \(sorted.count)"

    exportMarkdownButton.isEnabled = !sorted.isEmpty
    exportJSONButton.isEnabled = !sorted.isEmpty
    clearButton.isEnabled = !sorted.isEmpty

    if sorted.isEmpty {
      let empty = NSTextField(wrappingLabelWithString: "Нажмите на слово в субтитрах в режиме изучения языка, чтобы сохранить его вместе с фразой.")
      empty.font = .systemFont(ofSize: 13)
      empty.textColor = .secondaryLabelColor
      empty.alignment = .center
      empty.translatesAutoresizingMaskIntoConstraints = false
      let container = NSView()
      container.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(empty)
      NSLayoutConstraint.activate([
        empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        empty.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        empty.widthAnchor.constraint(equalToConstant: 350),
        container.heightAnchor.constraint(equalToConstant: 180),
        container.widthAnchor.constraint(equalTo: cardsStack.widthAnchor)
      ])
      cardsStack.addArrangedSubview(container)
      return
    }

    let width = max(320, visibleWidth - 48)
    for entry in sorted {
      let id = entry.id
      let path = session.videoPath
      let card = LearningEntryCardView(entry: entry, contentWidth: width) {
        LearningStore.shared.removeEntry(id: id, fromPath: path)
      }
      card.translatesAutoresizingMaskIntoConstraints = false
      cardsStack.addArrangedSubview(card)
      card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
    }
  }

  @objc private func sessionUpdated(_ notification: Notification) {
    guard let session = notification.object as? LearningSession, session.videoPath == currentPath else { return }
    reloadUI()
  }

  private func scrollerHeight() -> CGFloat {
    let height = scrollView.contentSize.height
    return height > 60 ? height : 420
  }

  func windowDidResize(_ notification: Notification) {
    reloadUI()
  }

  // MARK: - Actions

  @objc private func exportMarkdown(_ sender: Any?) {
    guard let session = session() else { return }
    Utility.quickSavePanel(title: "Экспорт в Markdown",
                           filename: LearningExporter.suggestedFilename(for: session, ext: "md"),
                           types: ["md"], sheetWindow: window) { [weak self] url in
      do {
        try LearningExporter.markdown(for: session).write(to: url, atomically: true, encoding: .utf8)
      } catch {
        self?.presentError(title: "Не удалось сохранить файл", message: error.localizedDescription)
      }
    }
  }

  @objc private func exportJSON(_ sender: Any?) {
    guard let session = session() else { return }
    Utility.quickSavePanel(title: "Экспорт в JSON",
                           filename: LearningExporter.suggestedFilename(for: session, ext: "json"),
                           types: ["json"], sheetWindow: window) { [weak self] url in
      do {
        try LearningExporter.jsonData(for: session).write(to: url, options: .atomic)
      } catch {
        self?.presentError(title: "Не удалось сохранить файл", message: error.localizedDescription)
      }
    }
  }

  @objc private func clearWords(_ sender: Any?) {
    guard let path = currentPath else { return }
    let alert = NSAlert()
    alert.messageText = "Очистить сохранённые слова?"
    alert.informativeText = "Все сохранённые слова для этого видео будут удалены."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Очистить")
    alert.addButton(withTitle: "Отмена")
    let handler: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .alertFirstButtonReturn else { return }
      LearningStore.shared.clear(path: path)
    }
    if let window = window {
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
    if let window = window {
      alert.beginSheetModal(for: window, completionHandler: nil)
    } else {
      alert.runModal()
    }
  }
}

// MARK: - Flipped clip view

private final class FlippedClipView: NSClipView {
  override var isFlipped: Bool { true }
}

// MARK: - Entry card

private final class LearningEntryCardView: NSView {
  private let onRemove: () -> Void

  override var wantsUpdateLayer: Bool { true }

  init(entry: LearningEntry, contentWidth: CGFloat, onRemove: @escaping () -> Void) {
    self.onRemove = onRemove
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 10

    let textWidth = max(200, contentWidth - 36)

    let heading = NSMutableAttributedString()
    heading.append(NSAttributedString(string: entry.word, attributes: [
      .font: NSFont.systemFont(ofSize: 19, weight: .semibold),
      .foregroundColor: NSColor.labelColor
    ]))
    if let phonetic = entry.phonetic, !phonetic.isEmpty {
      heading.append(NSAttributedString(string: "  \(phonetic)", attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor
      ]))
    }
    if let translation = entry.translation, !translation.isEmpty {
      heading.append(NSAttributedString(string: "    \(translation)", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor.controlAccentColor
      ]))
    }
    let removeLabel = "Удалить «\(entry.word)»"
    let removeButton = NSButton(title: "Удалить", target: self, action: #selector(removeEntry))
    if let icon = NSImage(systemSymbolName: "trash", accessibilityDescription: removeLabel) {
      removeButton.image = icon
      removeButton.imagePosition = .imageOnly
    }
    removeButton.bezelStyle = .inline
    removeButton.toolTip = removeLabel
    removeButton.setAccessibilityLabel(removeLabel)
    removeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

    let headingLabel = makeLabel(attributed: heading, width: textWidth - removeButton.fittingSize.width - 12)
    let header = NSStackView(views: [headingLabel, removeButton])
    header.orientation = .horizontal
    header.alignment = .top
    header.spacing = 12

    let sentence = NSMutableAttributedString(string: entry.sentence, attributes: [
      .font: NSFont.systemFont(ofSize: 15),
      .foregroundColor: NSColor.labelColor
    ])
    for token in LearningOverlayView.tokenize(entry.sentence) where token.normalized == entry.normalizedWord {
      sentence.addAttributes([
        .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
        .foregroundColor: NSColor.controlAccentColor
      ], range: token.range)
    }
    let sentenceLabel = makeLabel(attributed: sentence, width: textWidth)
    var views: [NSView] = [header, sentenceLabel]

    if let contextTranslation = entry.contextTranslation, !contextTranslation.isEmpty {
      let attr = NSAttributedString(string: contextTranslation, attributes: [
        .font: NSFont.systemFont(ofSize: 14),
        .foregroundColor: NSColor.secondaryLabelColor
      ])
      views.append(makeLabel(attributed: attr, width: textWidth))
    }
    if let meaning = entry.contextualMeaning, !meaning.isEmpty {
      let attr = NSAttributedString(string: meaning, attributes: [
        .font: NSFont.systemFont(ofSize: 13),
        .foregroundColor: NSColor.secondaryLabelColor
      ])
      views.append(makeLabel(attributed: attr, width: textWidth))
    }

    let metaParts: [String] = [
      entry.formattedTimestamp,
      entry.partOfSpeech
    ].compactMap { $0 }
    let metaLabel = NSTextField(labelWithString: metaParts.joined(separator: "  ·  "))
    metaLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    metaLabel.textColor = .secondaryLabelColor
    views.append(metaLabel)

    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 5
    stack.setCustomSpacing(10, after: header)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 15),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -15),
      header.widthAnchor.constraint(equalTo: stack.widthAnchor)
    ])
  }

  @objc private func removeEntry() {
    onRemove()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func makeLabel(attributed: NSAttributedString, width: CGFloat) -> NSTextField {
    let label = NSTextField(labelWithAttributedString: attributed)
    label.isSelectable = true
    label.maximumNumberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.preferredMaxLayoutWidth = width
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
  }

  override func updateLayer() {
    super.updateLayer()
    layer?.cornerRadius = 12
    layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    layer?.borderWidth = 1
    layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
  }
}
