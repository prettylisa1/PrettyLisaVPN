package com.prettylisavpn.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.foundation.clickable
import androidx.compose.ui.semantics.Role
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
    var methods by remember { mutableStateOf(emptyList<String>()) }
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
            methods = result.getAsJsonArray("available").map { it.asString }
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
            RemoteControls(rules, methods, catalog, busy) { edit = it }
        }
    }
}

@Composable
private fun RemoteSection(
    label: String, summary: String, tag: String, content: @Composable ColumnScope.() -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    BrandCard {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag(tag)
                .clickable(role = Role.Button) { open = !open },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(label, style = MaterialTheme.typography.titleMedium)
                Text(summary, style = MaterialTheme.typography.bodyMedium, color = Brand.Scorpion)
            }
            Icon(if (open) Icons.Outlined.KeyboardArrowUp else Icons.Outlined.KeyboardArrowDown, null)
        }
        if (open) content()
    }
}

@Composable
internal fun RemoteControls(
    rules: RemoteRules, methods: List<String>, catalog: List<TrafficService>,
    busy: Boolean, change: (RemoteRules) -> Unit,
) {
    val tr = strings()
    val modes = listOf("all" to R.string.traffic_all_short, "include" to R.string.traffic_include_short,
        "exclude" to R.string.traffic_exclude_short)
    RemoteSection(tr(R.string.remote_mode), tr(modes.first { it.first == rules.mode }.second), "remote-mode") {
        modes.forEach { (id, label) ->
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("traffic-mode-$id")
                .clickable(enabled = !busy, role = Role.RadioButton) { change(rules.copy(mode = id)) },
                verticalAlignment = Alignment.CenterVertically) {
                RadioButton(selected = rules.mode == id, onClick = null, enabled = !busy)
                Text(tr(label), Modifier.padding(start = 12.dp))
            }
        }
    }
    if (rules.mode != "all") {
        val ids = if (rules.mode == "include") rules.include else rules.exclude
        RemoteSection(tr(R.string.remote_services), tr(R.string.remote_count) + " · " + ids.size, "traffic-services") {
            val list = TrafficList(services = ids.mapNotNull { id -> catalog.find { it.id == id } })
            var query by remember(rules.mode) { mutableStateOf("") }
            OutlinedTextField(query, { query = it }, singleLine = true, label = { Text(tr(R.string.traffic_search)) },
                modifier = Modifier.fillMaxWidth().testTag("traffic-search"))
            ServiceChoices(catalog, rules.mode, list, query, busy, 64) { selection ->
                val next = selection.services.map { it.id }
                change(if (rules.mode == "include") rules.copy(include = next) else rules.copy(exclude = next))
            }
        }
    }
    RemoteSection(tr(R.string.automatic_route), tr(if (rules.automatic) R.string.remote_on else R.string.remote_off), "remote-route") {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(tr(R.string.remote_direct), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            Switch(rules.automatic, { change(rules.copy(automatic = it)) }, enabled = !busy, modifier = Modifier.testTag("remote-automatic"))
        }
    }
    val summary = if (rules.methods.isEmpty()) tr(R.string.all_methods) else tr(R.string.remote_count) + " · " + rules.methods.size
    RemoteSection(tr(R.string.connection_methods), summary, "remote-methods") {
        val selected = rules.methods.ifEmpty { methods }
        MethodCheckbox(tr(R.string.all_methods), rules.methods.isEmpty(), !busy && rules.methods.isNotEmpty(),
            "remote-all-methods", { change(rules.copy(methods = emptyList())) })
        HorizontalDivider()
        methods.chunked(2).forEach { pair ->
            Row(Modifier.fillMaxWidth()) {
                pair.forEach { id ->
                    val index = selected.indexOf(id)
                    val name = connectionMethods.find { it.id == id }?.label ?: if (id == "https_proxy") "HTTPS proxy" else id
                    val prefix = if (index >= 0 && rules.methods.isNotEmpty()) "${index + 1} · " else ""
                    MethodCheckbox(prefix + name, index >= 0, !busy && (index < 0 || selected.size > 1),
                        "remote-method-$id", {
                            change(rules.copy(methods = if (index >= 0) selected - id else selected + id))
                        }, Modifier.weight(1f))
                }
            }
        }
    }
}
