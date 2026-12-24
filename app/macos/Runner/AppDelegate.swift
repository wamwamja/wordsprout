import Cocoa
import FlutterMacOS
import AVFoundation
import Network
import Security
import UniformTypeIdentifiers
import Darwin

@main
class AppDelegate: FlutterAppDelegate {
  private var recorder: AVAudioRecorder?
  private var recordingURL: URL?
  private var player: AVAudioPlayer?
  private let synthesizer = AVSpeechSynthesizer()
  private var recordTimer: Timer?
  private var syncDiscovery: LibraryDiscovery?
  /// The service name for generic-password items. The account argument names
  /// the provider; values never leave the Keychain except to the request that
  /// needs them.
  private let keychainService = "com.wordsprout.illustration"

  override func applicationWillFinishLaunching(_ notification: Notification) {
    // Focus an existing copy instead of opening a second database connection.
    if let bundleIdentifier = Bundle.main.bundleIdentifier {
      let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
      if let other = others.first(where: { $0.processIdentifier != getpid() }) {
        other.activate(options: [.activateIgnoringOtherApps])
        NSApp.terminate(nil)
        return
      }
    }
    super.applicationWillFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  func handlePlatformCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "deviceName":
      result(Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
    case "discoverSyncHosts":
      guard syncDiscovery == nil else {
        result(FlutterError(code: "discovery_busy", message: "正在搜索词库同步服务器", details: nil))
        return
      }
      let discovery = LibraryDiscovery { [weak self] value in
        self?.syncDiscovery = nil
        result(value)
      }
      syncDiscovery = discovery
      discovery.start()
    case "pickImage":
      pickFile(extensions: ["png", "jpg", "jpeg", "webp", "gif"], result: result)
    case "readClipboardImage":
      result(readClipboardImage())
    case "pickAudio":
      pickFile(extensions: ["m4a"], result: result)
    case "pickBackupFile":
      pickFile(extensions: ["zip"], result: result)
    case "pickSyncInvitation":
      pickFile(extensions: ["json"], result: result)
    case "pickSnapshotFile":
      pickFile(extensions: ["db", "sqlite", "sqlite3"], result: result)
    case "chooseExportPath":
      let arguments = call.arguments as? [String: Any]
      let suggested = arguments?["suggestedName"] as? String ?? "词芽备份.zip"
      chooseExportPath(suggested: suggested, result: result)
    case "openPath":
      let arguments = call.arguments as? [String: Any]
      if let path = arguments?["path"] as? String {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
      }
      result(nil)
    case "startRecording":
      startRecording(result: result)
    case "stopRecording":
      result(stopRecording())
    case "playAudio":
      let arguments = call.arguments as? [String: Any]
      if let path = arguments?["path"] as? String {
        playAudio(path: path)
      }
      result(nil)
    case "speak":
      let arguments = call.arguments as? [String: Any]
      if let text = arguments?["text"] as? String {
        speak(text: text)
      }
      result(nil)
    case "stopAudio":
      stopAudio()
      result(nil)
    case "keychainRead":
      guard let arguments = call.arguments as? [String: Any],
            let account = arguments["account"] as? String,
            !account.isEmpty else {
        result(FlutterError(code: "invalid_account", message: "缺少密钥名称", details: nil))
        return
      }
      keychainRead(account: account, result: result)
    case "keychainSave":
      guard let arguments = call.arguments as? [String: Any],
            let account = arguments["account"] as? String,
            !account.isEmpty,
            let value = arguments["value"] as? String else {
        result(FlutterError(code: "invalid_secret", message: "密钥内容无效", details: nil))
        return
      }
      keychainSave(account: account, value: value, result: result)
    case "keychainDelete":
      guard let arguments = call.arguments as? [String: Any],
            let account = arguments["account"] as? String,
            !account.isEmpty else {
        result(FlutterError(code: "invalid_account", message: "缺少密钥名称", details: nil))
        return
      }
      keychainDelete(account: account, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Keychain

  private func keychainQuery(account: String) -> [String: Any] {
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
    ]
  }

  private func keychainRead(account: String, result: @escaping FlutterResult) {
    var query = keychainQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data,
            let value = String(data: data, encoding: .utf8) else {
        result(FlutterError(code: "keychain_read_failed",
                            message: "钥匙串里的密钥无法读取",
                            details: nil))
        return
      }
      result(value)
    case errSecItemNotFound:
      result(nil)
    default:
      result(FlutterError(code: "keychain_read_failed",
                          message: "无法读取钥匙串（\(status)）",
                          details: nil))
    }
  }

  private func keychainSave(account: String, value: String,
                            result: @escaping FlutterResult) {
    guard let data = value.data(using: .utf8) else {
      result(FlutterError(code: "keychain_save_failed",
                          message: "密钥无法编码",
                          details: nil))
      return
    }
    let query = keychainQuery(account: account)
    let attributes: [String: Any] = [kSecValueData as String: data]
    var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var item = query
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      status = SecItemAdd(item as CFDictionary, nil)
    }
    if status == errSecSuccess {
      result(true)
    } else {
      result(FlutterError(code: "keychain_save_failed",
                          message: "无法保存到钥匙串（\(status)）",
                          details: nil))
    }
  }

  private func keychainDelete(account: String, result: @escaping FlutterResult) {
    let status = SecItemDelete(keychainQuery(account: account) as CFDictionary)
    if status == errSecSuccess || status == errSecItemNotFound {
      result(true)
    } else {
      result(FlutterError(code: "keychain_delete_failed",
                          message: "无法从钥匙串删除密钥（\(status)）",
                          details: nil))
    }
  }

  /// Writes the image currently on the system pasteboard to a temporary PNG so
  /// the Dart layer can validate/crop it exactly like a picked file. Returns
  /// nil when the pasteboard does not contain an image.
  private func readClipboardImage() -> String? {
    let pasteboard = NSPasteboard.general
    var pngData: Data?
    if let png = pasteboard.data(forType: .png) {
      pngData = png
    } else if let tiff = pasteboard.data(forType: .tiff),
              let imageRep = NSBitmapImageRep(data: tiff),
              let png = imageRep.representation(using: .png, properties: [:]) {
      pngData = png
    } else if let objects = pasteboard.readObjects(forClasses: [NSImage.self], options: nil),
              let image = objects.first as? NSImage,
              let tiff = image.tiffRepresentation,
              let imageRep = NSBitmapImageRep(data: tiff),
              let png = imageRep.representation(using: .png, properties: [:]) {
      pngData = png
    } else if let objects = pasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] {
      for url in objects {
        if let image = NSImage(contentsOf: url),
           let tiff = image.tiffRepresentation,
           let imageRep = NSBitmapImageRep(data: tiff),
           let png = imageRep.representation(using: .png, properties: [:]) {
          pngData = png
          break
        }
      }
    }
    guard let data = pngData else { return nil }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wordsprout-paste-\(UUID().uuidString).png")
    do {
      try data.write(to: url, options: .atomic)
      return url.path
    } catch {
      return nil
    }
  }

  private func pickFile(extensions: [String], result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
    panel.message = "选择词芽要使用的文件"
    NSApp.activate(ignoringOtherApps: true)
    let response = panel.runModal()
    if response == .OK, let url = panel.url {
      result(url.path)
    } else {
      result(nil)
    }
  }

  private func chooseExportPath(suggested: String, result: @escaping FlutterResult) {
    let panel = NSSavePanel()
    panel.canCreateDirectories = true
    panel.allowedContentTypes = [UTType.zip]
    panel.nameFieldStringValue = suggested
    panel.message = "选择完整备份的保存位置"
    NSApp.activate(ignoringOtherApps: true)
    let response = panel.runModal()
    if response == .OK, let url = panel.url {
      result(url.path)
    } else {
      result(nil)
    }
  }

  private func startRecording(result: @escaping FlutterResult) {
    let start = { [weak self] in
      guard let self = self else { return }
      do {
        self.stopAudio()
        let url = FileManager.default.temporaryDirectory
          .appendingPathComponent("wordsprout-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
          AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
          AVSampleRateKey: 44100.0,
          AVNumberOfChannelsKey: 1,
          AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
          result(FlutterError(code: "record_failed", message: "无法开始录音", details: nil))
          return
        }
        self.recorder = recorder
        self.recordingURL = url
        self.recordTimer?.invalidate()
        self.recordTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) {
          [weak self] _ in
          self?.recorder?.stop()
        }
        result(true)
      } catch {
        result(FlutterError(code: "record_failed", message: error.localizedDescription, details: nil))
      }
    }

    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
      start()
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        DispatchQueue.main.async {
          if granted {
            start()
          } else {
            result(FlutterError(code: "microphone_denied", message: "麦克风权限被拒绝", details: nil))
          }
        }
      }
    default:
      result(FlutterError(code: "microphone_denied", message: "麦克风权限被拒绝", details: nil))
    }
  }

  private func stopRecording() -> String? {
    recordTimer?.invalidate()
    recordTimer = nil
    if let recorder = recorder, recorder.isRecording {
      recorder.stop()
    }
    recorder = nil
    let path = recordingURL?.path
    recordingURL = nil
    return path
  }

  private func playAudio(path: String) {
    stopAudio()
    do {
      let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
      player.prepareToPlay()
      player.play()
      self.player = player
    } catch {
      // Missing or unreadable audio is not fatal; the UI falls back to TTS.
    }
  }

  private func speak(text: String) {
    stopAudio()
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
    utterance.rate = 0.45
    synthesizer.speak(utterance)
  }

  private func stopAudio() {
    player?.stop()
    player = nil
    synthesizer.stopSpeaking(at: .immediate)
  }
}

/// Addresses from discovery are hints. Pairing and subsequent HTTPS requests
/// still verify the server's key.
private final class LibraryDiscovery: NSObject, NetServiceDelegate {
  private let browser = NWBrowser(
    for: .bonjourWithTXTRecord(type: "_wordsprout-sync._tcp", domain: "local."),
    using: .tcp
  )
  private let completion: FlutterResult
  private var services: Set<String> = []
  private var pending: [String: NetService] = [:]
  private var hosts: [String: [String: String]] = [:]
  private var browserError: NWError?
  private var timer: Timer?
  private var finished = false

  init(completion: @escaping FlutterResult) {
    self.completion = completion
  }

  func start() {
    browser.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready:
        self?.browserError = nil
      case .waiting(let error), .failed(let error):
        self?.browserError = error
      default:
        break
      }
    }
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      self?.update(results)
    }
    browser.start(queue: .main)
    timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
      self?.finish()
    }
  }

  private func update(_ results: Set<NWBrowser.Result>) {
    guard !finished else { return }
    var names: Set<String> = []
    for result in results {
      guard case .service(let name, _, let domain, _) = result.endpoint else { continue }
      names.insert(name)
      if case .bonjour(let record) = result.metadata,
         let address = record["ipv4"], let port = record["port"].flatMap(Int.init),
         let host = makeHost(name: name, address: address, port: port, id: record["server_id"]) {
        pending.removeValue(forKey: name)?.stop()
        hosts[name] = host
      } else if pending[name] == nil && hosts[name] == nil {
        // Older servers may only publish the address through SRV and A records.
        let service = NetService(domain: domain, type: "_wordsprout-sync._tcp.", name: name)
        service.delegate = self
        pending[name] = service
        service.resolve(withTimeout: 3)
      }
    }
    for name in services.subtracting(names) {
      pending.removeValue(forKey: name)?.stop()
      hosts.removeValue(forKey: name)
    }
    services = names
  }

  private func makeHost(name: String, address: String, port: Int, id: String?) -> [String: String]? {
    guard let ip = IPv4Address(address), ip.interface == nil, ip != .any,
          let first = ip.rawValue.first, first < 224, (1...65535).contains(port) else { return nil }
    return ["name": name, "address": "\(ip):\(port)", "server_id": id ?? ""]
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard !finished, pending[sender.name] === sender else { return }
    let address = sender.addresses?.compactMap { data -> String? in
      data.withUnsafeBytes { raw in
        guard raw.count >= MemoryLayout<sockaddr_in>.size,
              let pointer = raw.bindMemory(to: sockaddr.self).baseAddress,
              pointer.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        let capacity = Int(NI_MAXHOST)
        var host = [CChar](repeating: 0, count: capacity)
        let status = getnameinfo(pointer, socklen_t(raw.count), &host,
                                 socklen_t(capacity), nil, 0, NI_NUMERICHOST)
        return status == 0 ? String(cString: host) : nil
      }
    }.first
    guard let address else { return }
    let items = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
    let id = items["server_id"].flatMap { String(data: $0, encoding: .utf8) }
    hosts[sender.name] = makeHost(name: sender.name, address: address, port: sender.port, id: id)
  }

  private func finish() {
    guard !finished else { return }
    finished = true
    timer?.invalidate()
    browser.cancel()
    pending.values.forEach { $0.stop() }
    pending.removeAll()
    if !hosts.isEmpty {
      completion(Array(hosts.values))
    } else if case .dns(let status)? = browserError, status == kDNSServiceErr_PolicyDenied {
      completion(FlutterError(code: "sync_local_network_denied",
        message: "请在 Mac 的「系统设置 → 隐私与安全性 → 本地网络」中允许词芽访问，再重新搜索。",
        details: nil))
    } else if !services.isEmpty {
      completion(FlutterError(code: "sync_address_unresolved",
        message: "发现了词库同步服务器，但无法解析地址。请手动输入配对窗口显示的地址。",
        details: nil))
    } else if browserError != nil {
      completion(FlutterError(code: "sync_discovery_failed",
        message: "无法搜索词库同步服务器。请重试，或手动输入配对窗口显示的地址。",
        details: nil))
    } else {
      completion([])
    }
  }
}
