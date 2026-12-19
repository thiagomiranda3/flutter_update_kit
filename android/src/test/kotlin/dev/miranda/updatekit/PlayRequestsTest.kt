// Host lifecycle and callback order tests. No Android or store account needed.
package dev.miranda.updatekit

import org.junit.Assert.*
import org.junit.Test

class PlayRequestsTest {
    private val gate = PlayRequests<Any>()
    private val first = Any()
    private val next = Any()

    @Test fun cancelBeforePlayOpensAndIgnoreLateResult() {
        assertTrue(gate.reserve(first, 1))
        assertFalse(gate.reserve(next, 2))
        assertNull(gate.withdraw(2))
        assertNull(gate.activityResult())
        assertSame(first, gate.withdraw(1))
        assertTrue(gate.reserve(next, 2))
        assertFalse(gate.dispatch(first, false))
        assertNull(gate.finish(first))
        assertTrue(gate.awaiting(next))
        assertSame(next, gate.finish(next))
    }

    @Test fun rotationDuringLookupRequiresFreshApproval() {
        assertTrue(gate.reserve(first, null))
        assertSame(first, gate.detach(true))
        assertFalse(gate.dispatch(first, false))
        assertNull(gate.detach(false))
    }

    @Test fun rotationAfterLaunchKeepsOneActivityResult() {
        assertTrue(gate.reserve(first, 5))
        assertTrue(gate.dispatch(first, false))
        assertFalse(gate.dispatch(first, true))
        assertNull(gate.detach(true))
        assertNull(gate.withdraw(5))
        assertSame(first, gate.activityResult())
        assertNull(gate.activityResult())
    }

    @Test fun completionNeverConsumesAnActivityResult() {
        assertTrue(gate.reserve(first, 6))
        assertTrue(gate.dispatch(first, true))
        assertNull(gate.activityResult())
        assertNull(gate.detach(true))
        assertFalse(gate.reserve(next, 7))
        assertNull(gate.withdraw(6))
        assertSame(first, gate.finish(first))
        assertNull(gate.finish(first))
    }

    @Test fun engineDetachRejectsLateTaskAndAllowsRetry() {
        assertTrue(gate.reserve(first, 7))
        assertTrue(gate.dispatch(first, true))
        assertSame(first, gate.detach(false))
        assertTrue(gate.reserve(next, 8))
        assertNull(gate.finish(first))
        assertSame(next, gate.withdraw(8))
    }
}
