import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // K12 Reader 自更新：把 IPA 地址交给 TrollStore 覆盖安装
    // （apple-magnifier://install?url=<IPA>，需在 TrollStore 设置里打开 URL Scheme Enabled）
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "K12Updater") {
      let channel = FlutterMethodChannel(
        name: "k12/updater", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "installIpa",
          let args = call.arguments as? [String: Any],
          let ipaUrl = args["ipaUrl"] as? String, !ipaUrl.isEmpty
        else {
          result(FlutterMethodNotImplemented)
          return
        }
        var comps = URLComponents()
        comps.scheme = "apple-magnifier"
        comps.host = "install"
        comps.queryItems = [URLQueryItem(name: "url", value: ipaUrl)]
        guard let url = comps.url else {
          result(false)
          return
        }
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
        }
      }
    }
  }
}
