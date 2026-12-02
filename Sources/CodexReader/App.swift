import ApplicationServices
import Combine
import SwiftUI

final class ReaderDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let playback = Playback()
  private let reader = SelectionReader()
  private let queue = DispatchQueue(label: "reader.accessibility", qos: .userInitiated)
  private var busy = false
  private var timer: Timer?
  private var selection: ReadingSelection?
  private var dismissed: ReadingSelection?
  private var menuItem: NSStatusItem!
  private let bubble = NSPanel(
    contentRect: NSRect(x: 0, y: 0, width: 126, height: 30),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  private let button = NSButton()
  private let statusItem = NSMenuItem()
  private let pauseItem = NSMenuItem()
  private let stopItem = NSMenuItem()
  private let speeds = NSMenu()
  private var statusObservation: AnyCancellable?
  private var preferences: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    NSApp.servicesProvider = self
    UserDefaults.standard.register(defaults: ["pitch": 1.0, "degree": 1.0, "style": "calm"])
    menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    menuItem.button?.image = NSImage(
      systemSymbolName: "text.bubble", accessibilityDescription: "Codex 划词朗读")
    menuItem.button?.toolTip = "Codex 划词朗读"
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    statusItem.isEnabled = false
    menu.addItem(statusItem)
    pauseItem.action = #selector(pauseReading)
    pauseItem.target = self
    menu.addItem(pauseItem)
    stopItem.title = "停止朗读"
    stopItem.action = #selector(stopReading)
    stopItem.target = self
    menu.addItem(stopItem)
    let speedItem = menu.addItem(withTitle: "播放速度", action: nil, keyEquivalent: "")
    speedItem.submenu = speeds
    for speed in [0.75, 1, 1.25, 1.5, 1.75, 2] {
      let item = speeds.addItem(
        withTitle: "\(speed.formatted())×", action: #selector(changeSpeed(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = speed
    }
    menu.addItem(.separator())
    for (title, action) in [("声音与权限…", #selector(settings)), ("退出划词朗读", #selector(quit))] {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    statusObservation = playback.$status.sink { [weak self] status in
      self?.menuItem.button?.toolTip = "Codex 划词朗读 · " + status
      self?.statusItem.title = status
      self?.menuItem.button?.image = NSImage(
        systemSymbolName: status == "正在朗读" ? "speaker.wave.2.fill" : "text.bubble",
        accessibilityDescription: status)
    }
    menuItem.menu = menu
    button.target = self
    button.action = #selector(readSelection)
    button.bezelStyle = .rounded
    button.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil)
    button.imagePosition = .imageLeading
    button.font = .systemFont(ofSize: 12, weight: .medium)
    button.autoresizingMask = [.width, .height]
    let container = NSView(frame: bubble.contentRect(forFrameRect: bubble.frame))
    button.frame = container.bounds
    container.addSubview(button)
    bubble.contentView = container
    configure(bubble)
    if !AXIsProcessTrusted() { settings() }
    let timer = Timer(timeInterval: 0.30, repeats: true) { [weak self] _ in self?.sample() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    settings()
    return true
  }
  private func configure(_ panel: NSPanel) {
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
  }
  private func sample() {
    guard !busy else { return }
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
      AXIsProcessTrusted()
    else {
      if selection != nil { readerClear() }
      present(nil)
      return
    }
    // Avoid flickering while the drag is still defining a range.
    if NSEvent.pressedMouseButtons != 0 { return }
    busy = true
    queue.async { [self] in
      let result = reader.read(
        pid: app.processIdentifier, codex: app.bundleIdentifier == SelectionReader.bundleID)
      DispatchQueue.main.async {
        self.busy = false
        self.present(
          NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            ? result : nil)
      }
    }
  }
  private func readerClear() { queue.async { self.reader.clear() } }
  private func present(_ item: ReadingSelection?) {
    let previous = selection
    selection = item
    guard let item else {
      bubble.orderOut(nil)
      dismissed = nil
      return
    }
    if let dismissed, dismissed.matches(item) {
      bubble.orderOut(nil)
      return
    }
    dismissed = nil
    let scope = ReadingScope.current()
    let toEnd = scope == .replyEnd && item.body?.confirmedEnd == true
    button.title = toEnd ? "从这里朗读" : "仅读选区"
    button.toolTip = toEnd ? "从选区首字读到本条回复结尾" : "只朗读当前选中的文字"
    if bubble.isVisible, let previous, previous.matches(item),
      previous.bounds == item.bounds
    {
      return
    }
    guard let primary = NSScreen.screens.first else {
      bubble.orderOut(nil)
      return
    }
    let anchor = NSRect(
      x: item.bounds.minX, y: primary.frame.maxY - item.bounds.maxY, width: item.bounds.width,
      height: item.bounds.height)
    guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) else {
      bubble.orderOut(nil)
      return
    }
    let safe = screen.visibleFrame.insetBy(dx: 6, dy: 6)
    let size = bubble.frame.size
    let x = min(max(anchor.minX, safe.minX), safe.maxX - size.width)
    // The native selection toolbar normally opens above the line. Also avoid actionable
    // controls when it flips below the selection near the top of the viewport.
    let candidates = [
      NSPoint(x: x, y: anchor.minY - size.height - 9), NSPoint(x: x, y: anchor.maxY + 10),
      NSPoint(x: min(x + 150, safe.maxX - size.width), y: anchor.minY - size.height - 9),
    ]
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
    let app = AXUIElementCreateApplication(pid)
    let origin = candidates.first { p in
      let frame = CGRect(origin: p, size: size)
      guard safe.contains(frame) else { return false }
      return [frame.minX + 8, frame.midX, frame.maxX - 8].allSatisfy { px in
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(
          app, Float(px), Float(primary.frame.maxY - frame.midY), &hit)
        guard let hit else { return true }
        return !AX.ancestors(hit, limit: 4).contains {
          ["AXButton", "AXMenuItem", "AXPopUpButton"].contains(AX.role($0))
        }
      }
    }
    guard let origin else {
      bubble.orderOut(nil)
      return
    }
    bubble.setFrameOrigin(origin)
    if !bubble.isVisible { bubble.orderFrontRegardless() }
  }
  @objc private func readSelection() {
    guard let item = selection, let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier == item.pid
    else { return }
    let inCodex = app.bundleIdentifier == SelectionReader.bundleID
    let readingScope = ReadingScope.current()
    bubble.orderOut(nil)
    busy = true
    queue.async { [self] in
      let current = reader.read(pid: app.processIdentifier, codex: inCodex)
      let text = current.flatMap { item.matches($0) ? $0.textToRead(readingScope) : nil }
      DispatchQueue.main.async {
        self.busy = false
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
          let current, item.matches(current)
        else {
          self.present(nil)
          return
        }
        self.dismissed = current
        guard let text else {
          self.popupError("无法确认回复结尾。请选中完整范围。", fallback: current.selected)
          return
        }
        self.speak(text, useOfflineVoice: !inCodex && !Self.cloudOutsideCodex)
      }
    }
  }
  private static var cloudOutsideCodex: Bool {
    UserDefaults.standard.bool(forKey: "cloudOutsideCodex")
  }
  @objc func readSelectedText(
    _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    guard let text = pasteboard.string(forType: .string),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      error.pointee = "请先选中文字。"
      return
    }
    // Services supplies only the selection explicitly sent by the source app.
    DispatchQueue.main.async { [weak self] in
      self?.bubble.orderOut(nil)
      self?.dismissed = self?.selection
      self?.speak(text, useOfflineVoice: !Self.cloudOutsideCodex)
    }
  }
  private func popupError(_ message: String, fallback: String? = nil) {
    let alert = NSAlert()
    alert.messageText = message
    if let fallback {
      alert.addButton(withTitle: "仅读选区")
      alert.addButton(withTitle: "取消")
      if alert.runModal() == .alertFirstButtonReturn { speak(fallback) }
    } else {
      alert.runModal()
    }
  }
  private func speak(_ text: String, useOfflineVoice: Bool = false) {
    let d = UserDefaults.standard
    let provider = useOfflineVoice ? .local : SpeechProvider.current(d)
    do {
      let options = VoiceOptions(
        provider: provider, voiceID: d.string(forKey: "voiceID") ?? "",
        pitch: d.float(forKey: "pitch"), region: d.string(forKey: "region") ?? "",
        style: d.string(forKey: "style") ?? "calm", degree: d.double(forKey: "degree"),
        key: provider == .local ? "" : try KeyStore.read(provider))
      playback.start(text, options: options)

    } catch {
      playback.stop()
      popupError(error.localizedDescription)
    }
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    pauseItem.title = playback.paused ? "继续朗读" : "暂停朗读"
    pauseItem.isEnabled = playback.active
    stopItem.isEnabled = playback.active
    for item in speeds.items {
      item.state = (item.representedObject as? Double) == playback.speed ? .on : .off
    }
  }
  @objc private func pauseReading() { playback.togglePause() }
  @objc private func stopReading() { playback.stop() }
  @objc private func changeSpeed(_ sender: NSMenuItem) {
    if let speed = sender.representedObject as? Double { playback.speed = speed }
  }
  @objc private func settings() {
    if preferences == nil {
      let window = NSWindow(
        contentViewController: NSHostingController(
          rootView: SettingsView(
            playback: playback,
            preview: { [weak self] in
              self?.speak("你好，欢迎使用划词朗读。你可以从这句话的任何位置开始听。")
            }, onModeChanged: { [weak self] in self?.playback.stop() })))
      window.title = "Codex 划词朗读"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.center()
      preferences = window
    }
    NSApp.activate(ignoringOtherApps: true)
    preferences?.makeKeyAndOrderFront(nil)
  }
  @objc private func quit() {
    playback.stop()
    NSApp.terminate(nil)
  }
}

@main
enum ReaderApp {
  static func main() {
    let app = NSApplication.shared
    let delegate = ReaderDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}
