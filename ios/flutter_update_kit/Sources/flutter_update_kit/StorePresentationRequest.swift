// Main-thread ownership of one Flutter result across StoreKit and UIKit.
// The request identity distinguishes new attempts even if Dart reuses an ID.
final class StorePresentationRequest {
    let id: Int
    private var reply: ((Any?) -> Void)?
    private(set) var loading = true

    init(id: Int, reply: @escaping (Any?) -> Void) {
        self.id = id
        self.reply = reply
    }

    func handoff() -> Bool {
        guard loading, reply != nil else { return false }
        loading = false
        return true
    }

    // Only a load is cancellable. A handoff has its own completion and
    // deadline. Engine detachment ends either phase.
    func take(whileLoading phase: Bool? = nil) -> ((Any?) -> Void)? {
        if let phase, phase != loading { return nil }
        defer { reply = nil }
        return reply
    }
}
