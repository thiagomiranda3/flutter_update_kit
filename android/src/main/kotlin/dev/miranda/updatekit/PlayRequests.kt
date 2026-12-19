// One activity-bound operation at a time. Flutter method calls and Play
// completion listeners run on the main thread. A stale callback cannot
// consume the result of a later request, even if the version is unchanged.
package dev.miranda.updatekit

// A resumed full-screen flow and a new installation can share a build.
// Earlier Dart clients supplied only the immediate-mode flag.
internal fun matchesPlayFlow(approvedResume: Boolean?, immediate: Boolean, resume: Boolean): Boolean =
    (!resume || immediate) && (approvedResume == null || approvedResume == resume)

internal class PlayRequests<T : Any> {
    private enum class Phase { LOOKUP, DISPATCHED }
    private var phase = Phase.LOOKUP
    private var current: T? = null
    private var token: Int? = null

    fun reserve(reply: T, request: Int?): Boolean {
        if (current != null) return false
        current = reply
        token = request
        phase = Phase.LOOKUP
        return true
    }

    fun awaiting(reply: T) = current === reply && phase == Phase.LOOKUP

    fun dispatch(reply: T): Boolean {
        if (!awaiting(reply)) return false
        phase = Phase.DISPATCHED
        return true
    }

    fun withdraw(request: Int): T? =
        if (phase == Phase.LOOKUP && token == request) take() else null

    fun detach(rotating: Boolean): T? =
        if (rotating && phase != Phase.LOOKUP) null else take()

    fun finish(reply: T): T? = if (current === reply) take() else null

    private fun take(): T? {
        val reply = current
        current = null
        token = null
        return reply
    }
}

// The deadline covers only appUpdateInfo. A presented Play UI and an accepted
// installation have independent lifetimes and must not time out as lookups.
internal class PlayLookups<T : Any>(
    private val schedule: (Runnable) -> Unit,
    private val cancel: (Runnable) -> Unit,
) {
    private val pending = java.util.IdentityHashMap<T, Runnable>()

    fun begin(reply: T, timeout: () -> Unit) {
        check(!pending.containsKey(reply))
        val timer = object : Runnable {
            override fun run() {
                if (pending[reply] !== this) return
                pending.remove(reply)
                timeout()
            }
        }
        pending[reply] = timer
        schedule(timer)
    }

    fun finish(reply: T): Boolean {
        val timer = pending.remove(reply) ?: return false
        cancel(timer)
        return true
    }

    fun detach(): List<T> {
        val replies = pending.keys.toList()
        replies.forEach { finish(it) }
        return replies
    }
}
