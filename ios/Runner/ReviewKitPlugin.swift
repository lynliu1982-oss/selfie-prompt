// Adapted from lynliu1982-oss/app-review-kit @ 5cb2bbc56c7f9feeb849d6c8d2acc7a8147a3379
// Flutter bridge for this target only. Never accept an App Store ID from Dart.
import UIKit
import StoreKit
import Flutter

@MainActor
final class ReviewKitPlugin: NSObject {
    private static let bundle = "com.lennywang1331.selfieprompt"
    private static let openedKey = "reviewKit." + bundle + ".opened"
    private static var enabled: Bool { Bundle.main.bundleIdentifier == bundle }
    private static var opened: Bool { UserDefaults.standard.bool(forKey: openedKey) }
    private static var channel: FlutterMethodChannel?
    private static var dismissed = false
    private static var opening = false

    static func register(_ registrar: FlutterApplicationRegistrar) {
        let bridge = FlutterMethodChannel(name:"selfie_prompt/review",binaryMessenger:registrar.messenger())
        channel = bridge
        bridge.setMethodCallHandler { call, result in
            Task { @MainActor in
                switch call.method {
                case "status":
                    result(enabled && !dismissed && !opened)
                case "dismiss":
                    dismissed = true
                    result(nil)
                case "openReview":
                    let success = await openReview()
                    result(success)
                default:
                    result(FlutterMethodNotImplemented)
                }
            }
        }
    }

    private struct Lookup: Decodable {
        struct Product: Decodable {
            let bundleId: String
            let trackId: UInt64
        }
        let results: [Product]
    }

    // A verified signed transaction takes priority. Otherwise query by exact bundle ID.
    private static func resolveID() async -> UInt64? {
        guard enabled else { return nil }
        if #available(iOS 16.0, *),
           let result = try? await AppTransaction.shared,
           case .verified(let transaction) = result {
            guard transaction.bundleID == bundle else { return nil }
            if let id = transaction.appID, id > 0 { return id }
        }
        var lookup = URLComponents(string:"https://itunes.apple.com/lookup")
        // No country parameter: lookup defaults to the US storefront. The app
        // is not sold in every region (e.g. mainland China, EU), and a regional
        // catalog without the app returns no results even though the ID is
        // global, which would block the review button for those users.
        lookup?.queryItems = [URLQueryItem(name:"bundleId", value:bundle)]
        guard let url = lookup?.url,
              let (data, _) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:8)),
              let response = try? JSONDecoder().decode(Lookup.self,from:data) else { return nil }
        return response.results.first { $0.bundleId == bundle && $0.trackId > 0 }?.trackId
    }

    private static func openReview() async -> Bool {
        guard enabled, !opening, !dismissed, !opened else { return false }
        opening = true
        defer { opening = false }
        guard let id = await resolveID(), !dismissed,
              UIApplication.shared.applicationState == .active,
              let url = URL(string:"https://apps.apple.com/app/id" + String(id) + "?action=write-review")
        else { return false }
        let success = await UIApplication.shared.open(url,options:[:])
        if success {
            UserDefaults.standard.set(true,forKey:openedKey)
            due = false
        }
        return success
    }

    private static var scheduled = false
    private static var due = false
    private static var foregroundObserver: NSObjectProtocol?

    static func scheduleOnLaunch() {
        guard enabled, !scheduled, !opened else { return }
        scheduled = true
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object:nil, queue:.main
        ) { _ in
            Task { @MainActor in requestIfDue() }
        }
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + 60) {
            due = true
            requestIfDue()
        }
    }

    private static func requestIfDue() {
        guard due, enabled, !opened else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive && $0.windows.contains(where: { $0.isKeyWindow }) })
        else { return }
        if opening || scene.windows.first(where: { $0.isKeyWindow })?.rootViewController?.presentedViewController != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { requestIfDue() }
            return
        }
        due = false
        if #available(iOS 18.0, *) {
            AppStore.requestReview(in: scene)
        } else {
            SKStoreReviewController.requestReview(in: scene)
        }
    }
}
