package com.prettylisavpn.android

import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.content.edit
import com.google.gson.JsonObject
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** Independent of account credentials, device quota and the Firebase SDK. */
internal object Marketing {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val gate = Mutex()
    private val http by lazy {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .callTimeout(6, TimeUnit.SECONDS).build()
    }
    internal val enabled get() = !BuildConfig.TELEVISION && (
        BuildConfig.MARKETING_RELEASE || BuildConfig.DEBUG &&
        (BuildConfig.API_BASE_URL == "https://api.test.prettylisavpn.com" ||
            BuildConfig.API_BASE_URL == "https://127.0.0.1:18762"))

    internal fun claim(url: String?, production: Boolean = false): String? {
        val host = if (production) "prettylisavpn.com" else "test.prettylisavpn.com"
        val prefix = "https://$host/open-android/?claim="
        if (url == null || !url.startsWith(prefix) || url.length != prefix.length + 36) return null
        val value = url.removePrefix(prefix)
        return runCatching { UUID.fromString(value).toString() }.getOrNull()?.takeIf { it == value }
    }

    fun open(context: Context, intent: Intent?) {
        if (!enabled) return
        send(context, null, claim(intent?.dataString, BuildConfig.MARKETING_RELEASE))
    }

    internal fun copiedClaim(text: String): String? {
        if (!text.startsWith("plv-install:") || text.length != 48) return null
        return claim("https://test.prettylisavpn.com/open-android/?claim=" + text.substring(12))
    }

    internal fun paste(context: Context, result: (Boolean) -> Unit) {
        if (!enabled) return
        val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
        val code = runCatching { copiedClaim(clipboard?.primaryClip?.getItemAt(0)?.text?.toString().orEmpty()) }.getOrNull()
        if (code == null) result(false) else send(context.applicationContext, null, code, result)
    }

    fun session(context: Context, token: String) {
        if (enabled) send(context, token, null)
    }

    private fun send(context: Context, token: String?, code: String?, result: ((Boolean) -> Unit)? = null) {
        scope.launch {
            var linked = false
            runCatching {
                val prefs = context.getSharedPreferences("acquisition", Context.MODE_PRIVATE)
                gate.withLock {
                    if (!prefs.contains("id")) {
                        val info = context.packageManager.getPackageInfo(context.packageName, 0)
                        prefs.edit {
                            putString("id", UUID.randomUUID().toString())
                            putBoolean("existing", info.lastUpdateTime > info.firstInstallTime)
                            putString("version", BuildConfig.VERSION_NAME)
                        }
                    }
                    if (code != null) prefs.edit { putString("claim", code) }
                }
                repeat(3) { retry ->
                    if (retry > 0) delay(1500L * retry)
                    val done = gate.withLock {
                        val pending = prefs.getString("claim", null)
                        if (pending == null && token == null && prefs.getBoolean("sent", false)) return@withLock true
                        val payload = JsonObject().apply {
                            addProperty("id", prefs.getString("id", null))
                            addProperty("version", prefs.getString("version", null))
                            addProperty("existing", prefs.getBoolean("existing", true))
                            addProperty("lang", Locale.getDefault().language.ifBlank { "und" })
                            addProperty("os", Build.VERSION.SDK_INT)
                            if (pending != null) addProperty("claim", pending)
                        }
                        val request = Request.Builder().url(BuildConfig.API_BASE_URL + "/marketing/installation")
                            .post(payload.toString().toRequestBody("application/json".toMediaType()))
                        if (token != null) request.header("Authorization", "Bearer $token")
                        val success = runCatching {
                            http.newCall(request.build()).execute().use { response ->
                                if (response.isSuccessful && pending != null) {
                                    linked = com.google.gson.JsonParser.parseString(response.body?.string().orEmpty())
                                        .asJsonObject.get("attributed")?.asBoolean == true
                                }
                                response.isSuccessful
                            }
                        }.getOrDefault(false)
                        if (success) prefs.edit {
                            putBoolean("sent", true)
                            remove("claim")
                        }
                        success
                    }
                    if (done) return@runCatching
                }
            }
            if (result != null) kotlinx.coroutines.withContext(Dispatchers.Main) { result(linked) }
        }
    }
}
