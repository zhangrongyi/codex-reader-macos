import AppKit
import ApplicationServices

enum AX {
  static func get(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else {
      return nil
    }
    return result
  }

  static func param(_ element: AXUIElement, _ key: String, _ arg: CFTypeRef) -> CFTypeRef? {
    var result: CFTypeRef?
    guard
      AXUIElementCopyParameterizedAttributeValue(element, key as CFString, arg, &result) == .success
    else { return nil }
    return result
  }

  static func typed<T>(_ raw: CFTypeRef?, _ id: CFTypeID, _: T.Type) -> T? {
    guard let raw, CFGetTypeID(raw) == id else { return nil }
    return unsafeBitCast(raw, to: T.self)
  }
  static func element(_ raw: CFTypeRef?) -> AXUIElement? {
    typed(raw, AXUIElementGetTypeID(), AXUIElement.self)
  }
  static func range(_ raw: CFTypeRef?) -> AXTextMarkerRange? {
    typed(raw, AXTextMarkerRangeGetTypeID(), AXTextMarkerRange.self)
  }
  static func marker(_ raw: CFTypeRef?) -> AXTextMarker? {
    typed(raw, AXTextMarkerGetTypeID(), AXTextMarker.self)
  }
  static func textRange(_ element: AXUIElement) -> (CFTypeRef, CFRange)? {
    guard let raw = get(element, "AXSelectedTextRange"),
      let value = typed(raw, AXValueGetTypeID(), AXValue.self),
      AXValueGetType(value) == .cfRange
    else { return nil }
    var range = CFRange()
    guard AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length > 0 else {
      return nil
    }
    return (raw, range)
  }
  static func secure(_ element: AXUIElement) -> Bool {
    ancestors(element, limit: 20).contains {
      role($0) == "AXSecureTextField" || get($0, "AXSubrole") as? String == "AXSecureTextField"
    }
  }
  static func role(_ e: AXUIElement) -> String { get(e, "AXRole") as? String ?? "" }
  static func classes(_ e: AXUIElement) -> [String] { get(e, "AXDOMClassList") as? [String] ?? [] }
  static func children(_ e: AXUIElement) -> [AXUIElement] {
    get(e, "AXChildren") as? [AXUIElement] ?? []
  }
  static func ancestors(_ e: AXUIElement, limit: Int = 75) -> [AXUIElement] {
    var path = [e]
    while path.count < limit, let p = element(get(path.last!, "AXParent")) { path.append(p) }
    return path
  }
  static func rect(_ raw: CFTypeRef?) -> CGRect? {
    guard let v = typed(raw, AXValueGetTypeID(), AXValue.self), AXValueGetType(v) == .cgRect else {
      return nil
    }
    var rect = CGRect.zero
    return AXValueGetValue(v, .cgRect, &rect) ? rect : nil
  }
  static func frame(_ element: AXUIElement) -> CGRect? {
    guard let position = typed(get(element, "AXPosition"), AXValueGetTypeID(), AXValue.self),
      let size = typed(get(element, "AXSize"), AXValueGetTypeID(), AXValue.self)
    else { return nil }
    var origin = CGPoint.zero
    var extent = CGSize.zero
    guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent),
      extent.width > 0, extent.height > 0
    else { return nil }
    return CGRect(origin: origin, size: extent)
  }

  static func webArea(_ root: AXUIElement) -> AXUIElement? {
    var pending = [root]
    var visited = 0
    while visited < pending.count && visited < 160 {
      let node = pending[visited]
      visited += 1
      if role(node) == "AXWebArea" { return node }
      pending.append(contentsOf: children(node).prefix(100))
    }
    return nil
  }
  static func contents(_ e: AXUIElement, web: AXUIElement) -> AXTextMarkerRange? {
    range(param(web, "AXTextMarkerRangeForUIElement", e))
  }
  static func string(_ r: AXTextMarkerRange, web: AXUIElement) -> String? {
    param(web, "AXStringForTextMarkerRange", r) as? String
  }
  static func owner(_ m: AXTextMarker, web: AXUIElement) -> AXUIElement? {
    element(param(web, "AXUIElementForTextMarker", m))
  }
}

// Chromium flattens rendered Markdown into siblings between speaker headings.
// Only a positively identified assistant body may supply text beyond the selection.
enum ReplyBoundary {
  static func speaker(_ s: String) -> Bool {
    [
      "chatgpt说", "codex说", "助手说", "chatgptsaid", "codexsaid", "assistantsaid",
      "chatgpt", "codex", "assistant",
    ].contains(s.lowercased().filter { $0.isLetter })
  }

  static func speakerHeading(_ e: AXUIElement) -> String? {
    guard AX.role(e) == "AXHeading", AX.classes(e).contains("sr-only") else { return nil }
    return (AX.children(e).first.flatMap { AX.get($0, "AXValue") } as? String)
      ?? AX.get(e, "AXDescription") as? String ?? ""
  }

  static func bodyBlock(_ e: AXUIElement) -> Bool {
    let role = AX.role(e)
    let classes = AX.classes(e)
    if classes.contains("sr-only") { return false }
    if ["AXHeading", "AXList", "AXTable", "AXStaticText", "AXParagraph", "AXBlockQuote"].contains(
      role)
    {
      return true
    }
    return classes.contains { name in
      let stem = name.lowercased().components(separatedBy: "-").first ?? ""
      return [
        "paragraph", "markdown", "prose", "list", "table", "tablecontainer", "heading",
        "blockquote", "codeblock", "codeblockcontainer", "preformatted", "orderedlist",
        "unorderedlist", "horizontalrule", "thematicbreak",
      ].contains(stem)
    }
  }

  struct Body {
    let blocks: [AXUIElement]
    let startBlock: Int
    let confirmedEnd: Bool
  }

  static func body(for anchor: AXUIElement) -> Body? {
    let path = AX.ancestors(anchor)
    guard path.contains(where: { AX.classes($0).contains("thread-scroll-container") }) else {
      return nil
    }
    // The nearest sibling speaker heading establishes the author. Stop at user messages.
    for (node, parent) in zip(path, path.dropFirst()) {
      let siblings = AX.children(parent)
      guard let i = siblings.firstIndex(where: { CFEqual($0, node) }) else { continue }
      guard let h = siblings[..<i].lastIndex(where: { speakerHeading($0) != nil }) else { continue }
      guard speaker(speakerHeading(siblings[h]) ?? "") else { return nil }
      guard bodyBlock(node) else {
        // An unrecognized layout may still expose a text-only Markdown block.
        // Scope the fallback to that single block, excluding activity and controls.
        let tags = AX.classes(node)
        guard AX.role(node) == "AXGroup",
          tags.allSatisfy({
            !$0.contains("activity") && !$0.contains("text-xs") && !$0.contains("sr-only")
          }),
          AX.children(node).allSatisfy({
            ["AXStaticText", "AXLink", "AXParagraph"].contains(AX.role($0))
          })
        else { return nil }
        return Body(blocks: [node], startBlock: 0, confirmedEnd: false)
      }
      var end = i + 1
      while end < siblings.count && bodyBlock(siblings[end]) { end += 1 }
      var begin = i
      while begin > h + 1 && bodyBlock(siblings[begin - 1]) { begin -= 1 }
      let confirmedEnd: Bool
      if end == siblings.count {
        confirmedEnd = true
      } else {
        let next = siblings[end]
        confirmedEnd =
          speakerHeading(next) != nil
          || ["AXButton", "AXPopUpButton", "AXCheckBox", "AXSplitter"].contains(AX.role(next))
          || AX.classes(next).contains("group/activity-header")
      }
      return Body(
        blocks: Array(siblings[begin..<end]), startBlock: i - begin, confirmedEnd: confirmedEnd)
    }
    return nil
  }

  static func transcriptAnchor(_ node: AXUIElement) -> Bool {
    let path = AX.ancestors(node)
    return path.contains { AX.classes($0).contains("thread-scroll-container") }
      && !path.contains {
        ["AXButton", "AXTextArea", "AXTextField"].contains(AX.role($0))
          || AX.classes($0).contains("bg-user-message")
      }
  }
}

enum ReadingScope: String {
  case selection, replyEnd

  static let preferenceKey = "readingScope"
  static func current(_ defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .replyEnd
  }
}

struct ReadingSelection {
  enum Position {
    case markers(AXTextMarkerRange)
    case text(CFRange)
    case selectedText

    func matches(_ other: Self) -> Bool {
      switch (self, other) {
      case let (.markers(a), .markers(b)): CFEqual(a, b)
      case let (.text(a), .text(b)): a.location == b.location && a.length == b.length
      case (.selectedText, .selectedText): true
      default: false
      }
    }
  }

  let pid: pid_t
  let element: AXUIElement
  let position: Position
  let selected: String
  let bounds: CGRect
  let body: ReplyBoundary.Body?

  func matches(_ other: Self) -> Bool {
    pid == other.pid && CFEqual(element, other.element) && position.matches(other.position)
      && selected == other.selected
  }

  func textToRead(_ scope: ReadingScope) -> String? {
    guard scope == .replyEnd, let body, body.confirmedEnd,
      case .markers(let range) = position
    else { return selected }
    let web = element
    var parts: [String] = []
    for (index, block) in body.blocks.enumerated() where index >= body.startBlock {
      // Use the table content itself, excluding its adjacent copy/export controls.
      let content =
        AX.classes(block).contains(where: { $0.hasPrefix("TableContainer-") })
        ? AX.children(block).first(where: { AX.role($0) == "AXTable" }) ?? block : block
      guard let whole = AX.contents(content, web: web) else { return nil }
      let span =
        index == body.startBlock
        ? AXTextMarkerRangeCreate(
          nil, AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(whole))
        : whole
      guard let part = AX.string(span, web: web) else { return nil }
      if !part.isEmpty { parts.append(part) }
    }
    // Chromium omits line breaks between paragraph markers in a cross-block selection.
    let matches = parts.joined().filter { !$0.isWhitespace }.hasPrefix(
      selected.filter { !$0.isWhitespace })
    return matches ? parts.joined(separator: "\n") : nil
  }
}

// Keep the button attached to the text after the mouse moves from the selection onto the button.
enum SelectionGeometry {
  static func offset(in frame: CGRect, visible viewport: CGRect, pointer: CGPoint?) -> CGPoint? {
    let visible = frame.intersection(viewport)
    guard !visible.isEmpty else { return nil }
    let point: CGPoint
    if let pointer, visible.insetBy(dx: -2, dy: -2).contains(pointer) {
      point = CGPoint(
        x: min(max(pointer.x, visible.minX), visible.maxX - 1),
        y: min(max(pointer.y, visible.minY), visible.maxY - 1))
    } else {
      point = CGPoint(x: visible.minX, y: min(visible.minY + 8, visible.midY))
    }
    return CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
  }

  static func bounds(in frame: CGRect, offset: CGPoint, viewport: CGRect) -> CGRect? {
    let point = CGPoint(x: frame.minX + offset.x, y: frame.minY + offset.y)
    guard frame.contains(point), viewport.contains(point) else { return nil }
    return CGRect(x: point.x, y: point.y - 7, width: 1, height: 14)
  }
}

final class SelectionReader {
  static let bundleID = "com.openai.codex"
  private var pid: pid_t?
  private var requestedRendererAccess = false
  private var window: AXUIElement?
  private var web: AXUIElement?
  private var attachment:
    (range: AXTextMarkerRange, node: AXUIElement, offset: CGPoint, viewport: AXUIElement)?

  func clear() {
    pid = nil
    requestedRendererAccess = false
    attachment = nil
    window = nil
    web = nil
  }

  private func selectionBounds(
    range: AXTextMarkerRange, letter: AXTextMarkerRange, web: AXUIElement,
    window: AXUIElement, start: AXUIElement, end: AXUIElement, codex: Bool
  ) -> CGRect? {
    let previous = attachment.flatMap { CFEqual($0.range, range) ? $0 : nil }
    let transcript = codex
      ? AX.ancestors(start).first { AX.classes($0).contains("thread-scroll-container") }
      : nil
    let region = previous?.viewport ?? transcript ?? web
    guard let viewportFrame = AX.frame(region) ?? AX.frame(window), let windowFrame = AX.frame(window)
    else { return nil }
    let viewport = viewportFrame.intersection(windowFrame)
    guard !viewport.isEmpty else { return nil }
    if let exact = AX.rect(AX.param(web, "AXBoundsForTextMarkerRange", letter)),
      !exact.isEmpty
    {
      let visible = exact.intersection(viewport)
      return visible.isEmpty ? nil : visible
    }
    // Some Codex builds return (0, windowY, 0, 0) for every valid text marker.
    if let previous, let frame = AX.frame(previous.node) {
      return SelectionGeometry.bounds(in: frame, offset: previous.offset, viewport: viewport)
    }
    let pointer = CGEvent(source: nil)?.location
    let endpoints = [end, start].compactMap { node in AX.frame(node).map { (node, $0) } }
    let underPointer = pointer.flatMap { point in
      endpoints.first { $0.1.intersection(viewport).contains(point) }
    }
    guard let (node, frame) = underPointer ?? endpoints.last(where: { $0.1.intersects(viewport) }),
      let offset = SelectionGeometry.offset(in: frame, visible: viewport, pointer: pointer)
    else { return nil }
    attachment = (range, node, offset, region)
    return SelectionGeometry.bounds(in: frame, offset: offset, viewport: viewport)
  }

  func read(pid: pid_t, codex: Bool, enableChromium: Bool = false) -> ReadingSelection? {
    if self.pid != pid {
      clear()
      self.pid = pid
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    guard let w = AX.element(AX.get(app, "AXFocusedWindow")) else {
      window = nil
      web = nil
      attachment = nil
      return nil
    }
    if enableChromium && !requestedRendererAccess {
      requestedRendererAccess = true
      // Chromium and Electron may expose only the native chrome until an AX client opts in.
      AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
      AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }
    let focused = AX.element(AX.get(app, "AXFocusedUIElement"))
    if let focused, AX.secure(focused) { return nil }
    if !codex, let focused, let native = nativeSelection(focused, window: w, pid: pid) {
      return native
    }
    let focusedWeb = focused.flatMap {
      AX.ancestors($0, limit: 16).first { AX.role($0) == "AXWebArea" }
    }
    let sameWindow = window.map { CFEqual($0, w) } ?? false
    let previousWeb = sameWindow ? web : nil
    if !sameWindow { attachment = nil }
    window = w
    web = focusedWeb ?? (codex ? previousWeb : nil) ?? AX.webArea(w)
    guard let web, let selection = AX.range(AX.get(web, "AXSelectedTextMarkerRange")) else {
      if focusedWeb == nil { self.web = nil }
      attachment = nil
      return nil
    }
    let start = AXTextMarkerRangeCopyStartMarker(selection)
    let end = AXTextMarkerRangeCopyEndMarker(selection)
    guard !CFEqual(start, end), let anchor = AX.owner(start, web: web),
      let last = AX.owner(end, web: web)
    else {
      attachment = nil
      return nil
    }
    let next = AX.marker(AX.param(web, "AXNextTextMarkerForTextMarker", start)) ?? end
    let letter = AXTextMarkerRangeCreate(nil, start, next)
    guard let bounds = selectionBounds(
      range: selection, letter: letter, web: web, window: w, start: anchor, end: last, codex: codex)
    else { return nil }
    guard !AX.secure(anchor), !AX.secure(last),
      let selected = AX.string(selection, web: web), !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }

    var body: ReplyBoundary.Body?
    if codex {
      if ReplyBoundary.transcriptAnchor(anchor), let reply = ReplyBoundary.body(for: anchor),
        AX.ancestors(last).contains(where: { node in
          reply.blocks.contains(where: { CFEqual($0, node) })
        })
      {
        body = reply
      }
    }
    return ReadingSelection(
      pid: pid, element: web, position: .markers(selection), selected: selected,
      bounds: bounds, body: body)
  }

  private func nativeSelection(_ element: AXUIElement, window: AXUIElement, pid: pid_t)
    -> ReadingSelection?
  {
    guard let selected = AX.get(element, "AXSelectedText") as? String,
      !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let viewport = AX.frame(window)
    else { return nil }
    let range = AX.textRange(element)
    let exact = range.flatMap { AX.rect(AX.param(element, "AXBoundsForRange", $0.0)) }
    let frame = exact.flatMap { $0.isEmpty ? nil : $0 } ?? AX.frame(element)
    guard let bounds = frame?.intersection(viewport), !bounds.isEmpty else { return nil }
    let position = range.map { ReadingSelection.Position.text($0.1) } ?? .selectedText
    return ReadingSelection(
      pid: pid, element: element, position: position, selected: selected, bounds: bounds, body: nil)
  }
}
