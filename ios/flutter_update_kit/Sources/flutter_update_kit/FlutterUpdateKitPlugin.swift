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
    private var pending: StorePresentationRequest?

    // Returning to the app must not present a page requested before a scene
    // change. Once handed off to StoreKit, the user controls dismissal.
    private func canPresent(_ parent: UIViewController) -> Bool {
        guard let window = parent.viewIfLoaded?.window,
              parent.presentedViewController == nil,
              !parent.isBeingDismissed, !parent.isMovingFromParent else { return false }
        if let scene = window.windowScene { return scene.activationState == .foregroundActive }
        return UIApplication.shared.applicationState == .active
    }

    private func finish(_ request: StorePresentationRequest, _ value: Any?,
                        whileLoading phase: Bool? = nil, releasePage: Bool = false) {
        guard pending === request, let reply = request.take(whileLoading: phase) else { return }
        pending = nil
        if releasePage { product = nil }
        NotificationCenter.default.removeObserver(self)
        reply(value)
    }

    private func setDeadline(_ request: StorePresentationRequest, loading: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak request] in
            guard let self, let request, self.pending === request else { return }
            let message = loading ? "StoreKit load timed out" : "Store presentation timed out"
            // A visible sheet remains under user control after a missed completion.
            let detached = self.product?.presentingViewController == nil
            self.finish(request, FlutterError(code: "timeout", message: message, details: nil),
                        whileLoading: loading, releasePage: loading || detached)
        }
    }

    @objc private func deactivate(_ notification: Notification) {
        stopLoading()
    }

    private func stopLoading() {
        guard let pending else { return }
        finish(pending, false, whileLoading: true, releasePage: true)
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "flutter_update_kit/store",
                                           binaryMessenger: registrar.messenger())
        let plugin = FlutterUpdateKitPlugin()
        plugin.registrar = registrar
        // Flutter delivers detachFromEngine to the published instance.
        registrar.publish(plugin)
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
               let request = args["request"] as? Int, request == pending?.id {
                stopLoading()
            }
            result(nil)
        case "open":
            guard let args = call.arguments as? [String: Any],
                  let id = args["id"] as? NSNumber, id.int64Value > 0,
                  let parent = host, canPresent(parent), product == nil, pending == nil,
                  let window = parent.viewIfLoaded?.window else {
                result(FlutterError(code: "presentation", message: "Store presentation unavailable", details: nil))
                return
            }
            let origin = StorePresentationOrigin(host: parent, window: window, scene: window.windowScene)
            let page = SKStoreProductViewController()
            product = page
            let request = StorePresentationRequest(id: args["request"] as? Int ?? 0, reply: result)
            pending = request
            if let scene = window.windowScene {
                NotificationCenter.default.addObserver(self, selector: #selector(deactivate(_:)),
                    name: UIScene.willDeactivateNotification, object: scene)
            } else {
                NotificationCenter.default.addObserver(self, selector: #selector(deactivate(_:)),
                    name: UIApplication.willResignActiveNotification, object: nil)
            }
            setDeadline(request, loading: true)
            page.delegate = self
            page.isModalInPresentation = true
            page.loadProduct(withParameters: [SKStoreProductParameterITunesItemIdentifier: id]) {
                [weak self, weak parent, weak page, weak request] loaded, _ in
                DispatchQueue.main.async {
                    guard let self, let page, self.product === page,
                          let request, self.pending === request, request.loading else { return }
                    guard let parent, let attached = parent.viewIfLoaded?.window,
                          origin.matches(host: self.host, window: attached, scene: attached.windowScene),
                          self.canPresent(parent) else {
                        self.finish(request, FlutterError(code: "busy", message: "Host presentation changed",
                                                         details: nil), releasePage: true)
                        return
                    }
                    guard request.handoff() else { return }
                    NotificationCenter.default.removeObserver(self)
                    self.setDeadline(request, loading: false)
                    let complete: (Bool) -> Void = { [weak self, weak request] accepted in
                        guard let request else { return }
                        self?.finish(request, accepted, whileLoading: false)
                    }
                    if loaded {
                        parent.present(page, animated: true) { complete(true) }
                    } else {
                        self.product = nil
                        let url = URL(string: "https://apps.apple.com/app/id\(id.int64Value)")!
                        UIApplication.shared.open(url, options: [:], completionHandler: complete)
                    }
                }
            }
        default: result(FlutterMethodNotImplemented)
        }
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        self.registrar = nil
        if let pending { finish(pending, false, releasePage: pending.loading) }
    }

    public func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
        guard product === viewController else { return }
        viewController.dismiss(animated: true)
        product = nil
        if let pending { finish(pending, !pending.loading) }
    }
}
