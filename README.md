# Codex 划词朗读

在 macOS 版 Codex 的回复里选中几个字，点击「从这里朗读」，即可从选区首字听到该条回复结尾。播放时可继续在 Codex 工作，暂停、继续、停止和变速都在菜单栏的气泡图标中。

## 安装

需要 macOS 14 或更高版本，以及支持 Swift 5.10 或更高版本的 Xcode 或命令行开发工具。在终端运行以下命令，从源码构建并安装到当前用户的应用目录。

```sh
git clone https://github.com/zhangrongyi/codex-reader-macos.git
cd codex-reader-macos
./scripts/build-app.sh
mkdir -p ~/Applications
ditto .build/app/CodexReader.app ~/Applications/CodexReader.app
open ~/Applications/CodexReader.app
```

首次打开后，进入「声音与权限」，按提示在「系统设置 → 隐私与安全性 → 辅助功能」中允许 CodexReader。若列表里尚未出现它，点加号添加刚安装的应用。再次打开应用，或点击菜单栏气泡中的「声音与权限…」，都可以调整设置。

## 使用

1. 在「声音与权限… → 朗读范围」选择「仅读选中文字」或「从选区读到回复结尾」。回到 Codex 划词，点击选区旁的「仅读选区」或「从这里朗读」。设置会自动保存，默认从选区读到本条回复结尾。若客户端仅公开了选区，两种模式都会仅读选中文字。
2. 点菜单栏气泡暂停、继续、停止或切换 0.75× 至 2× 播放速度。变速会即时生效。朗读过程中重新划词并点击，即可切换起点。
3. 默认使用本机语音。选择已安装的中文音色即可离线朗读。云端语音需自行提供服务商凭证。

## 豆包语音合成 2.0

在「声音与权限」选择「豆包 2.0」，填入自己在**豆包语音**控制台创建的 API Key，点「保存密钥」，再点「试听当前声音」。请求使用 `seed-tts-2.0` 和流式 HTTP 接口。[豆包语音 API Key 管理](https://console.volcengine.com/speech/new/setting/apikeys?projectName=default) · [官方快速入门](https://docs.volcengine.com/docs/doubao-voice/quick-start-new-console?lang=zh)

| 设置 | 用法 |
| --- | --- |
| 系统音色 | 可选 Vivi、小何、云舟、魅力女友，也可输入其他兼容的 2.0 系统音色 ID |
| 语气 | 自然、平静讲解、温柔、活泼，或输入自己的朗读指令。实际表现随音色与文字而异 |
| 音调 | 从 −12 到 +12，0 为默认 |
| 合成语速、合成音量 | 50% 至 200%，100% 为默认。更改后可试听或重新开始朗读 |

选择云端引擎后，点击朗读或试听会把待合成的文字及所选语气指令分段发给服务商。API Key 存在 macOS 钥匙串。助手在内存中处理文字和音频，在本机保存声音及速度偏好。使用前请在控制台核对免费额度及后付费状态。已开通后付费的项目可能在额度耗尽后产生费用。助手也支持已有的 Azure Speech 资源，可在设置中配置区域与密钥。

## 开发与验证

项目使用 Swift、SwiftUI、AppKit、macOS 辅助功能接口和 AVFoundation。它作为独立应用运行，Codex 客户端更新后，如果消息的辅助功能结构变化，选区或回复边界识别可能需要在 `Accessibility.swift` 中适配。

```sh
swift test
./scripts/build-app.sh
```

测试覆盖云端请求与音频解码、本机中文语音、播放控制和选区边界。要运行可选的真实选区测试，在独立 Chromium 窗口打开 `Tests/Fixtures/selection.html`，启用渲染器辅助功能，将该浏览器主进程 PID 设为 `READER_FIXTURE_PID` 后运行 `swift test`。

构建脚本优先使用可用的 Apple Development 签名，亦支持通过 `SIGN_IDENTITY` 指定签名身份，或用 `SIGN_IDENTITY=-` 进行本机临时签名。升级时请先退出菜单栏助手，再安装至同一路径。签名发生变化后，macOS 可能要求重新授权辅助功能或钥匙串。

本项目以 [MIT 许可证](LICENSE) 发布。
