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
  static let firstSeen = "teleprompter.firstSeen.v1"
  static let ids = ["com.lennywang1331.selfieprompt.annual","com.lennywang1331.selfieprompt.weekly"]
  /// 会员判定：StoreKit 当前权益里有年付/周付任一未撤销交易（含7天免费试用期内）。
  static func isMember() async -> Bool {
    for await item in Transaction.currentEntitlements {
      if case .verified(let tx) = item, ids.contains(tx.productID), tx.revocationDate == nil { return true }
    }
    return false
  }
  /// 试用是否已用完：订阅的 introductory offer 不再 eligible（试用过/过期）。
  static func trialUsed() async -> Bool {
    for product in (try? await Product.products(for: ids)) ?? [] {
      if let sub = product.subscription, sub.introductoryOffer != nil {
        return !(await sub.isEligibleForIntroOffer)
      }
    }
    return false
  }
  static func register(_ registrar: FlutterApplicationRegistrar) {
    let link = FlutterMethodChannel(name: "selfie_prompt/intro", binaryMessenger: registrar.messenger())
    channel = link
    link.setMethodCallHandler { call, result in
      Task { @MainActor in
        let first = call.method == "first"
        if ProcessInfo.processInfo.arguments.contains("--selftest") { result(nil); return }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: firstSeen) == nil {
          defaults.set(Date().timeIntervalSince1970, forKey: firstSeen)
        }
        var hard = false
        if first && defaults.bool(forKey: seen) {
          // 已看过引导：会员（含试用期内）不弹；试用已用完、或首次打开满7天仍非会员，
          // 弹付费墙且不给右上角的叉，只能订阅/恢复购买后关闭。
          if await isMember() { result(nil); return }
          let days = (Date().timeIntervalSince1970 - defaults.double(forKey: firstSeen)) / 86400
          guard await trialUsed() || days >= 7 else { result(nil); return }
          hard = true
        }
        guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
          .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
          root.presentedViewController == nil else { result(nil); return }
        let screen = IntroScreen()
        screen.first = first && !hard
        screen.hard = hard
        screen.language = call.arguments as? String ?? "en"
        screen.modalPresentationStyle = .fullScreen
        root.present(screen, animated: !first)
        result(nil)
      }
    }
  }

  private var first = true
  private var hard = false
  private var language = "en"
  private var web: WKWebView!
  private var products: [String: Product] = [:]
  private var busy = false
  private var ids: [String] { Self.ids }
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
    webView.evaluateJavaScript("localize(" + payload + ");" + (first ? "beginIntro()" : "showWall()") + (hard ? ";document.getElementById('dismiss').style.display='none'" : ""), completionHandler: nil)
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
  private func active() async -> Bool { await Self.isMember() }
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
    if action == "close" {
      // 硬付费墙没有叉；就算页面发来 close，非会员也不关。
      if hard { Task { if await active() { close(true) } }; return }
      close(true); return
    }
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
