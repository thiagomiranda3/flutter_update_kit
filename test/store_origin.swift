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
        var results = [Bool]()
        func attempt() -> StorePresentationRequest {
            StorePresentationRequest(id: 1) { results.append($0 as! Bool) }
        }
        let cancelled = attempt()
        cancelled.take(whileLoading: true)?(false)
        precondition(!cancelled.handoff())
        let first = attempt()
        precondition(first.handoff())
        precondition(!first.handoff())
        first.take(whileLoading: true)?(false)
        precondition(results == [false])
        first.take(whileLoading: false)?(true)
        first.take(whileLoading: false)?(false)
        let timeout = attempt()
        precondition(timeout.handoff())
        timeout.take(whileLoading: false)?(false)
        let retry = attempt()
        timeout.take()?(true)
        precondition(retry.handoff())
        retry.take()?(false)
        retry.take(whileLoading: false)?(true)
        precondition(results == [false, true, false, false])
        print("Resolved each StoreKit request once across cancellation, presentation, timeout and detach")
        print("Rejected changed StoreKit presentation hosts, windows and scenes")
    }
}
