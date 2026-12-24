import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var platformChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let engine = FlutterEngine(name: "wordsprout", project: nil, allowHeadlessExecution: false)
    // Dart reads the device name and pairing credentials during startup.
    let channel = FlutterMethodChannel(name: "wordsprout/platform", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { call, result in
      guard let delegate = NSApp.delegate as? AppDelegate else {
        result(FlutterError(code: "platform_unavailable", message: "词芽的系统接口还未就绪，请重新打开词芽。", details: nil))
        return
      }
      delegate.handlePlatformCall(call, result: result)
    }
    platformChannel = channel
    let flutterViewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.minSize = NSSize(width: 920, height: 640)
    self.setContentSize(NSSize(width: 1180, height: 780))
    self.title = "词芽"
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
