import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let result = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    let immediate = ProcessInfo.processInfo.arguments.contains("--selftest")
    let window = UIApplication.shared.windows.first
    SelftestRunner.shared.start(immediate: immediate, overlayIn: window)
    return result
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    PromptCaptureBridge.shared.configure(registrar: engineBridge.applicationRegistrar)
  }
}
