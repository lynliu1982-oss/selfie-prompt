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
  /// 唯一的7天标准：首次打开时间存钥匙串（删App不清、重装不重置），
  /// 满7天且非会员就弹无叉付费墙。试用期内是会员、不弹；试用过期
  /// 非会员且首次打开早已满7天，同样弹。不再另设苹果试用资格判定。
  static func firstSeenDate() -> Date {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.lennywang1331.selfieprompt",
      kSecAttrAccount as String: firstSeen,
      kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
       let data = item as? Data,
       let stamp = Double(String(decoding: data, as: UTF8.self)) {
      return Date(timeIntervalSince1970: stamp)
    }
    // 老版本存在 UserDefaults 的首次时间迁过来，没有就以现在为首次。
    let legacy = UserDefaults.standard.double(forKey: firstSeen)
    let date = legacy > 0 ? Date(timeIntervalSince1970: legacy) : Date()
    let add: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.lennywang1331.selfieprompt",
      kSecAttrAccount as String: firstSeen,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
      kSecValueData as String: Data(String(date.timeIntervalSince1970).utf8),
    ]
    SecItemAdd(add as CFDictionary, nil)
    return date
  }
  static func register(_ registrar: FlutterApplicationRegistrar) {
    let link = FlutterMethodChannel(name: "selfie_prompt/intro", binaryMessenger: registrar.messenger())
    channel = link
    link.setMethodCallHandler { call, result in
      Task { @MainActor in
        let first = call.method == "first"
        if ProcessInfo.processInfo.arguments.contains("--selftest") { result(nil); return }
        let defaults = UserDefaults.standard
        let firstDate = firstSeenDate()
        var hard = false
        if first && defaults.bool(forKey: seen) {
          // 已看过引导：会员（含试用期内）不弹；首次打开满7天仍非会员，
          // 弹付费墙且不给右上角的叉，只能订阅/恢复购买后关闭。
          if await isMember() { result(nil); return }
          guard Date().timeIntervalSince(firstDate) >= 7 * 86400 else { result(nil); return }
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
