import Cocoa
import FlutterMacOS

/// 简体/繁体互转。用系统 ICU 转换，不内置字表。
final class LumioTextConvertPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {}

  init(registrar: FlutterPluginRegistrar) {
    super.init()
    let channel = FlutterMethodChannel(
      name: "lumio/text_convert", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(self, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "convert" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
          let text = args["text"] as? String else {
      result(FlutterError(code: "invalidArguments", message: "缺少要转换的文本。", details: nil))
      return
    }
    let toTraditional = (args["to"] as? String ?? "traditional") == "traditional"
    let mutable = NSMutableString(string: text)
    let transform = toTraditional ? "Simplified-Traditional" : "Traditional-Simplified"
    CFStringTransform(mutable, nil, transform as CFString, false)
    result(mutable as String)
  }
}