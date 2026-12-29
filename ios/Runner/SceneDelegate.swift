import Flutter
import UIKit
import MediaPlayer

class SceneDelegate: FlutterSceneDelegate, UIDocumentPickerDelegate {
  private var trainingChannel: FlutterMethodChannel?
  private var handlers: [(MPRemoteCommand, Any)] = []

  private func setTransport(_ channel: FlutterMethodChannel, _ running: Bool?) {
    guard let running = running else {
      handlers.forEach { $0.0.removeTarget($0.1) }
      handlers.removeAll()
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
      return
    }
    if handlers.isEmpty {
      let center = MPRemoteCommandCenter.shared()
      for (command, name) in [(center.playCommand, "play"), (center.pauseCommand, "pause"),
                             (center.togglePlayPauseCommand, "toggle"),
                             (center.nextTrackCommand, "next"), (center.previousTrackCommand, "previous")] {
        let token = command.addTarget { _ in
          DispatchQueue.main.async { channel.invokeMethod(name, arguments: nil) }
          return .success
        }
        handlers.append((command, token))
      }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
      MPMediaItemPropertyTitle: "影子跟读",
      MPNowPlayingInfoPropertyPlaybackRate: running ? 1.0 : 0.0
    ]
  }

  private var pending: FlutterResult?

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    guard let root = window?.rootViewController as? FlutterViewController else { return }
    let training = FlutterMethodChannel(name: "srt_player/training", binaryMessenger: root.binaryMessenger)
    trainingChannel = training
    training.setMethodCallHandler { [weak self, weak training] call, reply in
      if call.method == "media", let training = training {
        self?.setTransport(training, call.arguments as? Bool)
        reply(nil)
        return
      }
      guard call.method == "awake" else { reply(FlutterMethodNotImplemented); return }
      UIApplication.shared.isIdleTimerDisabled = call.arguments as? Bool ?? false
      reply(nil)
    }
    let channel = FlutterMethodChannel(name: "srt_player/folders", binaryMessenger: root.binaryMessenger)
    channel.setMethodCallHandler { [weak self, weak root] call, reply in
      guard call.method == "pick" else { reply(FlutterMethodNotImplemented); return }
      guard let self = self, let root = root, self.pending == nil else {
        reply(FlutterError(code: "busy", message: "正在选择目录", details: nil))
        return
      }
      self.pending = reply
      let picker = UIDocumentPickerViewController(documentTypes: ["public.folder"], in: .open)
      picker.delegate = self
      root.present(picker, animated: true)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pending?(nil)
    pending = nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let reply = pending else { return }
    pending = nil
    guard let folder = urls.first else { reply(nil); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let access = folder.startAccessingSecurityScopedResource()
      defer { if access { folder.stopAccessingSecurityScopedResource() } }
      let fm = FileManager.default
      let stage = fm.temporaryDirectory.appendingPathComponent("srt-" + UUID().uuidString)
      do {
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files where ["mp3", "srt"].contains(file.pathExtension.lowercased()) {
          guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
          try fm.copyItem(at: file, to: stage.appendingPathComponent(file.lastPathComponent))
        }
        DispatchQueue.main.async { reply(["name": folder.lastPathComponent, "path": stage.path]) }
      } catch {
        try? fm.removeItem(at: stage)
        DispatchQueue.main.async {
          reply(FlutterError(code: "folder", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
}
