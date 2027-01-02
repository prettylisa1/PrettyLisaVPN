package com.prettylisavpn.android.vpn

data class VpnMethod(val id: String, val label: String) { val shortLabel get() = label }
/** Display fallback from the allocated session, never proof of tunnel health. */
data class VpnEgress(val sessionId: String, val country: String, val ip: String?)
sealed interface ConnectionResult {
    data object Failed : ConnectionResult
    /** Only return after the real adapter has verified Internet through its own tunnel. */
    data object Verified : ConnectionResult
}
enum class AttemptIssue { API, DNS, TUNNEL, EGRESS, TIMEOUT, PERMISSION, OFFLINE }

internal fun attemptIssue(stage: String?, error: Exception?, http: Int?): AttemptIssue? = when {
    error is SecurityException || stage in setOf("PERMISSION", "CONSENT") -> AttemptIssue.PERMISSION
    stage == "RECOVERY" || stage == "ADMISSION" || stage == "PROVISIONING" -> AttemptIssue.API
    http != null && http !in 200..299 -> AttemptIssue.API
    error is java.net.UnknownHostException || stage == "DNS" -> AttemptIssue.DNS
    stage == "EGRESS_MISMATCH" -> AttemptIssue.EGRESS
    error is VpnOperationTimeout || error is java.io.InterruptedIOException -> AttemptIssue.TIMEOUT
    stage == "HTTPS" -> AttemptIssue.API
    stage in setOf("ENGINE", "START", "NETWORK", "HANDSHAKE", "VERIFICATION_FAILED") -> AttemptIssue.TUNNEL
    else -> null
}

interface ConnectionAdapter {
    val attemptStage: String? get() = null
    val probeStatus: Int? get() = null
    val method: VpnMethod
    val egress: VpnEgress? get() = null
    suspend fun connect(country: String): ConnectionResult
    suspend fun disconnect()
    suspend fun recover() {}
    suspend fun health(): TunnelHealth = TunnelHealth.UNKNOWN
}

enum class TunnelHealth { HEALTHY, UNREACHABLE, NO_NETWORK, UNKNOWN, SUSPENDED }

data class ConnectionHealthPolicy(
    val intervalMillis: Long = 30_000,
    val retryMillis: Long = 5_000,
    val failureThreshold: Int = 3,
    val maxRecoveries: Int = 3,
    val recoveryWindowMillis: Long = 10 * 60_000,
    val recoveryBackoffMillis: Long = 3_000,
)
