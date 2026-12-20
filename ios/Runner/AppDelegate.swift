import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let result = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    ReviewKitPlugin.scheduleOnLaunch()
    if ProcessInfo.processInfo.arguments.contains("--selftest") {
      let window = UIApplication.shared.windows.first
      SelftestRunner.shared.start(immediate: true, overlayIn: window)
    }
    return result
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    ReviewKitPlugin.register(engineBridge.applicationRegistrar)
    PromptCaptureBridge.shared.configure(registrar: engineBridge.applicationRegistrar)
  }
}
