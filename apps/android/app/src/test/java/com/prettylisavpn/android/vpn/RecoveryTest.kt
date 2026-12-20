package com.prettylisavpn.android.vpn

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import com.prettylisavpn.android.auth.AuthFailure
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class RecoveryTest {
    @Test fun startupRecoveryRunsOnce() = runTest {
        var count = 0
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun connect(country: String) = ConnectionResult.Verified
            override suspend fun disconnect() {}
            override suspend fun recover() { count++ }
        }
        val controller = VpnController({ "owner" }, this, listOf(adapter), recovery = adapter)
        controller.recover(); controller.recover()
        runCurrent()
        controller.recover()
        assertEquals(1, count)
        assertEquals(VpnPhase.DISCONNECTED, controller.status.value.phase)
    }

    @Test fun firstConnectWaitsForStartupCleanupWithoutShowingAnActiveTunnel() = runTest {
        val started = CompletableDeferred<Unit>()
        val finish = CompletableDeferred<Unit>()
        var attempts = 0
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun recover() { started.complete(Unit); finish.await() }
            override suspend fun connect(country: String): ConnectionResult { attempts++; return ConnectionResult.Verified }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ "owner" }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.recover()
        runCurrent()
        assertTrue(started.isCompleted)
        assertEquals(VpnPhase.DISCONNECTED, controller.status.value.phase)
        controller.connect("AUTO")
        runCurrent()
        assertEquals(VpnPhase.CONNECTING, controller.status.value.phase)
        assertNull(controller.status.value.attempt)
        assertEquals(0, attempts)
        finish.complete(Unit)
        runCurrent()
        assertEquals(VpnPhase.CONNECTED, controller.status.value.phase)
        assertEquals(1, attempts)
    }

    @Test fun failedStartupCleanupKeepsConnectAvailableAndIsRetriedBeforeAdmission() = runTest {
        val events = mutableListOf<String>()
        var available = false
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun recover() { events += "cleanup"; check(available) }
            override suspend fun connect(country: String): ConnectionResult { events += "connect"; return ConnectionResult.Verified }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ "owner" }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.recover()
        runCurrent()
        assertEquals(VpnStatus(), controller.status.value)
        controller.connect("AUTO")
        runCurrent()
        assertEquals(VpnStatus(error = VpnError.CLEANUP), controller.status.value)
        available = true
        controller.connect("AUTO")
        runCurrent()
        assertEquals(listOf("cleanup", "cleanup", "cleanup", "connect"), events)
        assertEquals(VpnPhase.CONNECTED, controller.status.value.phase)
    }

    @Test fun transientStartupCleanupAutomaticallyContinuesOnlyAfterConfirmation() = runTest {
        val events = mutableListOf<String>()
        var clean = false
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun recover() {
                events += "cleanup"
                if (!clean) throw RemoteCleanupFailure(AuthFailure("network_uncertain"))
            }
            override suspend fun connect(country: String): ConnectionResult {
                check(clean)
                events += "connect"
                return ConnectionResult.Verified
            }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ "owner" }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.connect("AUTO")
        runCurrent()
        assertEquals(listOf("cleanup"), events)
        assertEquals(VpnPhase.CONNECTING, controller.status.value.phase)
        assertNull(controller.status.value.attempt)
        clean = true
        advanceTimeBy(1_000); runCurrent()
        assertEquals(listOf("cleanup", "cleanup", "connect"), events)
        assertEquals(VpnPhase.CONNECTED, controller.status.value.phase)
    }

    @Test fun remoteCleanupDeadlineNeverPermitsAReplacementTunnel() = runTest {
        var cleanups = 0
        var connects = 0
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun recover() {
                cleanups++
                throw RemoteCleanupFailure(VpnOperationTimeout(IllegalStateException()))
            }
            override suspend fun connect(country: String): ConnectionResult {
                connects++
                return ConnectionResult.Verified
            }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ "owner" }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.connect("AUTO")
        runCurrent()
        advanceTimeBy(20 * 60_000L); runCurrent()
        assertTrue(cleanups in 40..45)
        assertEquals(0, connects)
        assertEquals(VpnError.CLEANUP, controller.status.value.error)
    }

    @Test fun manualDisconnectCancelsQueuedStartupCleanupRetry() = runTest {
        var cleanups = 0
        var connects = 0
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun recover() {
                cleanups++
                throw RemoteCleanupFailure(AuthFailure("offline"))
            }
            override suspend fun connect(country: String): ConnectionResult {
                connects++
                return ConnectionResult.Verified
            }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ "owner" }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.connect("AUTO")
        runCurrent()
        controller.disconnect()
        runCurrent()
        advanceTimeBy(10_000); runCurrent()
        assertEquals(1, cleanups)
        assertEquals(0, connects)
        assertEquals(VpnPhase.DISCONNECTED, controller.status.value.phase)
    }

    @Test fun healthRecoveryWaitsForRemoteCleanupBeforeTryingAnAlternateMethod() = runTest {
        val events = mutableListOf<String>()
        var previousClosed = false
        val first = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard_relay", "WireGuard+")
            override suspend fun connect(country: String): ConnectionResult {
                events += "initial"
                return ConnectionResult.Verified
            }
            override suspend fun health() = TunnelHealth.UNREACHABLE
            override suspend fun disconnect() {
                events += "cleanup"
                if (!previousClosed) throw RemoteCleanupFailure(AuthFailure("offline"))
            }
        }
        val second = object : ConnectionAdapter {
            override val method = VpnMethod("vless", "VLESS")
            override suspend fun connect(country: String): ConnectionResult {
                check(previousClosed)
                events += "replacement"
                return ConnectionResult.Verified
            }
            override suspend fun health() = TunnelHealth.HEALTHY
            override suspend fun disconnect() {}
        }
        val policy = ConnectionHealthPolicy(intervalMillis = 50, failureThreshold = 1, recoveryBackoffMillis = 10)
        val preference = MethodPreference(now = { testScheduler.currentTime })
        val controller = VpnController({ "owner" }, backgroundScope, listOf(first, second), preference,
            healthPolicy = policy, elapsedMillis = { testScheduler.currentTime })
        controller.connect("AUTO"); runCurrent()
        advanceTimeBy(50); runCurrent()
        assertEquals(listOf("initial", "cleanup"), events)
        assertEquals(VpnPhase.RECONNECTING, controller.status.value.phase)
        previousClosed = true
        advanceTimeBy(1_010); runCurrent()
        assertEquals(listOf("initial", "cleanup", "cleanup", "replacement"), events)
        assertEquals(second.method, controller.status.value.method)
    }


    @Test fun delayedServerClosureResumesOriginalConnectAfterNearlyNineteenMinutes() = runTest {
        val closureTime = 18 * 60_000L + 41_000L
        var confirmed = false
        var connects = 0
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard_relay", "WireGuard+")
            override suspend fun recover() {
                if (testScheduler.currentTime < closureTime) {
                    throw RemoteCleanupFailure(VpnOperationTimeout(IllegalStateException()))
                }
                confirmed = true
            }
            override suspend fun connect(country: String): ConnectionResult {
                check(confirmed)
                connects++
                return ConnectionResult.Verified
            }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ "owner" }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.connect("AUTO"); runCurrent()
        advanceTimeBy(closureTime - 1); runCurrent()
        assertEquals(0, connects)
        assertEquals(VpnPhase.CONNECTING, controller.status.value.phase)
        assertNull(controller.status.value.attempt)
        advanceTimeBy(30_000); runCurrent()
        assertEquals(1, connects)
        assertEquals(VpnPhase.CONNECTED, controller.status.value.phase)
    }

    @Test fun ownerChangeCancelsQueuedStartupCleanupRetry() = runTest {
        var id = "first"
        var cleanups = 0
        var connects = 0
        val adapter = object : ConnectionAdapter {
            override val method = VpnMethod("wireguard", "WireGuard")
            override suspend fun recover() {
                cleanups++
                throw RemoteCleanupFailure(AuthFailure("offline"))
            }
            override suspend fun connect(country: String): ConnectionResult {
                connects++
                return ConnectionResult.Verified
            }
            override suspend fun disconnect() {}
        }
        val controller = VpnController({ id }, backgroundScope, listOf(adapter), recovery = adapter)
        controller.connect("AUTO"); runCurrent()
        id = "second"
        advanceTimeBy(1_000); runCurrent()
        assertEquals(1, cleanups)
        assertEquals(0, connects)
    }

}
