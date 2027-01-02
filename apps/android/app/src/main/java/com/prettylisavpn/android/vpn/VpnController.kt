package com.prettylisavpn.android.vpn

import com.prettylisavpn.android.auth.AuthFailure
import com.prettylisavpn.android.diagnostics.*

import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.channels.Channel

enum class VpnPhase { DISCONNECTED, CONNECTING, CONNECTED, CHECKING, WAITING_NETWORK, RECONNECTING, DISCONNECTING, FAILED }
enum class VpnError { METHODS_EXHAUSTED, CLEANUP, ACCESS, UNSTABLE, DEMO_LIMIT, FREE_LIMIT }
/** Preserve the existing support API v2 vocabulary. */
internal fun supportFailureCode(error: VpnError?): String? = if (error == VpnError.FREE_LIMIT) "ACCESS" else error?.name
data class VpnAttempt(val method: VpnMethod, val previousMethod: VpnMethod? = null)
data class VpnStatus(val phase: VpnPhase = VpnPhase.DISCONNECTED, val error: VpnError? = null,
    val method: VpnMethod? = null, val attempt: VpnAttempt? = null, val egress: VpnEgress? = null, val issue: AttemptIssue? = null)
interface VpnActions {
    val status: kotlinx.coroutines.flow.StateFlow<VpnStatus>
    fun connect(country: String)
    fun disconnect()
    fun resetMethods(country: String) {}
}

/** One executor for verified adapters; cleanup fences every fallback attempt. */
class VpnController(
    private val owner: () -> String?,
    private val scope: CoroutineScope,
    private val adapters: List<ConnectionAdapter>,
    private val preference: MethodPreference = MethodPreference(),
    private val recovery: ConnectionAdapter? = null,
    private val enabledMethods: () -> Collection<String>? = { null },
    private val healthPolicy: ConnectionHealthPolicy? = null,
    private val elapsedMillis: () -> Long = { System.nanoTime() / 1_000_000 },
    private val uplink: () -> Boolean = { true },
    private val diagnostics: (DiagnosticEvent) -> Unit = {},
) : VpnActions {
    private fun record(kind: DiagnosticKind, method: VpnMethod? = null, outcome: DiagnosticOutcome? = null,
        failure: DiagnosticFailure? = null, duration: Long? = null, country: String? = null) {
        runCatching { diagnostics(DiagnosticEvent(java.time.Instant.now().toString(), elapsedMillis(), kind,
            method = method?.id, outcome = outcome, failure = failure, duration_ms = duration?.coerceAtLeast(0), country = country)) }
    }
    private val mutable = MutableStateFlow(VpnStatus())
    override val status = mutable.asStateFlow()
    private var operation: Job? = null
    private var stopping: Job? = null
    private var active: ConnectionAdapter? = null
    private var remoteCleanupPending = false
    private var startupRecovery: Job? = null
    private var recoveredOwner: String? = null
    private var restart: Job? = null
    private var resetRequested = false
    private var intentRevision = 0L
    private val healthWake = Channel<Unit>(Channel.CONFLATED)

    override fun connect(country: String) {
        if (operation?.isActive == true || stopping?.isActive == true || (active != null && !remoteCleanupPending)) return
        if (country != "AUTO" && !country.matches(Regex("[A-Z]{2}"))) return
        val id = owner() ?: return
        record(DiagnosticKind.VPN_CONNECT, country = country)
        intentRevision++
        operation = scope.launch {
            val recoveries = ArrayDeque<Long>()
            try {
                if (startupRecovery?.isActive == true || remoteCleanupPending || (recovery != null && recoveredOwner != id)) {
                    mutable.value = VpnStatus(VpnPhase.CONNECTING)
                }
                startupRecovery?.join()
                if (owner() != id) { mutable.value = VpnStatus(); return@launch }
                if (remoteCleanupPending) retryRemoteCleanup(id) { finishCleanup() }
                if (recovery != null && recoveredOwner != id) {
                    try { retryRemoteCleanup(id) { recoverStartup(id) } }
                    catch (cancel: CancellationException) { throw cancel }
                    catch (_: Exception) {
                        mutable.value = VpnStatus(error = VpnError.CLEANUP)
                        return@launch
                    }
                }
                while (true) {
                    ensureActive()
                    if (owner() != id) { mutable.value = VpnStatus(); return@launch }
                    var previous: VpnMethod? = null
                    val selected = enabledMethods()
                    val allowed = if (selected == null) adapters else selected.distinct().mapNotNull { method -> adapters.find { it.method.id == method } }
                    val priority = preference.order(allowed.map { it.method.id }.distinct())
                    val ordered = allowed.sortedBy { priority.indexOf(it.method.id) }
                    var connectedAdapter: ConnectionAdapter? = null
                    val pending = ArrayDeque(ordered)
                    // With a single relay method there is no alternate adapter. Let AUTO
                    // request one more route after two consecutive verification failures.
                    val retryLimit = if (ordered.singleOrNull()?.method?.id == "wireguard_relay") 2 else 1
                    var retries = 0
                    var lastIssue: AttemptIssue? = null
                    while (pending.isNotEmpty()) {
                        val adapter = pending.removeFirst()
                        if (!uplink()) {
                            mutable.value = VpnStatus(VpnPhase.WAITING_NETWORK, method = adapter.method)
                            val restored = withTimeoutOrNull(60_000) {
                                while (owner() == id && !uplink()) delay(1_000)
                                true
                            }
                            if (restored == null) {
                                lastIssue = AttemptIssue.OFFLINE
                                break
                            }
                        }
                        ensureActive()
                        if (owner() != id) { mutable.value = VpnStatus(); return@launch }
                        mutable.value = VpnStatus(VpnPhase.CONNECTING, attempt = VpnAttempt(adapter.method, previous))
                        var cause: Exception? = null
                        var routeFailure = false
                        var connected = false
                        var terminalError: VpnError? = null
                        val started = elapsedMillis()
                        var outcome = DiagnosticOutcome.FAILED
                        var failure: DiagnosticFailure? = null
                        record(DiagnosticKind.VPN_ATTEMPT, adapter.method, DiagnosticOutcome.STARTED)
                        try {
                            val result = adapter.connect(country)
                            ensureActive()
                            if (owner() == id && result == ConnectionResult.Verified) {
                                active = adapter; connected = true; connectedAdapter = adapter
                                preference.remember(adapter.method.id)
                                outcome = DiagnosticOutcome.SUCCESS
                                mutable.value = VpnStatus(VpnPhase.CONNECTED, method = adapter.method, egress = adapter.egress)
                            }
                        } catch (e: CancellationException) { outcome = DiagnosticOutcome.CANCELLED; failure = diagnosticFailure(e); throw e }
                        catch (error: AuthFailure) {
                            cause = error
                            failure = diagnosticFailure(error)
                            terminalError = when (error.code.uppercase()) {
                                "DEMO_QUOTA_EXHAUSTED" -> VpnError.DEMO_LIMIT
                                "FREE_QUOTA_EXHAUSTED", "FREE_DAILY_LIMIT_REACHED" -> VpnError.FREE_LIMIT
                                "REGISTRATION_REQUIRED", "FREE_QUOTA_RESERVED", "DEVICE_REVOKED", "ACCOUNT_UNAVAILABLE",
                                "USER_BLOCKED", "INVALID_SESSION", "REAUTH_REQUIRED", "AUTHENTICATION_REQUIRED",
                                "INVALID_ACCESS_TOKEN", "INVALID_REFRESH_TOKEN" -> VpnError.ACCESS
                                else -> null
                            }
                        }
                        catch (error: Exception) { cause = error; failure = diagnosticFailure(error) }
                        finally {
                            if (outcome == DiagnosticOutcome.FAILED) {
                                lastIssue = attemptIssue(adapter.attemptStage, cause, adapter.probeStatus)
                                routeFailure = adapter.attemptStage in setOf("DNS", "HTTPS", "HANDSHAKE",
                                    "NETWORK", "EGRESS_MISMATCH", "VERIFICATION_FAILED") &&
                                    cause !is AuthFailure && adapter.probeStatus !in listOf(401, 403)
                                if (adapter.probeStatus in listOf(401, 403)) terminalError = VpnError.ACCESS
                                failure = when (lastIssue) {
                                    AttemptIssue.TIMEOUT -> DiagnosticFailure.TIMEOUT
                                    AttemptIssue.DNS -> DiagnosticFailure.DNS
                                    AttemptIssue.PERMISSION -> DiagnosticFailure.PERMISSION
                                    else -> failure ?: DiagnosticFailure.OTHER
                                }
                            }
                            record(DiagnosticKind.VPN_RESULT, adapter.method, outcome, failure, elapsedMillis() - started)
                            if (!connected) {
                                active = adapter
                                try {
                                    finishCleanup()
                                } catch (error: RemoteCleanupFailure) {
                                    // Always stop locally. Retry remote confirmation only while
                                    // this connect intent and the original account remain active.
                                    ensureActive()
                                    if (terminalError != null || !error.transient()) throw error
                                    mutable.value = VpnStatus(VpnPhase.RECONNECTING, method = adapter.method)
                                    delay(1_000)
                                    retryRemoteCleanup(id) { finishCleanup() }
                                }
                            }
                        }
                        ensureActive()
                        if (owner() != id) { mutable.value = VpnStatus(); return@launch }
                        if (terminalError != null) {
                            mutable.value = VpnStatus(VpnPhase.FAILED, terminalError)
                            return@launch
                        }
                        if (connected) break
                        previous = adapter.method
                        if (lastIssue == AttemptIssue.PERMISSION) break
                        if (retries < retryLimit && country == "AUTO" && routeFailure) {
                            retries++
                            pending.addFirst(adapter)
                            delay(500L * retries)
                        }
                    }
                    val adapter = connectedAdapter ?: run {
                        mutable.value = VpnStatus(VpnPhase.FAILED, VpnError.METHODS_EXHAUSTED, method = previous, issue = lastIssue)
                        return@launch
                    }
                    val policy = healthPolicy ?: return@launch
                    val broken = watchConnection(id, adapter, policy)
                    ensureActive()
                    if (broken) preference.failedAfterConnection(adapter.method.id)
                    mutable.value = VpnStatus(VpnPhase.RECONNECTING, method = adapter.method)
                    if (broken) retryRemoteCleanup(id) { finishCleanup() } else finishCleanup()
                    ensureActive()
                    if (!broken || owner() != id) { mutable.value = VpnStatus(VpnPhase.FAILED, VpnError.ACCESS); return@launch }
                    val instant = elapsedMillis()
                    while (recoveries.isNotEmpty() && instant - recoveries.first() >= policy.recoveryWindowMillis) recoveries.removeFirst()
                    if (recoveries.size >= policy.maxRecoveries) {
                        mutable.value = VpnStatus(VpnPhase.FAILED, VpnError.UNSTABLE); return@launch
                    }
                    recoveries.addLast(instant)
                    delay(policy.recoveryBackoffMillis)
                }
            } catch (e: CancellationException) { throw e }
            catch (error: Exception) { reportCleanupFailure(error) }
        }
    }
    /**
     * A retry is for the same old lease only. Adapter recovery does not return until
     * cleanup is authoritative. Cancellation or an owner change cannot start a new tunnel.
     */
    private suspend fun retryRemoteCleanup(id: String, operation: suspend () -> Unit) {
        var lastFailure: RemoteCleanupFailure? = null
        val recovered = withTimeoutOrNull(20 * 60_000L) {
            var backoff = 1_000L
            while (true) {
                currentCoroutineContext().ensureActive()
                if (owner() != id) throw AuthFailure("reauth_required")
                try {
                    operation()
                    return@withTimeoutOrNull true
                } catch (error: RemoteCleanupFailure) {
                    if (!error.transient()) throw error
                    lastFailure = error
                    delay(backoff)
                    backoff = if (backoff == 1_000L) 3_000L else (backoff * 2).coerceAtMost(30_000L)
                }
            }
        }
        if (recovered == null) {
            throw lastFailure ?: RemoteCleanupFailure(VpnOperationTimeout(IllegalStateException("VPN_CLEANUP_RETRY_EXHAUSTED")))
        }
    }
    private fun RemoteCleanupFailure.transient() = when (val failure = cause) {
        is AuthFailure -> failure.code.lowercase() in setOf("offline", "network_uncertain", "service_unavailable", "vpn_node_unavailable")
        is VpnOperationTimeout, is IOException -> true
        else -> false
    }

    private suspend fun finishCleanup() {
        try {
            withContext(NonCancellable) { active?.disconnect() }
        } catch (error: RemoteCleanupFailure) {
            remoteCleanupPending = true
            throw error
        }
        active = null
        remoteCleanupPending = false
    }
    private fun reportCleanupFailure(error: Exception) {
        if (error is RemoteCleanupFailure) remoteCleanupPending = true
        mutable.value = if (remoteCleanupPending) VpnStatus(error = VpnError.CLEANUP)
            else VpnStatus(VpnPhase.FAILED, VpnError.CLEANUP)
    }
    override fun disconnect() {
        record(DiagnosticKind.VPN_DISCONNECT, active?.method)
        intentRevision++
        resetRequested = false
        restart?.cancel(); restart = null
        stop()
    }
    private fun stop() {
        if (stopping?.isActive == true) return
        operation?.cancel()
        mutable.value = VpnStatus(VpnPhase.DISCONNECTING)
        stopping = scope.launch {
            operation?.join()
            startupRecovery?.join()
            try {
                finishCleanup()
                mutable.value = VpnStatus(if (resetRequested) VpnPhase.RECONNECTING else VpnPhase.DISCONNECTED)
            } catch (cancel: CancellationException) { throw cancel }
            catch (error: Exception) { reportCleanupFailure(error) }
        }
    }
    override fun resetMethods(country: String) {
        if (country != "AUTO" && !country.matches(Regex("[A-Z]{2}"))) return
        val id = owner() ?: return
        record(DiagnosticKind.VPN_RESET, country = country)
        val revision = ++intentRevision
        restart?.cancel()
        resetRequested = true
        preference.clear()
        stop()
        restart = scope.launch {
            stopping?.join()
            if (intentRevision == revision) {
                resetRequested = false
                if (active == null && mutable.value.phase == VpnPhase.RECONNECTING) {
                    if (owner() == id) connect(country) else mutable.value = VpnStatus(VpnPhase.FAILED, VpnError.ACCESS)
                }
            }
        }
    }
    fun transportLost(method: String) {
        record(DiagnosticKind.VPN_TRANSPORT_LOST, adapters.firstOrNull { it.method.id == method }?.method)
        if (healthPolicy != null && active?.method?.id == method && stopping?.isActive != true &&
            mutable.value.phase in setOf(VpnPhase.CONNECTED, VpnPhase.CHECKING, VpnPhase.WAITING_NETWORK)) {
            mutable.value = VpnStatus(VpnPhase.CHECKING, method = active?.method)
            healthWake.trySend(Unit)
        }
    }
    fun checkAfterWake() {
        if (active != null && operation?.isActive == true &&
            mutable.value.phase in setOf(VpnPhase.CONNECTED, VpnPhase.CHECKING, VpnPhase.WAITING_NETWORK)) {
            healthWake.trySend(Unit)
        }
    }
    private suspend fun watchConnection(id: String, adapter: ConnectionAdapter, policy: ConnectionHealthPolicy): Boolean {
        var failures = 0
        var wait = policy.intervalMillis
        while (true) {
            withTimeoutOrNull(wait) { healthWake.receive() }
            currentCoroutineContext().ensureActive()
            if (owner() != id) return false
            val started = elapsedMillis()
            var failure: DiagnosticFailure? = null
            val health = try { adapter.health() }
                catch (cancel: CancellationException) { throw cancel }
                catch (error: Exception) { failure = diagnosticFailure(error); TunnelHealth.UNKNOWN }
            record(DiagnosticKind.VPN_HEALTH, adapter.method, DiagnosticOutcome.valueOf(health.name), failure, elapsedMillis() - started)
            currentCoroutineContext().ensureActive()
            if (owner() != id) return false
            when (health) {
                TunnelHealth.SUSPENDED -> { failures = 0 } // Doze forbids probes; retain the last real state.
                TunnelHealth.HEALTHY -> { failures = 0; mutable.value = VpnStatus(VpnPhase.CONNECTED, method = adapter.method, egress = adapter.egress) }
                TunnelHealth.NO_NETWORK -> { failures = 0; mutable.value = VpnStatus(VpnPhase.WAITING_NETWORK, method = adapter.method) }
                TunnelHealth.UNKNOWN -> { failures = 0; mutable.value = VpnStatus(VpnPhase.CHECKING, method = adapter.method) }
                TunnelHealth.UNREACHABLE -> {
                    failures++
                    mutable.value = VpnStatus(VpnPhase.CHECKING, method = adapter.method)
                    if (failures >= policy.failureThreshold) return true
                }
            }
            wait = if (health in setOf(TunnelHealth.HEALTHY, TunnelHealth.UNKNOWN, TunnelHealth.SUSPENDED)) policy.intervalMillis else policy.retryMillis
        }
    }
    suspend fun beforeLogout() { disconnect(); stopping?.join() }
    suspend fun beforeForget() = beforeLogout()
    suspend fun confirmedDeviceRevocation() = beforeLogout()
    fun recover() {
        val id = owner() ?: return
        if (recovery == null || recoveredOwner == id || startupRecovery?.isActive == true ||
            active != null || operation?.isActive == true || stopping?.isActive == true) return
        startupRecovery = scope.launch {
            try { recoverStartup(id) }
            catch (error: CancellationException) { throw error }
            catch (_: Exception) { /* An explicit Connect can retry before creating a new lease. */ }
        }
    }
    private suspend fun recoverStartup(id: String) {
        record(DiagnosticKind.VPN_RECOVER, outcome = DiagnosticOutcome.STARTED)
        recovery?.recover()
        recoveredOwner = id
    }
}
