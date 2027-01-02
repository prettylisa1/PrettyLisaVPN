package com.prettylisavpn.android.vpn

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class RouteRetryTest {
    private class Route(override val attemptStage: String = "EGRESS_MISMATCH",
        val clean: Boolean = true) : ConnectionAdapter {
        override val method = VpnMethod("wireguard_relay", "WireGuard+")
        val events = mutableListOf<String>()
        override suspend fun connect(country: String): ConnectionResult {
            events += country
            return if (events.size == 3) ConnectionResult.Verified else ConnectionResult.Failed
        }
        override suspend fun disconnect() { events += "closed"; check(clean) }
    }

    @Test fun retryAfterCleanupOnly() = runTest {
        val route = Route()
        val vpn = VpnController({ "owner" }, backgroundScope, listOf(route))
        vpn.connect("AUTO"); advanceTimeBy(501); runCurrent()
        assertEquals(listOf("AUTO", "closed", "AUTO"), route.events)
        assertEquals(VpnPhase.CONNECTED, vpn.status.value.phase)
    }

    @Test fun manualCountryPermissionAndFailedCleanupNeverRepeat() = runTest {
        for ((country, route) in listOf("DE" to Route(), "AUTO" to Route("PERMISSION"), "AUTO" to Route(clean=false))) {
            val vpn = VpnController({ "owner" }, backgroundScope, listOf(route))
            vpn.connect(country); advanceTimeBy(1000); runCurrent()
            assertEquals(listOf(country,"closed"), route.events)
            assertNotEquals(VpnPhase.CONNECTED, vpn.status.value.phase)
        }
    }

    @Test fun networkAndCancellationFenceAttempts() = runTest {
        var online = false
        val route = Route()
        val vpn = VpnController({ "owner" }, backgroundScope, listOf(route), uplink = { online })
        vpn.connect("AUTO"); runCurrent()
        assertEquals(VpnPhase.WAITING_NETWORK, vpn.status.value.phase)
        online = true; advanceTimeBy(1001); runCurrent()
        vpn.disconnect(); advanceTimeBy(2000); runCurrent()
        assertEquals(listOf("AUTO","closed"), route.events)
        assertEquals(VpnPhase.DISCONNECTED, vpn.status.value.phase)
    }

    private class TimeoutRoute : ConnectionAdapter {
        override val method = VpnMethod("wireguard_relay", "WireGuard+")
        override val attemptStage = "HTTPS"
        var attempts = 0
        var cleanups = 0
        var closed = false
        override suspend fun connect(country: String): ConnectionResult {
            if (++attempts == 1) throw VpnOperationTimeout(java.io.IOException())
            check(closed)
            return ConnectionResult.Verified
        }
        override suspend fun disconnect() {
            cleanups++
            if (!closed) throw RemoteCleanupFailure(com.prettylisavpn.android.auth.AuthFailure("network_uncertain"))
        }
    }

    @Test fun failedHttpsAndTemporaryCleanupOutageResumeOneAutoAttempt() = runTest {
        val route = TimeoutRoute()
        val vpn = VpnController({ "owner" }, backgroundScope, listOf(route))
        vpn.connect("AUTO"); runCurrent()
        assertEquals(VpnPhase.RECONNECTING, vpn.status.value.phase)
        advanceTimeBy(10_000); runCurrent()
        assertEquals(1, route.attempts)
        assertTrue(route.cleanups > 1)
        route.closed = true
        advanceTimeBy(20_000); runCurrent()
        assertEquals(2, route.attempts)
        assertEquals(VpnPhase.CONNECTED, vpn.status.value.phase)
    }

    @Test fun cancelOrAccountChangeDuringFailedAttemptCleanupPreventsNewTunnel() = runTest {
        for (cancel in listOf(true, false)) {
            var owner = "owner"
            val route = TimeoutRoute()
            val vpn = VpnController({ owner }, backgroundScope, listOf(route))
            vpn.connect("AUTO"); runCurrent()
            if (cancel) vpn.disconnect() else owner = "another"
            route.closed = true
            advanceTimeBy(30_000); runCurrent()
            assertEquals(1, route.attempts)
            assertNotEquals(VpnPhase.CONNECTED, vpn.status.value.phase)
        }
    }

    @Test fun singleRelayAutoIsBoundedAndNeverOverlapsLeases() = runTest {
        val events = mutableListOf<String>()
        val relay = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard_relay", "WireGuard+")
            override val attemptStage = "HTTPS"
            override suspend fun connect(country: String): ConnectionResult {
                events += country
                throw java.net.SocketTimeoutException()
            }
            override suspend fun disconnect() { events += "closed" }
        }
        val vpn = VpnController({ "owner" }, backgroundScope, listOf(relay))
        vpn.connect("AUTO"); advanceTimeBy(60_000); runCurrent()
        assertEquals(List(3) { listOf("AUTO","closed") }.flatten(), events)
        assertEquals(AttemptIssue.TIMEOUT, vpn.status.value.issue)
        assertEquals(VpnPhase.FAILED, vpn.status.value.phase)
    }

    @Test fun classifyOnlySafeReasons() {
        assertEquals(AttemptIssue.DNS, attemptIssue("DNS", null, null))
        assertEquals(AttemptIssue.API, attemptIssue("HTTPS", null, 503))
        assertEquals(AttemptIssue.TIMEOUT, attemptIssue("HTTPS", java.net.SocketTimeoutException(), null))
        assertEquals(AttemptIssue.EGRESS, attemptIssue("EGRESS_MISMATCH", null, 200))
        assertEquals(AttemptIssue.TUNNEL, attemptIssue("HANDSHAKE", null, null))
    }
}
