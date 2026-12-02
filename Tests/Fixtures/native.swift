import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
  contentRect: NSRect(x: 400, y: 400, width: 450, height: 120),
  styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "Selection Reader Native Test"
let text = NSTextView(frame: window.contentView!.bounds)
text.font = NSFont.systemFont(ofSize: 20)
text.string = "原生聊天选区测试。未选中的部分。"
window.contentView = text
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(text)
text.setSelectedRange(NSRange(location: 2, length: 4))
app.run()
