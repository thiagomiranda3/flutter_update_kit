// A Flutter controller can move to a different active window while the store
// product is loading. Bind the request to its original presentation context
// without retaining UIKit objects until StoreKit calls back.
struct StorePresentationOrigin {
    private weak var host: AnyObject?
    private weak var window: AnyObject?
    private weak var scene: AnyObject?
    private let hadScene: Bool

    init(host: AnyObject, window: AnyObject, scene: AnyObject?) {
        self.host = host
        self.window = window
        self.scene = scene
        hadScene = scene != nil
    }

    func matches(host current: AnyObject?, window attached: AnyObject?, scene active: AnyObject?) -> Bool {
        guard let host, let window, host === current, window === attached else { return false }
        if !hadScene { return active == nil }
        guard let scene else { return false }
        return scene === active
    }
}
