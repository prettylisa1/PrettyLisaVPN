package com.prettylisavpn.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.prettylisavpn.android.R
import com.prettylisavpn.android.data.*
import com.prettylisavpn.android.vpn.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
internal fun SyncPreferences(model: ScreenModel) {
    val sessions = model.remote ?: return
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(model, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val traffic = DeviceTrafficSelection.get(context)
            val methods = DeviceMethodSelection.get(context)
            val available = connectionMethods.map { it.id }
            while (true) {
                try {
                    val owner = sessions.profile?.id
                    val local = traffic.current()
                    val report = local.report(methods.current())
                    val result = sessions.remote("devices/preferences/sync", mapOf("available" to available, "rules" to report))
                    if (result.get("pending").asBoolean && model.vpn?.status?.value?.phase == VpnPhase.DISCONNECTED) {
                        val rules = result.rules()
                        val next = rules.resolve(local, sessions.catalog())
                        check(owner != null && sessions.profile?.id == owner && available.containsAll(rules.methods))
                        if (traffic.current() == local && methods.current().orEmpty() == report.methods &&
                            model.vpn?.status?.value?.phase == VpnPhase.DISCONNECTED) {
                            traffic.save(next)
                            methods.replace(rules.methods)
                        }
                    }
                } catch (cancel: CancellationException) { throw cancel }
                catch (_: Exception) { /* Offline / older backend: keep the current local rules. */ }
                delay(15000)
            }
        }
    }
}

@Composable
internal fun RemoteEditor(model: ScreenModel, device: Device, back: () -> Unit) {
    val sessions = model.remote ?: return
    val path = "devices/" + device.id + "/preferences"
    RemoteDeviceScreen(device.name, back, { sessions.remote(path) }, { sessions.catalog() }) { revision, rules ->
        sessions.remote(path, mapOf("revision" to revision, "rules" to rules))
    }
}

@Composable
internal fun RemoteDeviceScreen(
    name: String, back: () -> Unit, load: suspend () -> com.google.gson.JsonObject,
    loadCatalog: suspend () -> List<TrafficService>, submit: suspend (Int, RemoteRules) -> Unit,
) {
    val tr = strings()
    val scope = rememberCoroutineScope()
    var edit by remember { mutableStateOf<RemoteRules?>(null) }
    var revision by remember { mutableIntStateOf(0) }
    var catalog by remember { mutableStateOf(emptyList<TrafficService>()) }
    var status by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var refresh by remember { mutableIntStateOf(0) }
    var original by remember { mutableStateOf<RemoteRules?>(null) }
    BackHandler { back() }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val phase by lifecycle.currentStateFlow.collectAsState()
    LaunchedEffect(refresh, status, phase) {
        if (phase.isAtLeast(Lifecycle.State.STARTED) && status == R.string.remote_none) {
            delay(10000)
            refresh++
        }
    }
    LaunchedEffect(refresh) {
        busy = true
        status = 0
        edit = null
        original = null
        try {
            val result = load()
            if (result.get("revision").asInt == 0) {
                status = R.string.remote_none
                return@LaunchedEffect
            }
            revision = result.get("revision").asInt
            catalog = loadCatalog()
            original = result.rules()
            edit = original
            status = if (result.get("pending").asBoolean) R.string.remote_wait else R.string.remote_applied
        } catch (cancel: CancellationException) { throw cancel }
        catch (_: Exception) { status = R.string.remote_load_failed }
        finally { busy = false }
    }
    var confirmRefresh by remember { mutableStateOf(false) }
    val dirty = edit != original
    if (confirmRefresh) {
        AlertDialog(
            onDismissRequest = { confirmRefresh = false },
            text = { Text(tr(R.string.remote_discard)) },
            confirmButton = { TextButton({ confirmRefresh = false; refresh++ }) { Text(tr(R.string.ui_refresh)) } },
            dismissButton = { TextButton({ confirmRefresh = false }) { Text(tr(R.string.ui_cancel)) } },
        )
    }
    PhoneScreen("remote-editor", onRefresh = {
        if (!busy) { if (dirty) confirmRefresh = true else refresh++ }
    }, refreshing = busy) {
        NavigationHeading(name, back)
        edit?.let { rules ->
            BrandActionButton(tr(R.string.traffic_save), {
                busy = true
                scope.launch {
                    try {
                        rules.resolve(TrafficSelection(), catalog)
                        submit(revision, rules)
                        refresh++
                    } catch (cancel: CancellationException) { throw cancel }
                    catch (_: Exception) { status = R.string.traffic_save_failed }
                    finally { busy = false }
                }
            }, Modifier.testTag("remote-save"), enabled = !busy && dirty)
        }
        if (status != 0 && (!dirty || status == R.string.traffic_save_failed)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (status == R.string.remote_none) {
                    CircularProgressIndicator(Modifier.size(18.dp), color = Brand.Viking, strokeWidth = 2.dp)
                }
                Text(tr(status), style = MaterialTheme.typography.bodyMedium, color = Brand.Mercury)
            }
        }
        edit?.let { rules ->
            RemoteControls(rules, catalog, busy) { edit = it }
        }
    }
}

@Composable
private fun RemoteControls(
    rules: RemoteRules, catalog: List<TrafficService>, busy: Boolean, change: (RemoteRules) -> Unit,
) {
    val tr = strings()
    BrandCard {
        TrafficModeMenu(rules.mode, busy) { change(rules.copy(mode = it)) }
        if (rules.mode != "all") {
            val ids = if (rules.mode == "include") rules.include else rules.exclude
            val list = TrafficList(services = ids.mapNotNull { id -> catalog.find { it.id == id } })
            var open by remember(rules.mode) { mutableStateOf(false) }
            Text(tr(R.string.traffic_selected_label), style = MaterialTheme.typography.bodyMedium)
            SelectedServices(list)
            Button({ open = !open }, Modifier.fillMaxWidth().testTag("traffic-services"), enabled = !busy,
                colors = ButtonDefaults.buttonColors(containerColor = Brand.Viking, contentColor = Brand.Black),
                shape = MaterialTheme.shapes.medium) {
                Text(tr(R.string.traffic_services))
                Icon(if (open) Icons.Outlined.KeyboardArrowUp else Icons.Outlined.KeyboardArrowDown, null)
            }
            if (open) {
                var query by remember { mutableStateOf("") }
                OutlinedTextField(query, { query = it }, singleLine = true, label = { Text(tr(R.string.traffic_search)) },
                    modifier = Modifier.fillMaxWidth().testTag("traffic-search"))
                ServiceChoices(catalog, rules.mode, list, query, busy, 64) { selection ->
                    val next = selection.services.map { it.id }
                    change(if (rules.mode == "include") rules.copy(include = next) else rules.copy(exclude = next))
                }
            }
        }
    }
}
