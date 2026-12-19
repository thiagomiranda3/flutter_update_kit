// Exercise the same weak ownership checks as the iOS plugin without a store
// account. The test objects stand in for a controller, window and scene.
@main
enum StoreOriginProbe {
    final class Context {
        var onRelease: (() -> Void)?
        deinit { onRelease?() }
    }

    static func main() {
        let host = Context()
        let window = Context()
        var scene: Context? = Context()
        let origin = StorePresentationOrigin(host: host, window: window, scene: scene)
        precondition(origin.matches(host: host, window: window, scene: scene))
        precondition(!origin.matches(host: Context(), window: window, scene: scene))
        precondition(!origin.matches(host: host, window: Context(), scene: scene))
        precondition(!origin.matches(host: host, window: window, scene: Context()))
        precondition(!origin.matches(host: host, window: nil, scene: scene))
        precondition(!origin.matches(host: host, window: window, scene: nil))
        let legacy = StorePresentationOrigin(host: host, window: window, scene: nil)
        precondition(legacy.matches(host: host, window: window, scene: nil))
        precondition(!legacy.matches(host: host, window: window, scene: scene))
        var released = false
        scene?.onRelease = { released = true }
        scene = nil
        precondition(released)
        precondition(!origin.matches(host: host, window: window, scene: nil))
        print("Rejected changed StoreKit presentation hosts, windows and scenes")
    }
}
