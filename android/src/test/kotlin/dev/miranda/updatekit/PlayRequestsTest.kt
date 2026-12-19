// Host lifecycle and callback order tests. No Android or store account needed.
package dev.miranda.updatekit

import org.junit.Assert.*
import org.junit.Test

class PlayRequestsTest {
    private val gate = PlayRequests<Any>()
    private val first = Any()
    private val next = Any()

    @Test fun newFlowCannotBecomeAResumeDuringLookup() {
        assertTrue(matchesPlayFlow(false, false, false))
        assertTrue(matchesPlayFlow(false, true, false))
        assertFalse(matchesPlayFlow(false, false, true))
        assertFalse(matchesPlayFlow(false, true, true))
    }

    @Test fun interruptedFlowCannotBecomeANewInstall() {
        assertTrue(matchesPlayFlow(true, true, true))
        assertFalse(matchesPlayFlow(true, true, false))
        assertFalse(matchesPlayFlow(true, false, true))
    }

    @Test fun legacyFlexibleRequestCannotBecomeFullScreen() {
        assertFalse(matchesPlayFlow(null, false, true))
        assertTrue(matchesPlayFlow(null, false, false))
        assertTrue(matchesPlayFlow(null, true, true))
    }

    @Test fun cancelBeforePlayOpensAndIgnoreLateResult() {
        assertTrue(gate.reserve(first, 1))
        assertFalse(gate.reserve(next, 2))
        assertNull(gate.withdraw(2))
        assertSame(first, gate.withdraw(1))
        assertTrue(gate.reserve(next, 2))
        assertFalse(gate.dispatch(first))
        assertNull(gate.finish(first))
        assertTrue(gate.awaiting(next))
        assertSame(next, gate.finish(next))
    }

    @Test fun rotationDuringLookupRequiresFreshApproval() {
        assertTrue(gate.reserve(first, null))
        assertSame(first, gate.detach(true))
        assertFalse(gate.dispatch(first))
        assertNull(gate.detach(false))
    }

    @Test fun rotationAfterLaunchKeepsOneTaskResult() {
        assertTrue(gate.reserve(first, 5))
        assertTrue(gate.dispatch(first))
        assertFalse(gate.dispatch(first))
        assertNull(gate.detach(true))
        assertNull(gate.withdraw(5))
        assertSame(first, gate.finish(first))
        assertNull(gate.finish(first))
    }

    @Test fun latePlayTaskCannotApproveTheReplacementFlow() {
        assertTrue(gate.reserve(first, 5))
        assertTrue(gate.dispatch(first))
        assertSame(first, gate.detach(false))
        // A replacement engine may restart its request counter.
        assertTrue(gate.reserve(next, 5))
        assertTrue(gate.dispatch(next))
        assertNull(gate.finish(first))
        assertSame(next, gate.finish(next))
        assertNull(gate.finish(next))
    }

    @Test fun completionRejectsUnrelatedResults() {
        assertTrue(gate.reserve(first, 6))
        assertTrue(gate.dispatch(first))
        assertNull(gate.finish(next))
        assertNull(gate.detach(true))
        assertFalse(gate.reserve(next, 7))
        assertNull(gate.withdraw(6))
        assertSame(first, gate.finish(first))
        assertNull(gate.finish(first))
    }

    @Test fun engineDetachRejectsLateTaskAndAllowsRetry() {
        assertTrue(gate.reserve(first, 7))
        assertTrue(gate.dispatch(first))
        assertSame(first, gate.detach(false))
        assertTrue(gate.reserve(next, 8))
        assertNull(gate.finish(first))
        assertSame(next, gate.withdraw(8))
    }

    @Test fun timeoutAllowsANewLookupAndRejectsTheLateReply() {
        val timers = mutableListOf<Runnable>()
        val lookups = PlayLookups<Any>({ timers.add(it) }, { timers.remove(it) })
        var timeouts = 0
        assertTrue(gate.reserve(first, 3))
        lookups.begin(first) {
            assertSame(first, gate.finish(first))
            timeouts++
        }
        val timer = timers.single()
        timer.run()
        assertFalse(lookups.finish(first))
        assertTrue(gate.reserve(next, 4))
        timer.run()
        assertEquals(1, timeouts)
        assertTrue(gate.awaiting(next))
    }

    @Test fun lookupTimerCannotInterruptAnOpenPlayFlow() {
        val timers = mutableListOf<Runnable>()
        val lookups = PlayLookups<Any>({ timers.add(it) }, { timers.remove(it) })
        assertTrue(gate.reserve(first, 1))
        lookups.begin(first) { fail("Unexpected timeout") }
        val timer = timers.single()
        assertTrue(lookups.finish(first))
        assertTrue(timers.isEmpty())
        assertTrue(gate.dispatch(first))
        timer.run()
        assertSame(first, gate.finish(first))
    }

    @Test fun engineShutdownReleasesEveryLookupExactlyOnce() {
        val timers = mutableListOf<Runnable>()
        val lookups = PlayLookups<Any>({ timers.add(it) }, { timers.remove(it) })
        listOf(first, next).forEach { reply ->
            lookups.begin(reply) { fail("Unexpected timeout") }
        }
        val late = timers.toList()
        assertEquals(setOf(first, next), lookups.detach().toSet())
        assertTrue(timers.isEmpty())
        assertTrue(lookups.detach().isEmpty())
        assertFalse(lookups.finish(first))
        late.forEach { it.run() }
    }
}
