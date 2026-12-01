import AVFoundation
import Combine

final class Playback: ObservableObject {
  @Published private(set) var active = false
  @Published private(set) var paused = false
  @Published private(set) var status = "等待朗读"
  @Published var speed: Double {
    didSet {
      tempo.rate = Float(speed)
      defaults.set(speed, forKey: "speed")
    }
  }
  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let tempo = AVAudioUnitTimePitch()
  private let renderer = VoiceRenderer()
  private var generation = UUID()
  private var sentences: [String] = []
  private var options: VoiceOptions?
  private var index = 0
  private var scheduled = 0
  private var bufferedSeconds: Double = 0
  private var rendering = false
  private var connectedRate: Double?
  private var pendingError: Error?

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard, volume: Float = 1) {
    self.defaults = defaults
    let saved = defaults.double(forKey: "speed")
    speed = (0.75...2).contains(saved) ? saved : 1
    engine.attach(player)
    engine.attach(tempo)
    engine.mainMixerNode.outputVolume = volume
    tempo.rate = Float(speed)
  }
  func start(_ text: String, options: VoiceOptions) {
    stop()
    self.options = options
    sentences = SpeechText.chunks(text)
    guard !sentences.isEmpty else { return }
    active = true
    pump()
  }
  func stop() {
    generation = UUID()
    renderer.cancel()
    player.stop()
    engine.stop()
    sentences = []
    bufferedSeconds = 0
    scheduled = 0
    rendering = false
    pendingError = nil
    options = nil
    index = 0
    paused = false
    active = false
    status = "已停止"
  }
  func togglePause() {
    guard active else { return }
    paused.toggle()
    if paused {
      player.pause()
      status = "已暂停"
    } else {
      if scheduled > 0 {
        player.play()
        status = "正在朗读"
      }
      pump()
    }
  }
  private func pump() {
    guard active, !paused, let options else { return }
    if let pendingError {
      if scheduled == 0 { fail(pendingError) }
      return
    }
    guard !rendering else { return }
    guard index < sentences.count else {
      if scheduled == 0 {
        stop()
        status = "朗读完毕"
      }
      return
    }
    guard bufferedSeconds < 3 else { return }
    rendering = true
    if scheduled == 0 { status = options.provider == .local ? "正在准备声音…" : "正在生成 AI 语音…" }
    let id = generation
    let sentence = sentences[index]
    index += 1
    renderer.stream(sentence, options: options) { [weak self] buffer in
      guard let self, generation == id else { return }
      do { try play(buffer) } catch { fail(error) }
    } completion: { [weak self] result in
      guard let self, generation == id else { return }
      rendering = false
      if case .failure(let error) = result { pendingError = error }
      pump()
    }
  }
  private func play(_ buffer: AVAudioPCMBuffer) throws {
    if buffer.format.sampleRate != connectedRate {
      engine.stop()
      engine.connect(player, to: tempo, format: buffer.format)
      engine.connect(tempo, to: engine.mainMixerNode, format: buffer.format)
      connectedRate = buffer.format.sampleRate
    }
    if !engine.isRunning { try engine.start() }
    let id = generation
    let duration = Double(buffer.frameLength) / buffer.format.sampleRate
    scheduled += 1
    bufferedSeconds += duration
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self, self.generation == id else { return }
        self.scheduled -= 1
        self.bufferedSeconds = max(0, self.bufferedSeconds - duration)
        self.pump()
      }
    }
    if !paused {
      if !player.isPlaying { player.play() }
      status = "正在朗读"
    }
  }
  private func fail(_ error: Error) {
    stop()
    status = error.localizedDescription
  }
}
