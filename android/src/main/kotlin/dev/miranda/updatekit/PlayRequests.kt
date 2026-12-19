// One activity-bound operation at a time. Flutter method calls and Play
// completion listeners run on the main thread. A stale callback cannot
// consume the result of a later request, even if the version is unchanged.
package dev.miranda.updatekit

internal class PlayRequests<T : Any> {
    private enum class Phase { LOOKUP, PRESENTED, COMPLETING }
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

    fun dispatch(reply: T, complete: Boolean): Boolean {
        if (!awaiting(reply)) return false
        phase = if (complete) Phase.COMPLETING else Phase.PRESENTED
        return true
    }

    fun withdraw(request: Int): T? =
        if (phase == Phase.LOOKUP && token == request) take() else null

    fun detach(rotating: Boolean): T? =
        if (rotating && phase != Phase.LOOKUP) null else take()

    fun activityResult(): T? = if (phase == Phase.PRESENTED) take() else null

    fun finish(reply: T): T? = if (current === reply) take() else null

    private fun take(): T? {
        val reply = current
        current = null
        token = null
        return reply
    }
}
