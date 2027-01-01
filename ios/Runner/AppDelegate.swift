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
final class IntroScreen: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
  static var channel: FlutterMethodChannel?
  static let seen = "teleprompter.intro.v1"
  static let firstSeen = "teleprompter.firstSeen.v1"
  static let ids = ["com.lennywang1331.selfieprompt.annual","com.lennywang1331.selfieprompt.weekly2"]
  /// 会员判定：StoreKit 当前权益里有年付/周付任一未撤销交易（含7天免费试用期内）。
  static func isMember() async -> Bool {
    for await item in Transaction.currentEntitlements {
      if case .verified(let tx) = item, ids.contains(tx.productID), tx.revocationDate == nil { return true }
    }
    return false
  }
  /// 唯一的7天标准：首次打开时间存钥匙串（手机本地，删App不清、重装不重置），
  /// 满7天且非会员弹无叉付费墙。试用期内是会员、不弹。不联网、不问苹果。
  static func firstSeenDate() -> Date {
    if let stamp = keychainStamp() { return Date(timeIntervalSince1970: stamp) }
    // 旧版计数器里的时间迁过来，没有就以现在为首次。
    let legacy = UserDefaults.standard.double(forKey: firstSeen)
    let date = legacy > 0 ? Date(timeIntervalSince1970: legacy) : Date()
    saveKeychainStamp(date.timeIntervalSince1970)
    return date
  }
  private static func keychainStamp() -> Double? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.lennywang1331.selfieprompt",
      kSecAttrAccount as String: firstSeen,
      kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data else { return nil }
    return Double(String(decoding: data, as: UTF8.self))
  }
  static func saveKeychainStamp(_ stamp: Double) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.lennywang1331.selfieprompt",
      kSecAttrAccount as String: firstSeen,
    ]
    SecItemDelete(query as CFDictionary)
    var add = query
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    add[kSecValueData as String] = Data(String(stamp).utf8)
    SecItemAdd(add as CFDictionary, nil)
  }
  /// 设备号：代码随机生成存钥匙串，删App重装不变。
  static func deviceId() -> String {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.lennywang1331.selfieprompt",
      kSecAttrAccount as String: "teleprompter.deviceId.v1", kSecReturnData as String: true]
    var item: CFTypeRef?
    if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
       let data = item as? Data, let id = String(data: data, encoding: .utf8) { return id }
    let id = UUID().uuidString
    var add = query; add.removeValue(forKey: kSecReturnData as String)
    add[kSecValueData as String] = Data(id.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(add as CFDictionary, nil)
    return id
  }
  /// 原生侧使用计数（付费墙叉/开始试用/剪辑删除），Dart 定时合并上传。
  static func bumpUsage(_ field: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    let key = "\(f.string(from: Date())).\(field)"
    var counts = UserDefaults.standard.dictionary(forKey: "usage.counts") ?? [:]
    counts[key] = (counts[key] as? Int ?? 0) + 1
    UserDefaults.standard.set(counts, forKey: "usage.counts")
  }
  static func register(_ registrar: FlutterApplicationRegistrar) {
    let link = FlutterMethodChannel(name: "selfie_prompt/intro", binaryMessenger: registrar.messenger())
    channel = link
    link.setMethodCallHandler { call, result in
      Task { @MainActor in
        // 开发者页面：查/调试用天数（首次打开时间）。中文页在 Flutter 侧。
        if call.method == "deviceId" { result(deviceId()); return }
        if call.method == "usageCounts" {
          result(UserDefaults.standard.dictionary(forKey: "usage.counts") ?? [:]); return
        }
        if call.method == "usageClear" {
          UserDefaults.standard.removeObject(forKey: "usage.counts"); result(nil); return
        }
        if call.method == "devInfo" {
          let firstDate = firstSeenDate()
          result(["days": Date().timeIntervalSince(firstDate) / 86400,
                  "member": await isMember(),
                  "productLog": UserDefaults.standard.string(forKey: "dev.productLog") ?? "还没有记录：打开一次付费墙再来看"])
          return
        }
        if call.method == "devSetDays" {
          let days = (call.arguments as? NSNumber)?.doubleValue ?? 0
          saveKeychainStamp(Date().timeIntervalSince1970 - days * 86400)
          result(nil)
          return
        }
        let first = call.method == "first"
        if ProcessInfo.processInfo.arguments.contains("--selftest") { result(nil); return }
        let defaults = UserDefaults.standard
        let firstDate = firstSeenDate()
        var hard = false
        if first && defaults.bool(forKey: seen) {
          // 已看过引导：非会员每次冷启动都弹付费墙；首次打开满7天后
          // 不给右上角的叉，只能订阅/恢复购买后关闭。会员（含试用期内）不弹。
          if await isMember() { result(nil); return }
          hard = Date().timeIntervalSince(firstDate) >= 7 * 86400
        }
        guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
          .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
          root.presentedViewController == nil else { result(nil); return }
        let screen = IntroScreen()
        // 冷启动只有没看过引导才播引导；看过的一律直接付费墙。
        screen.first = first && !defaults.bool(forKey: seen)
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
    // 苹果有时只返回一个产品（周付常见），缺哪个就隔几秒重试，最多约30秒。
    for attempt in 0..<8 {
      await loadProducts()
      if products.count == ids.count || attempt == 7 { break }
      try? await Task.sleep(nanoseconds: 4_000_000_000)
    }
  }
  private func loadProducts() async {
    var info = [String:Any]()
    var returned: [Product] = []
    var errorText = ""
    do { returned = try await Product.products(for: ids) }
    catch { errorText = "\(error)" }
    // 开发者页记录：向苹果要了什么、苹果回了什么，分清是苹果没给还是代码问题。
    let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
    let line = "\(stamp) 要：\(ids.joined(separator: ","))｜苹果回：\(returned.map(\.id).joined(separator: ","))\(errorText.isEmpty ? "" : "｜报错：\(errorText)")"
    let old = UserDefaults.standard.string(forKey: "dev.productLog") ?? ""
    UserDefaults.standard.set(String((line + "\n" + old).prefix(3000)), forKey: "dev.productLog")
    for product in returned {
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
  /// 开发者页面：付费墙左上角 logo 连点7下进入，调已用天数（首次打开时间存钥匙串）。
  private func showDevPanel() {
    let days = Date().timeIntervalSince(Self.firstSeenDate()) / 86400
    let sheet = UIAlertController(title: "开发者页面",
      message: String(format: "已用 %.2f 天（满7天无叉墙）", days), preferredStyle: .actionSheet)
    func set(_ d: Double) { Self.saveKeychainStamp(Date().timeIntervalSince1970 - d * 86400) }
    sheet.addAction(UIAlertAction(title: "天数归零（从头算7天）", style: .default) { _ in set(0) })
    sheet.addAction(UIAlertAction(title: "天数打满（满7天，无叉墙）", style: .default) { _ in set(7) })
    sheet.addAction(UIAlertAction(title: "减1天", style: .default) { _ in set(max(0, days - 1)) })
    sheet.addAction(UIAlertAction(title: "加1天", style: .default) { _ in set(days + 1) })
    sheet.addAction(UIAlertAction(title: "关闭", style: .cancel))
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = view; pop.sourceRect = CGRect(x: 40, y: 80, width: 1, height: 1)
    }
    present(sheet, animated: true)
  }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
          let action = message.body as? String else {return}
    if action == "close" {
      // 硬付费墙没有叉；就算页面发来 close，非会员也不关。
      if hard { Task { if await active() { close(true) } }; return }
      Self.bumpUsage("paywall_close"); close(true); return
    }
    if action == "refresh" { Task { await refresh() }; return }
    if action == "dev" { showDevPanel(); return }
    if action == "privacy" {
      let files = ["zh": "PRIVACY.zh-Hans.md", "zh-Hant": "PRIVACY.zh-Hant.md",
                   "ja": "PRIVACY.ja.md", "ko": "PRIVACY.ko.md", "es": "PRIVACY.es.md",
                   "fr": "PRIVACY.fr.md", "de": "PRIVACY.de.md", "pt": "PRIVACY.pt-BR.md"]
      let file = files[language] ?? "PRIVACY.md"
      UIApplication.shared.open(URL(string: "https://github.com/lynliu1982-oss/selfie-prompt/blob/main/\(file)")!)
      return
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
        } else if action == "year" || action == "week" {
          // 用户选哪个，就向苹果要哪个，拿到直接买。不提前全拿、不反复拿。
          let wanted = action == "year" ? Self.ids[0] : Self.ids[1]
          guard let p = try await Product.products(for: [wanted]).first else {
            emit(["message":"retry","error":"Apple returned no product for \(wanted)"])
            return
          }
          switch try await p.purchase() {
          case .success(.verified(let tx)):
            Self.bumpUsage("trial_start")
            await tx.finish()
            if await active() {close(true)}
          case .userCancelled: break
          case .pending: emit(["message":"pending"])
          default: emit(["message":"failed"])
          }
        }
      } catch { emit(["message":"retry","error":"\(error)"]) }
    }
  }
}
