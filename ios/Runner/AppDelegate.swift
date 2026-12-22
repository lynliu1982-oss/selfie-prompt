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
    IntroScreen.register(engineBridge.applicationRegistrar)
    PromptCaptureBridge.shared.configure(registrar: engineBridge.applicationRegistrar)
  }
}

import WebKit
import StoreKit

@MainActor
private final class IntroScreen: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
  static var channel: FlutterMethodChannel?
  static let seen = "teleprompter.intro.v1"
  static func register(_ registrar: FlutterApplicationRegistrar) {
    let link = FlutterMethodChannel(name: "selfie_prompt/intro", binaryMessenger: registrar.messenger())
    channel = link
    link.setMethodCallHandler { call, result in
      Task { @MainActor in
        let first = call.method == "first"
        if first && (UserDefaults.standard.bool(forKey: seen) || ProcessInfo.processInfo.arguments.contains("--selftest")) {
          result(nil); return
        }
        guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
          .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
          root.presentedViewController == nil else { result(nil); return }
        let screen = IntroScreen()
        screen.first = first
        screen.language = call.arguments as? String ?? "en"
        screen.modalPresentationStyle = .fullScreen
        root.present(screen, animated: !first)
        result(nil)
      }
    }
  }

  private var first = true
  private var language = "en"
  private var web: WKWebView!
  private var products: [String: Product] = [:]
  private var busy = false
  // Replace with the provisioned App Store Connect identifiers before release.
  private let ids = ["com.lennywang1331.selfieprompt.annual","com.lennywang1331.selfieprompt.weekly"]
  override func viewDidLoad() {
    super.viewDidLoad()
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.userContentController.add(self, name: "intro")
    web = WKWebView(frame: view.bounds, configuration: config)
    web.autoresizingMask = [.flexibleWidth,.flexibleHeight]
    web.scrollView.contentInsetAdjustmentBehavior = .never
    web.navigationDelegate = self
    view.addSubview(web)
    let key = FlutterDartProject.lookupKey(forAsset: "assets/onboarding/index.html")
    let framework = Bundle.main.bundleURL.appendingPathComponent("Frameworks/App.framework")
    let candidates = [Bundle.main.bundleURL.appendingPathComponent(key),
      framework.appendingPathComponent("flutter_assets/assets/onboarding/index.html")]
    guard let url = candidates.first(where: {FileManager.default.fileExists(atPath: $0.path)}) else {
      DispatchQueue.main.async { self.close(false) }; return
    }
    web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    let payload = (try? JSONEncoder().encode(language)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"en\""
    webView.evaluateJavaScript("localize(" + payload + ");" + (first ? "beginIntro()" : "showWall()"), completionHandler: nil)
    Task { await refresh() }
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { close(false) }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { close(false) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { close(false) }
  private func close(_ complete: Bool) {
    if complete { UserDefaults.standard.set(true, forKey: Self.seen) }
    web.configuration.userContentController.removeScriptMessageHandler(forName: "intro")
    dismiss(animated: true)
  }
  private func emit(_ value: [String:Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: value),
          let json = String(data:data,encoding:.utf8) else { return }
    web.evaluateJavaScript("receiveStore(" + json + ")", completionHandler: nil)
  }
  private func active() async -> Bool {
    for await item in Transaction.currentEntitlements {
      if case .verified(let tx) = item, ids.contains(tx.productID), tx.revocationDate == nil { return true }
    }
    return false
  }
  private func refresh() async {
    if await active() { emit(["active":true]); return }
    var info = [String:Any]()
    for product in (try? await Product.products(for: ids)) ?? [] {
      guard let sub = product.subscription, sub.subscriptionPeriod.value == 1 else {continue}
      let annual = product.id == ids[0]
      guard sub.subscriptionPeriod.unit == (annual ? .year : .week) else {continue}
      let key = annual ? "year" : "week"
      products[key] = product
      var trial = false
      if let offer = sub.introductoryOffer, offer.paymentMode == .freeTrial, offer.periodCount == 1,
         (offer.period.unit == .week && offer.period.value == 1 || offer.period.unit == .day && offer.period.value == 7) {
        trial = await sub.isEligibleForIntroOffer
      }
      info[key] = ["price":product.displayPrice,"weekly":(product.price / Decimal(52)).formatted(product.priceFormatStyle),"trial":trial]
    }
    emit(["plans":info])
  }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
          let action = message.body as? String else {return}
    if action == "close" {close(true); return}
    if action == "terms" {
      UIApplication.shared.open(URL(string:"https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
      return
    }
    guard !busy else {return}
    busy = true
    Task {
      defer { busy = false; emit(["idle":true]) }
      do {
        if action == "restore" {
          try await AppStore.sync()
          if await active() {close(true)} else {emit(["message":"none"])}
        } else if let p = products[action] {
          switch try await p.purchase() {
          case .success(.verified(let tx)):
            await tx.finish()
            if await active() {close(true)}
          case .userCancelled: break
          case .pending: emit(["message":"pending"])
          default: emit(["message":"failed"])
          }
        }
      } catch { emit(["message":"retry"]) }
    }
  }
}
