//
//  LearningOverlayView.swift
//  iina
//
//  Interactive subtitle overlay: draws the current subtitle with clickable words,
//  highlights selected words and shows a translation popup.
//

import Cocoa

protocol LearningOverlayDelegate: AnyObject {
  func learningOverlay(_ overlay: LearningOverlayView, didClickWord word: String)
  func learningOverlayDidRequestClosePopup(_ overlay: LearningOverlayView)
  func learningOverlayDidRequestRemoveEntry(_ overlay: LearningOverlayView)
}

enum LookupPopupState {
  case loading
  case loaded
  case failed(String)
}

struct LookupPopupContent {
  var word: String
  var phonetic: String?
  var partOfSpeech: String?
  var translation: String?
  var contextualMeaning: String?
  var contextTranslation: String?
  var sentence: String
  var timestamp: Double
  var isSaved: Bool
  var state: LookupPopupState
}

final class LearningOverlayView: NSView {

  struct WordToken {
    let word: String
    let normalized: String
    let range: NSRange
  }

  weak var delegate: LearningOverlayDelegate?

  private(set) var isLearningEnabled = false

  var subtitleText: String = "" {
    didSet {
      if subtitleText != oldValue {
        rebuildLayout()
      }
    }
  }

  var markedWords: Set<String> = [] {
    didSet {
      if markedWords != oldValue {
        rebuildLayout()
      }
    }
  }

  private(set) var highlightedWord: String?

  private var popup: LookupPopupView?
  private var popupAnchorRect: NSRect = .zero

  private let textStorage = NSTextStorage()
  private let layoutManager = NSLayoutManager()
  private let textContainer = NSTextContainer(size: .zero)

  private var wordTokens: [WordToken] = []
  private var wordRects: [(token: WordToken, rect: NSRect)] = []
  private var backdropRect: NSRect = .zero
  private var textDrawOrigin: NSPoint = .zero
  private var lastLayoutSize: NSSize = .zero

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    translatesAutoresizingMaskIntoConstraints = false
    textContainer.lineFragmentPadding = 0
    textContainer.maximumNumberOfLines = 0
    layoutManager.addTextContainer(textContainer)
    textStorage.addLayoutManager(layoutManager)
    isHidden = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // MARK: - Enable / disable

  func setLearningEnabled(_ enabled: Bool) {
    isLearningEnabled = enabled
    isHidden = !enabled
    if !enabled {
      hidePopup(notifyDelegate: false)
    }
    rebuildLayout()
  }

  // MARK: - Hit testing

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard isLearningEnabled, !isHidden else { return nil }
    let local = convert(point, from: superview)
    guard bounds.contains(local) else { return nil }
    if let popup = popup, popup.frame.contains(local) {
      return popup.hitTest(local) ?? popup
    }
    if wordToken(at: local) != nil {
      return self
    }
    return nil
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    return true
  }

  override func mouseDown(with event: NSEvent) {
    guard isLearningEnabled else { return }
    let local = convert(event.locationInWindow, from: nil)
    guard let token = wordToken(at: local) else { return }
    highlightedWord = token.normalized
    popupAnchorRect = rect(for: token) ?? .zero
    rebuildLayout()
    delegate?.learningOverlay(self, didClickWord: token.word)
  }

  private func wordToken(at point: NSPoint) -> WordToken? {
    for item in wordRects {
      if item.rect.contains(point) {
        return item.token
      }
    }
    return nil
  }

  private func rect(for token: WordToken) -> NSRect? {
    wordRects.first { $0.token.range == token.range }?.rect
  }

  // MARK: - Layout

  override func layout() {
    super.layout()
    if bounds.size != lastLayoutSize {
      lastLayoutSize = bounds.size
      rebuildLayout()
    }
  }

  private func baseFontSize() -> CGFloat {
    let scale = max(0.5, min(2.0, CGFloat(Preference.float(for: .subTextSize)) / 55.0))
    return max(18, min(72, bounds.height * 0.052 * scale))
  }

  private func makeAttributedString(alignment: NSTextAlignment, fontSize: CGFloat) -> NSMutableAttributedString {
    let cleaned = LearningModels.cleanSubtitleText(subtitleText)
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.lineSpacing = 3

    let prefFontName = Preference.string(for: .subTextFont) ?? ""
    let baseFont: NSFont
    if !prefFontName.isEmpty, !prefFontName.contains("sans-serif"), !prefFontName.contains("monospace"),
       let custom = NSFont(name: prefFontName, size: fontSize) {
      baseFont = custom
    } else {
      baseFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)
    }
    let boldFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)

    let prefColor = Preference.string(for: .subTextColorString).flatMap { NSColor(mpvColorString: $0) } ?? .white
    let textColor = prefColor.withAlphaComponent(max(0.85, prefColor.alphaComponent))

    let attributed = NSMutableAttributedString(string: cleaned, attributes: [
      .font: baseFont,
      .foregroundColor: textColor,
      .paragraphStyle: paragraph
    ])
    let nsString = cleaned as NSString
    for token in wordTokens {
      guard token.range.location != NSNotFound, token.range.location + token.range.length <= nsString.length else { continue }
      if highlightedWord == token.normalized {
        attributed.addAttributes([
          .foregroundColor: NSColor.systemYellow,
          .font: boldFont,
          .underlineStyle: NSUnderlineStyle.thick.rawValue,
          .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.16)
        ], range: token.range)
      } else if markedWords.contains(token.normalized) {
        attributed.addAttributes([
          .foregroundColor: NSColor.systemYellow,
          .font: boldFont,
          .underlineStyle: NSUnderlineStyle.single.rawValue
        ], range: token.range)
      }
    }
    return attributed
  }

  private func rebuildLayout() {
    let cleaned = LearningModels.cleanSubtitleText(subtitleText)
    wordTokens = LearningOverlayView.tokenize(cleaned)
    wordRects = []
    backdropRect = .zero

    guard isLearningEnabled, !cleaned.isEmpty, bounds.width > 40, bounds.height > 40 else {
      textStorage.setAttributedString(NSAttributedString())
      needsDisplay = true
      return
    }

    let fontSize = baseFontSize()
    let maxTextWidth = max(120, bounds.width * 0.88 - 28)

    // Pass 1: find the width of the widest laid out line.
    textContainer.size = NSSize(width: maxTextWidth, height: 10000)
    textStorage.setAttributedString(makeAttributedString(alignment: .left, fontSize: fontSize))
    layoutManager.ensureLayout(for: textContainer)
    let firstUsed = layoutManager.usedRect(for: textContainer)
    let tightWidth = max(1, min(maxTextWidth, ceil(firstUsed.width) + 1))

    // Pass 2: center each line inside the tight block.
    textContainer.size = NSSize(width: tightWidth, height: 10000)
    textStorage.setAttributedString(makeAttributedString(alignment: .center, fontSize: fontSize))
    layoutManager.ensureLayout(for: textContainer)
    let used = layoutManager.usedRect(for: textContainer)

    let horizontalPadding: CGFloat = 14
    let verticalPadding: CGFloat = 8
    let blockWidth = min(bounds.width - 16, ceil(used.width) + horizontalPadding * 2)
    let blockHeight = ceil(used.height) + verticalPadding * 2

    let subPos = CGFloat(max(0, min(100, Preference.float(for: .subPos))))
    let bottomMargin = max(16, 30 + (100 - subPos) * 3.5)
    let blockX = (bounds.width - blockWidth) / 2
    let blockY = max(8, bounds.height - bottomMargin - blockHeight)

    backdropRect = NSRect(x: blockX, y: blockY, width: blockWidth, height: blockHeight)
    textDrawOrigin = NSPoint(x: blockX + horizontalPadding - used.minX, y: blockY + verticalPadding - used.minY)

    for token in wordTokens {
      let glyphRange = layoutManager.glyphRange(forCharacterRange: token.range, actualCharacterRange: nil)
      var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
      rect.origin.x += textDrawOrigin.x
      rect.origin.y += textDrawOrigin.y
      rect = rect.insetBy(dx: -4, dy: -3)
      wordRects.append((token, rect))
    }

    if let popup = popup {
      var frame = popup.frame
      frame.origin.x = max(8, min(bounds.width - frame.width - 8, frame.origin.x))
      frame.origin.y = max(8, min(bounds.height - frame.height - 8, frame.origin.y))
      popup.frame = frame
    }

    needsDisplay = true
  }

  static func tokenize(_ text: String) -> [WordToken] {
    guard !text.isEmpty else { return [] }
    let nsString = text as NSString
    let pattern = "[\\p{L}\\p{M}\\p{N}]+(?:['’\\-][\\p{L}\\p{M}\\p{N}]+)*"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
    return regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsString.length)).compactMap { match in
      let word = nsString.substring(with: match.range)
      let normalized = LearningModels.normalize(word)
      guard !normalized.isEmpty else { return nil }
      return WordToken(word: word, normalized: normalized, range: match.range)
    }
  }

  // MARK: - Drawing

  override func draw(_ dirtyRect: NSRect) {
    guard isLearningEnabled, !wordTokens.isEmpty, backdropRect.width > 0 else { return }
    let path = NSBezierPath(roundedRect: backdropRect, xRadius: 10, yRadius: 10)
    NSColor(calibratedWhite: 0.0, alpha: 0.66).setFill()
    path.fill()
    NSColor(calibratedWhite: 1.0, alpha: 0.08).setStroke()
    path.lineWidth = 1
    path.stroke()

    let glyphRange = layoutManager.glyphRange(for: textContainer)
    layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: textDrawOrigin)
  }

  // MARK: - Popup

  func showPopup(content: LookupPopupContent) {
    let width = min(LearningPreferences.popupWidth, max(280, bounds.width - 24))
    let popupView: LookupPopupView
    if let existing = popup {
      popupView = existing
    } else {
      popupView = LookupPopupView()
      popupView.onClose = { [weak self] in
        guard let self = self else { return }
        self.hidePopup(notifyDelegate: false)
        self.delegate?.learningOverlayDidRequestClosePopup(self)
      }
      popupView.onRemove = { [weak self] in
        guard let self = self else { return }
        self.hidePopup(notifyDelegate: false)
        self.delegate?.learningOverlayDidRequestRemoveEntry(self)
      }
      addSubview(popupView)
      popup = popupView
    }
    popupView.content = content
    let size = popupView.preferredSize(forWidth: width)

    var origin = NSPoint(x: popupAnchorRect.midX - size.width / 2,
                         y: popupAnchorRect.minY - size.height - 12)
    if origin.y < 8 {
      origin.y = popupAnchorRect.maxY + 12
    }
    if origin.y + size.height > bounds.height - 8 {
      origin.y = max(8, bounds.height - size.height - 8)
    }
    origin.x = max(8, min(bounds.width - size.width - 8, origin.x))
    popupView.frame = NSRect(origin: origin, size: size)
    popupView.needsDisplay = true
  }

  func hidePopup(notifyDelegate: Bool = false) {
    popup?.removeFromSuperview()
    popup = nil
    if highlightedWord != nil {
      highlightedWord = nil
      rebuildLayout()
    }
    if notifyDelegate {
      delegate?.learningOverlayDidRequestClosePopup(self)
    }
  }

  var isPopupVisible: Bool {
    popup != nil
  }
}

// MARK: - Translation popup

final class LookupPopupView: NSView {

  var content: LookupPopupContent?
  var onClose: (() -> Void)?
  var onRemove: (() -> Void)?

  private var textElements: [(attributed: NSAttributedString, rect: NSRect)] = []
  private var closeRect: NSRect = .zero
  private var removeRect: NSRect = .zero
  private var removeTitle: NSAttributedString?
  private var computedWidth: CGFloat = LearningPreferences.popupWidth
  private var computedHeight: CGFloat = 80

  private let padding: CGFloat = 16
  private let cardRadius: CGFloat = 12

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.shadowColor = NSColor.black.cgColor
    layer?.shadowOpacity = 0.45
    layer?.shadowRadius = 14
    layer?.shadowOffset = CGSize(width: 0, height: 6)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    return true
  }

  private func color(_ white: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    return NSColor(calibratedWhite: white, alpha: alpha)
  }

  private func attributed(_ string: String, font: NSFont, color: NSColor,
                          kern: CGFloat = 0, italic: Bool = false,
                          lineSpacing: CGFloat = 2, alignment: NSTextAlignment = .left) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.lineSpacing = lineSpacing
    var attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: color,
      .paragraphStyle: paragraph
    ]
    if kern != 0 {
      attrs[.kern] = kern
    }
    if italic {
      attrs[.obliqueness] = 0.18
    }
    return NSAttributedString(string: string, attributes: attrs)
  }

  private func height(for attributed: NSAttributedString, width: CGFloat) -> CGFloat {
    let bound = attributed.boundingRect(with: NSSize(width: width, height: 10000),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading])
    return ceil(bound.height)
  }

  /// Computes layout for the given width and returns the preferred view size.
  func preferredSize(forWidth width: CGFloat) -> NSSize {
    computedWidth = width
    computeLayout()
    return NSSize(width: width, height: computedHeight)
  }

  private func addText(_ attr: NSAttributedString, x: CGFloat, y: inout CGFloat, width: CGFloat, spacingAfter: CGFloat) {
    let h = height(for: attr, width: width)
    textElements.append((attr, NSRect(x: x, y: y, width: width, height: h)))
    y += h + spacingAfter
  }

  private func computeLayout() {
    textElements = []
    closeRect = .zero
    removeRect = .zero
    removeTitle = nil

    guard let content = content else {
      computedHeight = 80
      return
    }

    let width = computedWidth
    let innerWidth = width - padding * 2
    var y = padding - 1

    // Header: word + close button
    let wordFont = NSFont.systemFont(ofSize: 17, weight: .bold)
    let wordAttr = attributed(content.word, font: wordFont, color: color(1, 0.97))
    let wordWidth = innerWidth - 26
    let wordHeight = height(for: wordAttr, width: wordWidth)
    textElements.append((wordAttr, NSRect(x: padding, y: y, width: wordWidth, height: wordHeight)))

    let closeFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    let closeAttr = attributed("✕", font: closeFont, color: color(0.72), alignment: .center)
    closeRect = NSRect(x: width - padding - 24, y: y - 3, width: 24, height: 24)
    textElements.append((closeAttr, NSRect(x: closeRect.minX, y: closeRect.minY + 4, width: 24, height: 18)))
    y += max(wordHeight, 24) + 2

    // Phonetic + part of speech
    var metaParts: [String] = []
    if let phonetic = content.phonetic, !phonetic.isEmpty { metaParts.append(phonetic) }
    if let pos = content.partOfSpeech, !pos.isEmpty { metaParts.append(pos) }
    if !metaParts.isEmpty {
      let metaAttr = attributed(metaParts.joined(separator: "  ·  "),
                                font: .systemFont(ofSize: 12, weight: .regular), color: color(0.68))
      addText(metaAttr, x: padding, y: &y, width: innerWidth, spacingAfter: 5)
    }
    y += 4

    // Body
    switch content.state {
    case .loading:
      let attr = attributed("Перевод…", font: .systemFont(ofSize: 14, weight: .regular),
                            color: color(0.72), italic: true)
      addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 6)

    case .failed(let message):
      let attr = attributed("Не удалось перевести: \(message)",
                            font: .systemFont(ofSize: 12.5, weight: .regular),
                            color: NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.45, alpha: 1))
      addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 6)

    case .loaded:
      if let translation = content.translation, !translation.isEmpty {
        let attr = attributed(translation, font: .systemFont(ofSize: 16, weight: .semibold),
                              color: color(1, 0.97), lineSpacing: 3)
        addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 8)
      }

      let headerFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
      let headerColor = color(0.55)
      let bodyFont = NSFont.systemFont(ofSize: 14, weight: .regular)

      if let meaning = content.contextualMeaning, !meaning.isEmpty {
        let header = attributed("В КОНТЕКСТЕ", font: headerFont, color: headerColor, kern: 0.8, lineSpacing: 0)
        y += 2
        addText(header, x: padding, y: &y, width: innerWidth, spacingAfter: 2)
        let attr = attributed(meaning, font: bodyFont, color: NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.68, alpha: 1), lineSpacing: 3)
        addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 8)
      }

      if let contextTranslation = content.contextTranslation, !contextTranslation.isEmpty {
        let header = attributed("ПЕРЕВОД ПРЕДЛОЖЕНИЯ", font: headerFont, color: headerColor, kern: 0.8, lineSpacing: 0)
        y += 2
        addText(header, x: padding, y: &y, width: innerWidth, spacingAfter: 2)
        let attr = attributed(contextTranslation, font: bodyFont, color: color(0.95), lineSpacing: 3)
        addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 8)
      }

      if (content.translation ?? "").isEmpty && (content.contextualMeaning ?? "").isEmpty && (content.contextTranslation ?? "").isEmpty {
        let attr = attributed("Перевод не найден", font: .systemFont(ofSize: 14, weight: .regular),
                              color: color(0.72), italic: true)
        addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 6)
      }
    }

    // Original sentence
    if !content.sentence.isEmpty {
      let attr = attributed("«\(content.sentence)»",
                            font: .systemFont(ofSize: 12, weight: .regular),
                            color: color(0.66), italic: true, lineSpacing: 2)
      addText(attr, x: padding, y: &y, width: innerWidth, spacingAfter: 4)
    }

    // Footer: saved status + remove button
    y += 4
    let footerHeight: CGFloat = 22
    let statusText: String
    if content.state.isLoading {
      statusText = "Сохранено · \(LearningTime.format(content.timestamp))"
    } else {
      statusText = "Сохранено · \(LearningTime.format(content.timestamp))"
    }
    let statusAttr = attributed(statusText, font: .systemFont(ofSize: 11, weight: .regular), color: color(0.52))
    let statusHeight = height(for: statusAttr, width: innerWidth)
    textElements.append((statusAttr, NSRect(x: padding, y: y + (footerHeight - statusHeight) / 2,
                                            width: innerWidth, height: statusHeight)))

    if content.isSaved {
      let titleAttr = attributed("Удалить", font: .systemFont(ofSize: 12, weight: .medium), color: color(0.95))
      let titleWidth = ceil(titleAttr.boundingRect(with: NSSize(width: innerWidth, height: 100),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).width)
      let buttonWidth = min(innerWidth, titleWidth + 22)
      removeRect = NSRect(x: width - padding - buttonWidth, y: y, width: buttonWidth, height: footerHeight)
      removeTitle = attributed("Удалить", font: .systemFont(ofSize: 12, weight: .medium), color: color(0.95), alignment: .center)
      _ = titleAttr
    }

    computedHeight = y + footerHeight + padding - 2
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cardRadius, yRadius: cardRadius)
    NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.97).setFill()
    card.fill()
    NSColor(calibratedWhite: 1.0, alpha: 0.16).setStroke()
    card.lineWidth = 1
    card.stroke()

    for element in textElements {
      element.attributed.draw(with: element.rect,
                              options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    if !removeRect.isEmpty, let title = removeTitle {
      let path = NSBezierPath(roundedRect: removeRect, xRadius: 6, yRadius: 6)
      NSColor(calibratedWhite: 1.0, alpha: 0.10).setFill()
      path.fill()
      NSColor(calibratedWhite: 1.0, alpha: 0.18).setStroke()
      path.lineWidth = 1
      path.stroke()
      let h = height(for: title, width: removeRect.width)
      title.draw(with: NSRect(x: removeRect.minX, y: removeRect.midY - h / 2, width: removeRect.width, height: h),
                 options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    if !closeRect.isEmpty {
      addCursorRect(closeRect, cursor: .pointingHand)
    }
    if !removeRect.isEmpty {
      addCursorRect(removeRect, cursor: .pointingHand)
    }
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if closeRect.insetBy(dx: -4, dy: -4).contains(point) {
      onClose?()
      return
    }
    if !removeRect.isEmpty, removeRect.contains(point) {
      onRemove?()
      return
    }
  }
}

private extension LookupPopupState {
  var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}
