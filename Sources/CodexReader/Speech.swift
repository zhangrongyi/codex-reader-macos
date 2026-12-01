import AVFoundation
import Security

struct ReaderError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

enum KeyStore {
  private static func item(_ provider: SpeechProvider) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "local.codexreader.\(provider.rawValue)",
      kSecAttrAccount as String: "speech-key",
    ]
  }
  static func read(_ provider: SpeechProvider) throws -> String {
    var query = item(provider)
    query[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &value)
    if status == errSecItemNotFound { return "" }
    guard status == errSecSuccess, let data = value as? Data,
      let key = String(data: data, encoding: .utf8)
    else { throw ReaderError("无法读取钥匙串（\(status)）。") }
    return key
  }
  static func save(_ key: String, provider: SpeechProvider) throws {
    let item = item(provider)
    let data = Data(key.utf8)
    var status: OSStatus
    if key.isEmpty {
      status = SecItemDelete(item as CFDictionary)
      if status == errSecItemNotFound { return }
    } else {
      status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
      if status == errSecItemNotFound {
        var entry = item
        entry[kSecValueData as String] = data
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        status = SecItemAdd(entry as CFDictionary, nil)
      }
    }
    guard status == errSecSuccess else { throw ReaderError("无法保存到钥匙串（\(status)）。") }
  }
}

struct VoiceOptions {
  let provider: SpeechProvider
  let voiceID: String
  let pitch: Float
  let region: String
  let style: String
  let degree: Double
  let key: String
  var doubao = DoubaoVoice()
}

enum SpeechText {
  // Limit individual requests and retain punctuation, including decimal points and code.
  static func chunks(_ text: String) -> [String] {
    var chunks = [String]()
    var part = ""
    for c in text {
      part.append(c)
      if "。！？!?\n".contains(c) || part.count >= 220 || (part.count >= 80 && c.isWhitespace) {
        if !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chunks.append(part) }
        part = ""
      }
    }
    if !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chunks.append(part) }
    return chunks
  }
}

enum AzureSpeech {
  static let styles = [("calm", "平静"), ("gentle", "温柔"), ("serious", "严肃"), ("cheerful", "愉快")]
  static func request(_ text: String, options: VoiceOptions) throws -> URLRequest {
    let region = options.region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !options.key.isEmpty,
      region.range(of: "^[a-z][a-z0-9]{1,39}$", options: .regularExpression) != nil,
      let url = URL(string: "https://\(region).tts.speech.microsoft.com/cognitiveservices/v1")
    else {
      throw ReaderError("请在声音设置中填写 Azure Speech 的区域和密钥。")
    }
    let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
      of: "<", with: "&lt;"
    ).replacingOccurrences(of: ">", with: "&gt;")
    let style = styles.contains(where: { $0.0 == options.style }) ? options.style : "calm"
    let strength = min(2, max(0.01, options.degree))
    let ssml = """
      <speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xmlns:mstts="https://www.w3.org/2001/mstts" xml:lang="zh-CN"><voice name="zh-CN-XiaomoNeural"><mstts:express-as style="\(style)" styledegree="\(strength)">\(escaped)</mstts:express-as></voice></speak>
      """
    var request = URLRequest(url: url, timeoutInterval: 25)
    request.httpMethod = "POST"
    request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
    request.setValue("raw-24khz-16bit-mono-pcm", forHTTPHeaderField: "X-Microsoft-OutputFormat")
    request.setValue(options.key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
    request.setValue("CodexReader", forHTTPHeaderField: "User-Agent")
    request.httpBody = Data(ssml.utf8)
    return request
  }
}

func decodePCM24k(_ data: Data) throws -> AVAudioPCMBuffer {
  guard !data.isEmpty, data.count.isMultiple(of: 2),
    let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1),
    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(data.count / 2)),
    let dst = pcm.floatChannelData?[0]
  else { throw ReaderError("云端返回的音频无法播放。") }
  pcm.frameLength = pcm.frameCapacity
  data.withUnsafeBytes { raw in
    for i in 0..<Int(pcm.frameLength) {
      dst[i] =
        Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)))
        / 32768
    }
  }
  return pcm
}

final class VoiceRenderer: NSObject, URLSessionTaskDelegate {
  typealias Completion = (Result<AVAudioPCMBuffer, Error>) -> Void
  // Disallow redirects so a subscription key never travels to another host.
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
  private lazy var session = URLSession(
    configuration: .ephemeral, delegate: self, delegateQueue: nil)
  private var task: URLSessionDataTask?
  private var streamTask: Task<Void, Never>?
  private var synth: AVSpeechSynthesizer?

  func cancel() {
    streamTask?.cancel()
    streamTask = nil
    task?.cancel()
    task = nil
    synth?.stopSpeaking(at: .immediate)
    synth = nil
  }

  func stream(
    _ text: String, options: VoiceOptions, onAudio: @escaping (AVAudioPCMBuffer) -> Void,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    guard options.provider == .doubao else {
      render(text, options: options) { result in
        completion(result.map { buffer in onAudio(buffer) })
      }
      return
    }
    streamTask = Task {
      do {
        let request = try options.doubao.request(text: text, key: options.key)
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
          throw ReaderError("豆包请求失败（HTTP \(status)）。请检查语音 API Key 和 2.0 模型是否已开通。")
        }
        var stream = DoubaoStream()
        for try await line in bytes.lines {
          try Task.checkCancellation()
          if let buffer = try stream.consume(line) { await MainActor.run { onAudio(buffer) } }
          if stream.finished { break }
        }
        try stream.checkFinished()
        await MainActor.run { completion(.success(())) }
      } catch {
        await MainActor.run { completion(.failure(error)) }
      }
    }
  }

  func render(_ text: String, options: VoiceOptions, completion: @escaping Completion) {
    if options.provider == .azure {
      do {
        let request = try AzureSpeech.request(text, options: options)
        task = session.dataTask(with: request) { data, response, error in
          let result = Result<AVAudioPCMBuffer, Error> {
            if let error { throw error }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data else {
              throw ReaderError("Azure 语音请求失败（HTTP \(status)），请检查区域、密钥或额度。")
            }
            return try decodePCM24k(data)
          }
          DispatchQueue.main.async { completion(result) }
        }
        task?.resume()
      } catch { completion(.failure(error)) }
    } else {
      let utterance = AVSpeechUtterance(string: text)
      guard
        let voice = AVSpeechSynthesisVoice(identifier: options.voiceID)
          ?? AVSpeechSynthesisVoice(language: "zh-CN")
      else {
        completion(.failure(ReaderError("请先在 macOS 朗读设置中下载中文声音。")))
        return
      }
      utterance.voice = voice
      utterance.pitchMultiplier = options.pitch
      let synthesizer = AVSpeechSynthesizer()
      synth = synthesizer
      let collector = LocalPCMCollector(completion: completion)
      synthesizer.write(utterance) { audio in collector.receive(audio) }
    }
  }
}

// AVSpeechSynthesizer owns the callback buffer. Copy its samples before returning.
private final class LocalPCMCollector {
  let completion: VoiceRenderer.Completion
  var samples = [Float]()
  var sampleRate = 0.0
  var finished = false
  init(completion: @escaping VoiceRenderer.Completion) { self.completion = completion }

  func receive(_ audio: AVAudioBuffer) {
    guard !finished, let pcm = audio as? AVAudioPCMBuffer else { return }
    let count = Int(pcm.frameLength)
    if count <= 1 {
      guard !samples.isEmpty,
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(samples.count))
      else {
        finish(.failure(ReaderError("系统声音未生成音频，请在设置中换一个已安装的音色。")))
        return
      }
      output.frameLength = output.frameCapacity
      samples.withUnsafeBufferPointer {
        output.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count)
      }
      finish(.success(output))
      return
    }
    sampleRate = pcm.format.sampleRate
    let stride = pcm.stride
    if let data = pcm.floatChannelData?[0] {
      for i in 0..<count { samples.append(data[i * stride]) }
    } else if let data = pcm.int16ChannelData?[0] {
      for i in 0..<count { samples.append(Float(data[i * stride]) / 32768) }
    } else {
      finish(.failure(ReaderError("系统音色使用了不支持的音频格式。")))
    }
  }

  private func finish(_ result: Result<AVAudioPCMBuffer, Error>) {
    finished = true
    DispatchQueue.main.async { self.completion(result) }
  }
}
