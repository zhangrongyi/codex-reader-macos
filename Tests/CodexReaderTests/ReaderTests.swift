import AVFoundation
import XCTest

@testable import CodexReader

final class ReaderTests: XCTestCase {
  func options(cloud: Bool = false, region: String = "eastasia") -> VoiceOptions {
    VoiceOptions(
      provider: cloud ? .azure : .local, voiceID: "", pitch: 1, region: region, style: "gentle",
      degree: 1.4,
      key: "unit-test")
  }
  func testChunksPreserveUnicodeAndOrder() {
    let prose = "重复🙂中文，3.14。\n" + String(repeating: "e\u{301}", count: 250) + "！代码 print(42)"
    let pieces = SpeechText.chunks(prose)
    XCTAssertTrue(pieces.allSatisfy { $0.count <= 220 })
    XCTAssertEqual(pieces.joined().filter { !$0.isWhitespace }, prose.filter { !$0.isWhitespace })
  }
  func testAzureBuildsEscapedSSMLAndRestrictsDestination() throws {
    let req = try AzureSpeech.request("A<&B>🙂", options: options(cloud: true))
    XCTAssertEqual(req.url?.host, "eastasia.tts.speech.microsoft.com")
    let xml = String(decoding: req.httpBody!, as: UTF8.self)
    XCTAssertTrue(xml.contains("A&lt;&amp;B&gt;🙂"))
    XCTAssertTrue(xml.contains("style=\"gentle\" styledegree=\"1.4\""))
    XCTAssertThrowsError(
      try AzureSpeech.request("a", options: options(region: "example.org/path?x=")))
    let pcm = try decodePCM24k(Data([0, 128, 0, 0, 255, 127]))
    XCTAssertEqual(pcm.frameLength, 3)
    XCTAssertEqual(pcm.floatChannelData![0][0], -1)
    XCTAssertThrowsError(try decodePCM24k(Data([0])))
  }
  func testSpeakerBoundary() {
    XCTAssertTrue(ReplyBoundary.speaker("ChatGPT 说："))
    XCTAssertTrue(ReplyBoundary.speaker("Codex said:"))
    XCTAssertFalse(ReplyBoundary.speaker("你说："))
  }
  func testInstalledVoiceProducesPlayableChineseAudio() {
    let done = expectation(description: "PCM from installed voice")
    let renderer = VoiceRenderer()
    renderer.render("中文语音测试。", options: options()) { result in
      switch result {
      case .success(let pcm):
        XCTAssertGreaterThan(pcm.frameLength, 100)
        XCTAssertGreaterThan(pcm.format.sampleRate, 8000)
        XCTAssertTrue(
          UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)).contains
          { abs($0) > 0.001 })
      case .failure(let error): XCTFail(error.localizedDescription)
      }
      done.fulfill()
    }
    wait(for: [done], timeout: 15)
    withExtendedLifetime(renderer) {}
  }
  func testPlaybackPauseRateResumeAndReplacement() throws {
    let suite = "reader.test." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let player = Playback(defaults: defaults, volume: 0)
    defer { player.stop() }
    func until(_ predicate: () -> Bool, timeout: TimeInterval = 12) -> Bool {
      let end = Date().addingTimeInterval(timeout)
      while !predicate() && Date() < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
      }
      return predicate()
    }
    player.start("第一句需要足够长，以便验证暂停功能。接下来还有第二句。", options: options())
    XCTAssertTrue(until { player.status == "正在朗读" }, player.status)
    player.togglePause()
    XCTAssertTrue(player.paused)
    player.speed = 1.75
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    XCTAssertEqual(player.status, "已暂停")
    player.togglePause()
    XCTAssertTrue(player.active)
    XCTAssertFalse(player.paused)
    player.start("新起点。", options: options())
    XCTAssertTrue(until { player.status == "朗读完毕" }, player.status)
    XCTAssertFalse(player.active)
    XCTAssertEqual(defaults.double(forKey: "speed"), 1.75)
  }
  func testMissingGlyphBoundsAnchorToDragAndFollowScrolledText() throws {
    let viewport = CGRect(x: 290, y: 79, width: 540, height: 600)
    let frame = CGRect(x: 318, y: 242, width: 200, height: 16)
    let offset = try XCTUnwrap(
      SelectionGeometry.offset(in: frame, visible: viewport, pointer: CGPoint(x: 360, y: 250)))
    XCTAssertEqual(
      SelectionGeometry.bounds(in: frame, offset: offset, viewport: viewport)?.midY, 250)
    XCTAssertEqual(
      SelectionGeometry.bounds(
        in: frame.offsetBy(dx: 0, dy: -20), offset: offset, viewport: viewport)?.midY, 230)
    XCTAssertNil(
      SelectionGeometry.bounds(
        in: frame.offsetBy(dx: 0, dy: -200), offset: offset, viewport: viewport))
    XCTAssertNil(SelectionGeometry.offset(in: .zero, visible: viewport, pointer: nil))
  }
  func testSelectionWhenFixturesAreOpen() throws {
    guard let raw = ProcessInfo.processInfo.environment["READER_FIXTURE_PID"], let pid = Int32(raw)
    else {
      throw XCTSkip(
        "Set READER_FIXTURE_PID to a Chromium process displaying Tests/Fixtures/selection.html")
    }
    let reader = SelectionReader()
    let deadline = Date().addingTimeInterval(8)
    var selection = reader.read(pid: pid, codex: true, enableChromium: true)
    while selection == nil && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.15))
      selection = reader.read(pid: pid, codex: true, enableChromium: true)
    }
    let item = try XCTUnwrap(selection)
    XCTAssertEqual(item.selected, "重复")
    XCTAssertEqual(item.body?.confirmedEnd, true)
    XCTAssertEqual(item.textToRead(.selection), "重复")
    let text = try XCTUnwrap(item.textToRead(.replyEnd))
    XCTAssertTrue(text.hasPrefix("重复片段，接下去。"))
    XCTAssertTrue(text.contains("列表项。"))
    XCTAssertTrue(text.contains("print(42)"))
    XCTAssertTrue(text.hasSuffix("本条回复结束。"))
    XCTAssertFalse(text.contains("绝不能"))
    let browserPID = ProcessInfo.processInfo.environment["READER_BROWSER_PID"].flatMap(Int32.init)
    for browser in [pid, browserPID].compactMap({ $0 }) {
      let browserSelection = try XCTUnwrap(SelectionReader().read(pid: browser, codex: false))
      XCTAssertEqual(browserSelection.textToRead(.replyEnd), "重复")
    }
    if let raw = ProcessInfo.processInfo.environment["READER_NATIVE_PID"], let nativePID = Int32(raw) {
      let native = try XCTUnwrap(SelectionReader().read(pid: nativePID, codex: false))
      XCTAssertEqual(native.textToRead(.replyEnd), "聊天选区")
    }
  }
}
