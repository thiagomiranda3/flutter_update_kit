// Use Sparkle's standard driver so installer permissions and user consent
// stay native. A missing feed or key must never silently enable an updater.
import FlutterMacOS
import Sparkle

public final class FlutterUpdateKitPlugin: NSObject, FlutterPlugin, SPUUpdaterDelegate {
    private var channel: FlutterMethodChannel?
    private var releaseChannel: String?
    private var manageRelaunch = false
    private var installNow: (() -> Void)?
    private var readyBuild: String?
    private var readyId: String?

    private func clearReady() {
        installNow = nil
        readyBuild = nil
        readyId = nil
    }

    // The metadata reply belongs to one accepted information cycle. Events
    // from automatic delivery remain visible to the ordinary event stream.
    private var probeReply: FlutterResult?
    private var probeAnswer: [String: String]?
    private var probeID: UUID?
    private var reportedCurrent = false

    private func finishProbe() {
        guard let reply = probeReply else { return }
        let answer = probeAnswer ?? ["phase": "aborted"]
        probeReply = nil
        probeAnswer = nil
        probeID = nil
        reply(answer)
    }

    public func updater(_ updater: SPUUpdater,
                        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        reportedCurrent = false
        if updateCheck == .updateInformation { finishProbe() }
    }

    public func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        guard let name = releaseChannel else { return [] }
        return [name]
    }

    public func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                        immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        clearReady()
        if manageRelaunch {
            installNow = install
            readyBuild = item.versionString
            readyId = UUID().uuidString
        }
        notify("readyOnQuit", item)
        return manageRelaunch
    }

    public func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem,
                        with request: NSMutableURLRequest) {
        notify("downloading", item)
    }

    public func userDidCancelDownload(_ updater: SPUUpdater) {
        clearReady()
        notify("cancelled")
    }

    // Never accept an HTTP distribution feed. A loopback fixture must be
    // explicitly declared by the host and require a signed, app-bound feed.
    private func accepts(_ url: URL) -> Bool {
        guard url.host != nil, url.user == nil, url.password == nil else { return false }
        if url.scheme == "https" { return true }
        let info = Bundle.main.infoDictionary ?? [:]
        return url.scheme == "http" && url.host == "127.0.0.1" && url.port != nil
            && info["FlutterUpdateKitLocalTesting"] as? Bool == true
            && info["SURequireSignedFeed"] as? Bool == true
            && info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
            && info["SURequireFeedBundleIdentifier"] as? Bool == true
            && info["SUSignedFeedFailureExpirationInterval"] as? Int == 0
    }

    private func notify(_ phase: String, _ item: SUAppcastItem? = nil, error: Error? = nil) {
        var payload = ["phase": phase]
        payload["version"] = item?.displayVersionString
        payload["build"] = item?.versionString
        if phase == "readyOnQuit" { payload["readyId"] = readyId }
        if phase == "available", let item {
            payload["critical"] = item.isCriticalUpdate ? "true" : "false"
            // Sparkle owns external links and HTML. Only pass bounded inline
            // plain text to the cross-platform prompt.
            if item.itemDescriptionFormat == "plain-text", let notes = item.itemDescription,
               notes.utf8.count <= 16384 {
                payload["notes"] = notes
            }
        }
        payload["error"] = error?.localizedDescription
        if let error = error as NSError? {
            payload["domain"] = error.domain
            payload["code"] = String(error.code)
        }
        if probeReply != nil, probeAnswer == nil,
           phase == "available" || phase == "current" || phase == "aborted" || phase == "cancelled" {
            // Exclude localized error details from the direct metadata reply.
            probeAnswer = payload.filter { $0.key != "error" }
        }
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
        reportCurrent()
    }

    private func reportCurrent() {
        if reportedCurrent { return }
        reportedCurrent = true
        notify("current")
    }

    public func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // Sparkle reports a normal "current" result through both delegate
        // methods. Do not turn that successful answer into a second failure.
        let reason = error as NSError
        if reason.domain == SUSparkleErrorDomain,
           reason.code == Int(SUError.noUpdateError.rawValue) {
            reportCurrent()
            return
        }
        clearReady()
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
        if ["aotStage", "aotConfirm", "aotStatus", "aotRollback"].contains(call.method) {
            MacAOT.handle(call, result: result)
            return
        }
        guard ["check", "background", "probe", "start", "status", "configure", "install"].contains(call.method) else {
            result(FlutterMethodNotImplemented)
            return
        }
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), accepts(url),
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else {
            result(FlutterError(code: "invalid_config", message: "Set an HTTPS SUFeedURL and a valid SUPublicEDKey.", details: nil))
            return
        }
        do {
            let options = call.arguments as? [String: Any] ?? [:]
            if call.method == "start" {
                if let name = options["channel"] as? String {
                    guard name.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil else {
                        result(FlutterError(code: "invalid_channel", message: "Invalid release channel.", details: nil))
                        return
                    }
                    let selected = name == "stable" ? nil : name
                    if selected != releaseChannel, installNow != nil || controller?.updater.sessionInProgress == true {
                        result(FlutterError(code: "busy", message: "Cannot change channel during an update.", details: nil))
                        return
                    }
                    releaseChannel = selected
                }
                if let manage = options["manageRelaunch"] as? Bool { manageRelaunch = manage }
            }
            if controller == nil {
                let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
                try driver.updater.start()
                controller = driver
            }
            guard let updater = controller?.updater else {
                result(FlutterError(code: "unavailable", message: "Sparkle did not start.", details: nil))
                return
            }
            switch call.method {
            case "status":
                var status: [String: Any] = [
                    "channel": releaseChannel ?? "stable",
                    "busy": updater.sessionInProgress,
                    "canCheck": updater.canCheckForUpdates,
                    "automaticChecks": updater.automaticallyChecksForUpdates,
                    "automaticDownloads": updater.automaticallyDownloadsUpdates,
                    "allowsAutomaticUpdates": updater.allowsAutomaticUpdates
                ]
                status["readyBuild"] = readyBuild
                status["readyId"] = readyId
                result(status)
                return
            case "configure":
                if let downloads = options["downloads"] as? Bool {
                    if downloads && !updater.allowsAutomaticUpdates {
                        result(FlutterError(code: "disabled", message: "Automatic updates disabled by host.", details: nil))
                        return
                    }
                    updater.automaticallyDownloadsUpdates = downloads
                }
                if let checks = options["checks"] as? Bool { updater.automaticallyChecksForUpdates = checks }
            case "install":
                // Compare on the main thread just before invoking Sparkle.
                // Legacy Dart hosts only send a build.
                guard let install = installNow, let build = options["build"] as? String, build == readyBuild,
                      options["channel"] == nil || options["channel"] as? String == (releaseChannel ?? "stable"),
                      options["readyId"] == nil || options["readyId"] as? String == readyId else {
                    result(FlutterError(code: "not_ready", message: "No matching update is ready.", details: nil))
                    return
                }
                result(nil)
                install()
                return
            case "check", "background", "probe":
                // Sparkle silently ignores background and information checks
                // during an active session, even if its UI is available.
                guard updater.canCheckForUpdates, probeReply == nil,
                      call.method == "check" || !updater.sessionInProgress else {
                    result(FlutterError(code: "busy", message: "Sparkle is busy.", details: nil))
                    return
                }
                if call.method == "probe", options["awaitResult"] as? Bool == true {
                    let id = UUID()
                    probeID = id
                    probeReply = result
                    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                        guard let self, self.probeID == id else { return }
                        self.probeAnswer = ["phase": "aborted"]
                        self.finishProbe()
                    }
                    updater.checkForUpdateInformation()
                    return
                }
                if call.method == "background" { updater.checkForUpdatesInBackground() }
                else if call.method == "probe" { updater.checkForUpdateInformation() }
                else { updater.checkForUpdates() }
            default: break
            }
            result(nil)
        } catch {
            result(FlutterError(code: "sparkle", message: error.localizedDescription, details: nil))
        }
    }
}
