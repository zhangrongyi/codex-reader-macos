import AVFoundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @ObservedObject var playback: Playback
  @AppStorage(ReadingScope.preferenceKey) var readingScope = ReadingScope.replyEnd
  @AppStorage("cloudOutsideCodex") var cloudOutsideCodex = false
  @AppStorage("provider") var provider = SpeechProvider.current()
  @AppStorage("doubaoSpeaker") var speaker = DoubaoVoice.speakers[0].0
  @AppStorage("doubaoCustomSpeaker") var customSpeaker = ""
  @AppStorage("doubaoTone") var tone = "自然"
  @AppStorage("doubaoInstruction") var instruction = ""
  @AppStorage("doubaoPitch") var cloudPitch = 0
  @AppStorage("doubaoRate") var cloudRate = 0
  @AppStorage("doubaoVolume") var cloudVolume = 0
  @AppStorage("voiceID") var voiceID = ""
  @AppStorage("pitch") var pitch = 1.0
  @AppStorage("region") var region = ""
  @AppStorage("style") var style = "calm"
  @AppStorage("degree") var degree = 1.0
  @State private var key = ""
  @State private var keyStatus = ""
  @State private var loginStatus = SMAppService.mainApp.status
  @State private var loginError = ""
  @State private var trusted = AXIsProcessTrusted()
  let preview: () -> Void
  let onModeChanged: () -> Void
  let voices = AVSpeechSynthesisVoice.speechVoices().filter {
    $0.language.lowercased().hasPrefix("zh")
  }
  .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  var body: some View {
    Form {
      Section("划词朗读") {
        Picker("Codex 朗读范围", selection: $readingScope) {
          Text("仅读选中文字").tag(ReadingScope.selection)
          Text("从选区读到回复结尾").tag(ReadingScope.replyEnd)
        }.pickerStyle(.segmented)
        Text("浏览器和其他应用仅读选中文字。").font(.caption)
        Toggle("登录 Mac 后自动启动", isOn: Binding(
          get: { loginStatus == .enabled || loginStatus == .requiresApproval },
          set: setLaunchAtLogin))
        if loginStatus == .requiresApproval {
          Button("在系统设置中允许自动启动") { SMAppService.openSystemSettingsLoginItems() }
        }
        if !loginError.isEmpty { Text(loginError).font(.caption) }
        HStack {
          Label(
            trusted ? "辅助功能已授权" : "需要辅助功能权限来定位选区",
            systemImage: trusted ? "checkmark.circle" : "lock")
          if !trusted {
            Button("打开系统设置") {
              _ = AXIsProcessTrustedWithOptions(
                ["AXTrustedCheckOptionPrompt": true] as CFDictionary)
              NSWorkspace.shared.open(
                URL(
                  string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
              )
            }
          }
        }
      }
      Section("声音") {
        Picker("朗读引擎", selection: $provider) {
          Text("本机").tag(SpeechProvider.local)
          Text("豆包 2.0").tag(SpeechProvider.doubao)
          Text("Azure AI").tag(SpeechProvider.azure)
        }.pickerStyle(.segmented)
          .onChange(of: provider) { _, _ in
            key = ""
            keyStatus = ""
            onModeChanged()
          }
        if provider != .local {
          Text(
            provider == .azure
              ? "朗读或试听时，文字会分段发送给 Azure Speech，按你的资源计费。" : "朗读或试听时，文字会分段发送给火山引擎豆包语音合成 2.0，使用你的额度。"
          ).font(.callout)
          Toggle("在其他应用中也使用云端语音", isOn: $cloudOutsideCodex)
          if provider == .azure { TextField("资源区域", text: $region, prompt: Text("例如 eastasia")) }
          HStack {
            SecureField("API Key", text: $key, prompt: Text("输入新密钥"))
            Button("保存密钥") {
              do {
                try KeyStore.save(
                  key.trimmingCharacters(in: .whitespacesAndNewlines), provider: provider)
                key = ""
                keyStatus = "已存入钥匙串"
              } catch { keyStatus = error.localizedDescription }
            }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("清除") {
              do {
                try KeyStore.save("", provider: provider)
                key = ""
                keyStatus = "已清除密钥"
              } catch { keyStatus = error.localizedDescription }
            }
          }
          if !keyStatus.isEmpty { Text(keyStatus).font(.caption) }
          if provider == .doubao {
            Picker("系统音色", selection: $speaker) {
              ForEach(DoubaoVoice.speakers, id: \.0) { Text($0.1 + " 2.0").tag($0.0) }
              Text("其他音色 ID…").tag("custom")
            }
            if speaker == "custom" { TextField("2.0 系统音色 ID", text: $customSpeaker) }
            Picker("语气", selection: $tone) {
              ForEach(DoubaoVoice.tones, id: \.self) { Text($0).tag($0) }
            }
            if tone == "自定义" {
              TextField("语音指令", text: $instruction, prompt: Text("像老师讲解，英文缩写慢一点"))
            }
            Stepper("音调  \(cloudPitch)", value: $cloudPitch, in: -12...12)
            Stepper("合成语速  \(100 + cloudRate)%", value: $cloudRate, in: -50...100, step: 5)
            Stepper("合成音量  \(100 + cloudVolume)%", value: $cloudVolume, in: -50...100, step: 5)
            Link(
              "打开火山音色库",
              destination: URL(string: "https://console.volcengine.com/speech/new/voices")!)
          } else {
            Picker("晓墨 · 语气", selection: $style) {
              ForEach(AzureSpeech.styles, id: \.0) { Text($0.1).tag($0.0) }
            }
            Slider(value: $degree, in: 0.1...2, step: 0.1) { Text("情绪强度  \(degree.formatted())") }
          }
        } else {
          Picker("音色", selection: $voiceID) {
            Text("系统普通话").tag("")
            ForEach(voices, id: \.identifier) {
              Text("\($0.name) · \($0.language)").tag($0.identifier)
            }
          }
          Slider(value: $pitch, in: 0.5...2, step: 0.1) { Text("音高  \(pitch.formatted())") }
        }
        HStack {
          Button("试听当前声音", action: preview)
          if playback.active { Button("停止", action: playback.stop) }
          Text(playback.status).font(.caption).textSelection(.enabled)
        }
      }
    }.formStyle(.grouped).frame(
      width: 500, height: provider == .doubao ? 640 : (provider == .azure ? 530 : 390)
    )
    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
      trusted = AXIsProcessTrusted()
      loginStatus = SMAppService.mainApp.status
    }
  }
  private func setLaunchAtLogin(_ enabled: Bool) {
    let service = SMAppService.mainApp
    loginError = ""
    do {
      if enabled {
        try service.register()
      } else {
        try service.unregister()
      }
    } catch {
      loginError = error.localizedDescription
    }
    loginStatus = service.status
  }
}
