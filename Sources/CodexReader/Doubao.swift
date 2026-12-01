import AVFoundation
import Foundation

enum SpeechProvider: String {
  case local, azure, doubao
  static func current(_ defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: "provider").flatMap(Self.init(rawValue:))
      ?? (defaults.bool(forKey: "cloud") ? .azure : .local)
  }
}

struct DoubaoVoice {
  static let speakers = [
    ("zh_female_vv_uranus_bigtts", "Vivi"),
    ("zh_female_xiaohe_uranus_bigtts", "小何"),
    ("zh_male_m191_uranus_bigtts", "云舟"),
    ("zh_female_meilinvyou_uranus_bigtts", "魅力女友"),
  ]
  static let tones = ["自然", "平静讲解", "温柔", "活泼", "自定义"]
  static let prompts = [
    "平静讲解": "请用平静、清晰的讲解语气朗读，段落间自然停顿。",
    "温柔": "请用温柔、舒缓的语气朗读。", "活泼": "请用轻快、有活力的语气朗读。",
  ]
  var speaker = speakers[0].0
  var instruction = ""
  var pitch = 0
  var rate = 0
  var volume = 0

  init(defaults: UserDefaults = .standard) {
    let choice = defaults.string(forKey: "doubaoSpeaker") ?? Self.speakers[0].0
    speaker = choice == "custom" ? defaults.string(forKey: "doubaoCustomSpeaker") ?? "" : choice
    let tone = defaults.string(forKey: "doubaoTone") ?? "自然"
    instruction =
      tone == "自定义" ? defaults.string(forKey: "doubaoInstruction") ?? "" : Self.prompts[tone] ?? ""
    pitch = defaults.integer(forKey: "doubaoPitch")
    rate = defaults.integer(forKey: "doubaoRate")
    volume = defaults.integer(forKey: "doubaoVolume")
  }

  func request(text: String, key: String) throws -> URLRequest {
    guard !key.isEmpty else { throw ReaderError("请在声音设置中保存豆包语音 API Key。") }
    let voice = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !voice.isEmpty else { throw ReaderError("请选择音色或填写豆包 2.0 系统音色 ID。") }
    var additions: [String: Any] = ["post_process": ["pitch": min(12, max(-12, pitch))]]
    if !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      additions["context_texts"] = [instruction]
    }
    let params: [String: Any] = [
      "text": text, "speaker": voice,
      "audio_params": [
        "format": "pcm", "sample_rate": 24000, "speech_rate": min(100, max(-50, rate)),
        "loudness_rate": min(100, max(-50, volume)),
      ] as [String: Any],
      "additions": String(
        decoding: try JSONSerialization.data(withJSONObject: additions), as: UTF8.self),
    ]
    var request = URLRequest(
      url: URL(string: "https://openspeech.bytedance.com/api/v3/tts/unidirectional")!,
      timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(key, forHTTPHeaderField: "X-Api-Key")
    request.setValue("seed-tts-2.0", forHTTPHeaderField: "X-Api-Resource-Id")
    request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "user": ["uid": "codex-reader"], "req_params": params,
    ])
    return request
  }
}

struct DoubaoStream {
  private struct Packet: Decodable {
    let code: Int
    let data: String?
  }
  private(set) var finished = false
  private var oddByte = Data()
  private var receivedAudio = false
  mutating func consume(_ line: String) throws -> AVAudioPCMBuffer? {
    var line = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if line.isEmpty || line.hasPrefix(":") || line.hasPrefix("event:") { return nil }
    if line.hasPrefix("data:") {
      line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
    }
    let packet = try JSONDecoder().decode(Packet.self, from: Data(line.utf8))
    switch packet.code {
    case 20_000_000:
      guard receivedAudio, oddByte.isEmpty else { throw ReaderError("豆包返回了不完整的音频。") }
      finished = true
      return nil
    case 0:
      guard let encoded = packet.data, !encoded.isEmpty else { return nil }
      guard let decoded = Data(base64Encoded: encoded) else { throw ReaderError("豆包音频编码无效。") }
      var bytes = oddByte + decoded
      oddByte.removeAll()
      if !bytes.count.isMultiple(of: 2) { oddByte.append(bytes.removeLast()) }
      guard !bytes.isEmpty else { return nil }
      receivedAudio = true
      return try decodePCM24k(bytes)
    default:
      throw ReaderError("豆包语音错误（\(packet.code)），请检查模型开通状态、额度与音色 ID。")
    }
  }
  func checkFinished() throws {
    guard finished else { throw ReaderError("豆包语音连接提前结束，请重新朗读。") }
  }
}
