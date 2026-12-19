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
            result(["bundle": bundle, "version": version])
        case "open":
            guard let args = call.arguments as? [String: Any],
                  let id = args["id"] as? NSNumber, id.int64Value > 0,
                  let parent = host, parent.viewIfLoaded?.window != nil,
                  parent.presentedViewController == nil, product == nil else {
                result(FlutterError(code: "presentation", message: "Store presentation unavailable", details: nil))
                return
            }
            let page = SKStoreProductViewController()
            product = page
            page.delegate = self
            page.isModalInPresentation = true
            page.loadProduct(withParameters: [SKStoreProductParameterITunesItemIdentifier: id]) {
                [weak self, weak parent, weak page] loaded, _ in
                DispatchQueue.main.async {
                    guard let self, let page, self.product === page else {
                        result(FlutterError(code: "detached", message: "Store host detached", details: nil))
                        return
                    }
                    guard let parent, parent.viewIfLoaded?.window != nil,
                          parent.presentedViewController == nil else {
                        self.product = nil
                        result(FlutterError(code: "busy", message: "Host presentation changed", details: nil))
                        return
                    }
                    if loaded {
                        parent.present(page, animated: true) { result(true) }
                    } else {
                        self.product = nil
                        let url = URL(string: "https://apps.apple.com/app/id\(id.int64Value)")!
                        UIApplication.shared.open(url, options: [:]) { result($0) }
                    }
                }
            }
        default: result(FlutterMethodNotImplemented)
        }
    }

    public func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
        viewController.dismiss(animated: true)
        product = nil
    }
}
