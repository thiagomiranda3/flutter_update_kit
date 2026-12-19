// Use Sparkle's standard driver so installer permissions and user consent
// stay native. A missing feed or key must never silently enable an updater.
import FlutterMacOS
import Sparkle

public final class FlutterUpdateKitPlugin: NSObject, FlutterPlugin, SPUUpdaterDelegate {
    private var channel: FlutterMethodChannel?

    private func notify(_ phase: String, _ item: SUAppcastItem? = nil, error: Error? = nil) {
        var payload = ["phase": phase]
        payload["version"] = item?.displayVersionString
        payload["error"] = error?.localizedDescription
        channel?.invokeMethod("event", arguments: payload)
    }

    public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        notify("available", item)
    }

    public func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        notify("downloaded", item)
    }

    public func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        notify("installing", item)
    }

    public func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        notify("current")
    }

    public func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        notify("aborted", error: error)
    }

    public func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        notify("relaunching")
    }

    private var controller: SPUStandardUpdaterController?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "flutter_update_kit/macos", binaryMessenger: registrar.messenger)
        let plugin = FlutterUpdateKitPlugin()
        plugin.channel = channel
        registrar.addMethodCallDelegate(plugin, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard ["check", "background", "start"].contains(call.method) else {
            result(FlutterMethodNotImplemented)
            return
        }
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else {
            result(FlutterError(code: "invalid_config", message: "Set an HTTPS SUFeedURL and a valid SUPublicEDKey.", details: nil))
            return
        }
        do {
            if controller == nil {
                let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
                try driver.updater.start()
                controller = driver
            }
            guard let updater = controller?.updater else {
                result(FlutterError(code: "unavailable", message: "Sparkle did not start.", details: nil))
                return
            }
            if call.method != "start" {
                guard updater.canCheckForUpdates else {
                    result(FlutterError(code: "busy", message: "Sparkle is busy.", details: nil))
                    return
                }
                if call.method == "background" { updater.checkForUpdatesInBackground() }
                else { updater.checkForUpdates() }
            }
            result(nil)
        } catch {
            result(FlutterError(code: "sparkle", message: error.localizedDescription, details: nil))
        }
    }
}
