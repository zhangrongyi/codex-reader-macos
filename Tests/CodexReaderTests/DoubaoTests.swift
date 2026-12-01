import XCTest

@testable import CodexReader

final class DoubaoTests: XCTestCase {
  func testRequestMatchesTTS2Schema() throws {
    var voice = DoubaoVoice()
    voice.speaker = "zh_female_xiaohe_uranus_bigtts"
    voice.instruction = "请温柔地说，适当停顿。"
    voice.pitch = 3
    voice.rate = 15
    voice.volume = -15
    let r = try voice.request(text: "朗读测试。", key: "test-only")
    XCTAssertEqual(
      r.url?.absoluteString, "https://openspeech.bytedance.com/api/v3/tts/unidirectional")
    XCTAssertEqual(r.value(forHTTPHeaderField: "X-Api-Resource-Id"), "seed-tts-2.0")
    XCTAssertEqual(r.value(forHTTPHeaderField: "X-Api-Key"), "test-only")
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: r.httpBody!) as? [String: Any])
    let params = try XCTUnwrap(root["req_params"] as? [String: Any])
    XCTAssertEqual(params["speaker"] as? String, voice.speaker)
    let audio = try XCTUnwrap(params["audio_params"] as? [String: Any])
    XCTAssertEqual(audio["loudness_rate"] as? Int, -15)
    XCTAssertEqual(audio["speech_rate"] as? Int, 15)
    let extra = try XCTUnwrap(params["additions"] as? String)
    let fields = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [String: Any])
    XCTAssertEqual(fields["context_texts"] as? [String], [voice.instruction])
    XCTAssertEqual((fields["post_process"] as? [String: Int])?["pitch"], 3)
    XCTAssertThrowsError(try voice.request(text: "测试", key: ""))
  }
  func testPCMStartsBeforeFinalEventAndAcceptsSplitSamples() throws {
    var stream = DoubaoStream()
    let first = try XCTUnwrap(stream.consume(#"{"code":0,"data":"AID/"}"#))
    XCTAssertEqual(first.floatChannelData![0][0], -1)
    XCTAssertFalse(stream.finished)
    let second = try XCTUnwrap(stream.consume(#"data: {"code":0,"data":"fw=="}"#))
    XCTAssertGreaterThan(second.floatChannelData![0][0], 0.99)
    XCTAssertNil(try stream.consume(#"{"code":20000000,"data":null}"#))
    try stream.checkFinished()
  }
  func testFailureAndPrematureEnd() throws {
    var s = DoubaoStream()
    XCTAssertThrowsError(try s.checkFinished())
    XCTAssertThrowsError(try s.consume(#"{"code":45000000,"message":"example"}"#))
    XCTAssertThrowsError(try s.consume(#"{"code":0,"data":"!!!"}"#))
    XCTAssertThrowsError(try s.consume(#"{"code":20000000}"#))
  }
  func testOldPreferenceMigration() {
    let name = UUID().uuidString
    let d = UserDefaults(suiteName: name)!
    defer { d.removePersistentDomain(forName: name) }
    XCTAssertEqual(SpeechProvider.current(d), .local)
    d.set(true, forKey: "cloud")
    XCTAssertEqual(SpeechProvider.current(d), .azure)
    d.set("doubao", forKey: "provider")
    XCTAssertEqual(SpeechProvider.current(d), .doubao)
  }
}
