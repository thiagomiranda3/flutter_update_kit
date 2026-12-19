// Present Apple's store UI. StoreKit remains responsible for installation.
import Flutter
import StoreKit
import UIKit

public final class FlutterUpdateKitPlugin: NSObject, FlutterPlugin, SKStoreProductViewControllerDelegate {
    private weak var registrar: FlutterPluginRegistrar?
    private var host: UIViewController? {
        if let current = registrar?.viewController { return current }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        return scenes.count == 1 ? scenes[0].keyWindow?.rootViewController : nil
    }
    private var product: SKStoreProductViewController?
    private var pending: (request: Int, reply: FlutterResult)?

    // Returning to the app must not present a page requested before a scene
    // change. Once handed off to StoreKit, the user controls dismissal.
    private func canPresent(_ parent: UIViewController) -> Bool {
        guard let window = parent.viewIfLoaded?.window,
              parent.presentedViewController == nil,
              !parent.isBeingDismissed, !parent.isMovingFromParent else { return false }
        if let scene = window.windowScene { return scene.activationState == .foregroundActive }
        return UIApplication.shared.applicationState == .active
    }

    private func takeReply() -> FlutterResult? {
        guard let current = pending else { return nil }
        pending = nil
        NotificationCenter.default.removeObserver(self)
        return current.reply
    }

    @objc private func deactivate(_ notification: Notification) {
        stopLoading()
    }

    private func stopLoading() {
        guard let reply = takeReply() else { return }
        product = nil
        reply(false)
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "flutter_update_kit/store",
                                           binaryMessenger: registrar.messenger())
        let plugin = FlutterUpdateKitPlugin()
        plugin.registrar = registrar
        registrar.addMethodCallDelegate(plugin, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "identity":
            guard let bundle = Bundle.main.bundleIdentifier,
                  let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
                result(FlutterError(code: "identity", message: "Missing bundle metadata", details: nil))
                return
            }
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            result(["bundle": bundle, "version": version, "systemVersion": system])
        case "cancelOpen":
            if let args = call.arguments as? [String: Any],
               let request = args["request"] as? Int, request == pending?.request {
                stopLoading()
            }
            result(nil)
        case "open":
            guard let args = call.arguments as? [String: Any],
                  let id = args["id"] as? NSNumber, id.int64Value > 0,
                  let parent = host, canPresent(parent), product == nil,
                  let window = parent.viewIfLoaded?.window else {
                result(FlutterError(code: "presentation", message: "Store presentation unavailable", details: nil))
                return
            }
            let origin = StorePresentationOrigin(host: parent, window: window, scene: window.windowScene)
            let page = SKStoreProductViewController()
            product = page
            pending = (args["request"] as? Int ?? 0, result)
            if let scene = window.windowScene {
                NotificationCenter.default.addObserver(self, selector: #selector(deactivate(_:)),
                    name: UIScene.willDeactivateNotification, object: scene)
            } else {
                NotificationCenter.default.addObserver(self, selector: #selector(deactivate(_:)),
                    name: UIApplication.willResignActiveNotification, object: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak page] in
                guard let self, let page, self.product === page, let reply = self.takeReply() else { return }
                self.product = nil
                reply(FlutterError(code: "timeout", message: "StoreKit load timed out", details: nil))
            }
            page.delegate = self
            page.isModalInPresentation = true
            page.loadProduct(withParameters: [SKStoreProductParameterITunesItemIdentifier: id]) {
                [weak self, weak parent, weak page] loaded, _ in
                DispatchQueue.main.async {
                    guard let self, let page, self.product === page,
                          let reply = self.takeReply() else { return }
                    guard let parent, let attached = parent.viewIfLoaded?.window,
                          origin.matches(host: self.host, window: attached, scene: attached.windowScene),
                          self.canPresent(parent) else {
                        self.product = nil
                        reply(FlutterError(code: "busy", message: "Host presentation changed", details: nil))
                        return
                    }
                    if loaded {
                        parent.present(page, animated: true) { reply(true) }
                    } else {
                        self.product = nil
                        let url = URL(string: "https://apps.apple.com/app/id\(id.int64Value)")!
                        UIApplication.shared.open(url, options: [:]) { reply($0) }
                    }
                }
            }
        default: result(FlutterMethodNotImplemented)
        }
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        stopLoading()
        self.registrar = nil
    }

    public func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
        guard product === viewController else { return }
        viewController.dismiss(animated: true)
        product = nil
    }
}
