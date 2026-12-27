// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import android.app.StatusBarManager
import android.content.ComponentName
import android.graphics.drawable.Icon as PlatformIcon
import android.media.MediaRecorder
import android.os.Build
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.akroa.BuildConfig
import app.akroa.R
import app.akroa.core.ApiResult
import app.akroa.core.LocalState
import app.akroa.core.AkroaApi
import app.akroa.core.ServerAddress
import app.akroa.core.Sync
import app.akroa.data.AppLock
import app.akroa.graph
import app.akroa.quick.AkroaTile
import app.akroa.quick.AkroaWidget
import app.akroa.sync.SyncScheduler
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private sealed interface Probe {
    data object None : Probe
    data object Running : Probe
    data class Done(val ok: Boolean, val text: Int) : Probe
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun Settings(onBack: () -> Unit) {
    val context = LocalContext.current
    val graph = context.graph
    val settings = graph.settings
    val version by settings.version.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val focus = LocalFocusManager.current

    fun say(text: String) {
        scope.launch {
            snackbar.currentSnackbarData?.dismiss()
            snackbar.showSnackbar(text)
        }
    }

    // --- Server ---
    // A build made for one server offers its address. Nothing is saved or sent until Save is pressed.
    var address by rememberSaveable { mutableStateOf(settings.serverUrl ?: BuildConfig.DEFAULT_SERVER_URL) }
    // The token is never put in saved state, which Android may write to disk.
    var token by remember { mutableStateOf("") }
    var showToken by remember { mutableStateOf(false) }
    var addressError by remember { mutableStateOf<Int?>(null) }
    var tokenError by remember { mutableStateOf<Int?>(null) }
    var probe by remember { mutableStateOf<Probe>(Probe.None) }
    var scanning by remember { mutableStateOf(false) }
    var askRemove by remember { mutableStateOf(false) }
    var showLicences by remember { mutableStateOf(false) }
    val configured = remember(version) { settings.serverConfigured }

    val savedText = stringResource(R.string.set_saved)
    val removedText = stringResource(R.string.set_removed)
    val scannedText = stringResource(R.string.qr_scanned)

    // A pairing link fills the fields exactly as a scan does. Saving stays a button press.
    val offer by graph.pairingOffer.collectAsStateWithLifecycle()
    LaunchedEffect(offer) {
        val pair = offer ?: return@LaunchedEffect
        graph.pairingOffer.value = null
        address = pair.url
        token = pair.token
        addressError = null
        tokenError = null
        probe = Probe.None
        say(scannedText)
    }

    /** The typed address, checked. Sets the error under the field when it is not usable. */
    fun checkedAddress(): String? = when (val c = ServerAddress.check(address, allowCleartext = BuildConfig.DEBUG)) {
        is ServerAddress.Check.Ok -> {
            addressError = null
            c.url
        }
        is ServerAddress.Check.Bad -> {
            addressError = when (c.problem) {
                ServerAddress.Problem.EMPTY -> R.string.set_err_empty
                ServerAddress.Problem.NOT_AN_ADDRESS -> R.string.set_err_not_address
                ServerAddress.Problem.NEEDS_HTTPS -> R.string.set_err_https
            }
            null
        }
    }

    fun needsToken(): Boolean {
        val missing = token.isBlank() && !configured
        tokenError = if (missing) R.string.set_err_token else null
        return missing
    }

    val test: () -> Unit = test@{
        focus.clearFocus()
        val url = checkedAddress()
        if (needsToken() || url == null) return@test
        probe = Probe.Running
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                val t = token.ifBlank { settings.token.orEmpty() }
                try {
                    AkroaApi(url, t).health()
                } catch (e: Exception) {
                    ApiResult.Unreachable(e.message.orEmpty())
                }
            }
            probe = when (result) {
                is ApiResult.Ok ->
                    if (result.value.status == "ok" && result.value.api == 1) Probe.Done(true, R.string.set_test_ok)
                    else Probe.Done(false, R.string.set_test_wrong)
                is ApiResult.Refused ->
                    if (result.http == 401 || result.http == 403) Probe.Done(false, R.string.set_test_unauthorized)
                    else Probe.Done(false, R.string.set_test_wrong)
                is ApiResult.Unreachable -> Probe.Done(false, R.string.set_test_unreachable)
            }
        }
    }

    val save: () -> Unit = save@{
        focus.clearFocus()
        val url = checkedAddress()
        if (needsToken() || url == null) return@save
        val typed = token
        scope.launch {
            withContext(Dispatchers.IO) {
                settings.serverUrl = url
                if (typed.isNotBlank()) settings.token = typed
                // A new server or token is a reason to try again what was refused before.
                graph.store.list().filter { it.state == LocalState.FAILED }.forEach { Sync.requeue(graph.store, it.clientId) }
                graph.ops.retryFailed()
                graph.refresh()
            }
            token = ""
            showToken = false
            address = url
            SyncScheduler.kick(context, replace = true)
            say(savedText)
        }
    }

    Scaffold(
        topBar = { ScreenBar(stringResource(R.string.settings), onBack) },
        snackbarHost = { SnackbarHost(snackbar) },
        containerColor = MaterialTheme.colorScheme.background,
    ) { inner ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(inner)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(22.dp),
        ) {
            Section(stringResource(R.string.set_server)) {
                Text(
                    stringResource(R.string.set_server_intro),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(14.dp))
                // Addresses and tokens read left to right in every language.
                val ltr = LocalTextStyle.current.copy(textDirection = TextDirection.Ltr)
                OutlinedTextField(
                    value = address,
                    onValueChange = {
                        address = it.trim()
                        addressError = null
                        probe = Probe.None
                    },
                    label = { Text(stringResource(R.string.set_address)) },
                    placeholder = { Text("https://", style = ltr) },
                    singleLine = true,
                    isError = addressError != null,
                    supportingText = addressError?.let { e -> { Text(stringResource(e)) } },
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Uri,
                        autoCorrectEnabled = false,
                        imeAction = ImeAction.Next,
                    ),
                    textStyle = ltr,
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(10.dp))
                OutlinedTextField(
                    value = token,
                    onValueChange = {
                        token = it.trim()
                        tokenError = null
                        probe = Probe.None
                    },
                    label = { Text(stringResource(R.string.set_token)) },
                    singleLine = true,
                    isError = tokenError != null,
                    supportingText = {
                        val e = tokenError
                        when {
                            e != null -> Text(stringResource(e))
                            configured -> Text(stringResource(R.string.set_token_saved))
                        }
                    },
                    visualTransformation = if (showToken) VisualTransformation.None else PasswordVisualTransformation(),
                    trailingIcon = {
                        IconButton(onClick = { showToken = !showToken }) {
                            Icon(
                                painterResource(if (showToken) R.drawable.ic_eye_off else R.drawable.ic_eye),
                                contentDescription = stringResource(if (showToken) R.string.set_token_hide else R.string.set_token_show),
                            )
                        }
                    },
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Password,
                        autoCorrectEnabled = false,
                        imeAction = ImeAction.Done,
                    ),
                    textStyle = ltr,
                    modifier = Modifier.fillMaxWidth(),
                )

                AnimatedContent(
                    targetState = probe,
                    transitionSpec = { fade() },
                    label = "probe",
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                ) { p ->
                    when (p) {
                        Probe.None -> Spacer(Modifier.height(4.dp))
                        Probe.Running -> Row(Modifier.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(Modifier.size(18.dp), color = LocalAkroaColors.current.wait, strokeWidth = 2.dp)
                            Spacer(Modifier.width(10.dp))
                            Text(stringResource(R.string.set_testing), style = MaterialTheme.typography.bodyMedium)
                        }
                        is Probe.Done -> Row(Modifier.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            val tint = if (p.ok) LocalAkroaColors.current.good else MaterialTheme.colorScheme.error
                            Icon(
                                painterResource(if (p.ok) R.drawable.ic_check else R.drawable.ic_error),
                                contentDescription = null,
                                tint = tint,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(Modifier.width(10.dp))
                            Text(stringResource(p.text), style = MaterialTheme.typography.bodyMedium, color = tint)
                        }
                    }
                }

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Button(shape = ButtonShape, onClick = save, modifier = Modifier.heightIn(min = 48.dp)) { Text(stringResource(R.string.save)) }
                    OutlinedButton(shape = ButtonShape, onClick = test, enabled = probe != Probe.Running, modifier = Modifier.heightIn(min = 48.dp)) {
                        Text(stringResource(R.string.set_test))
                    }
                    OutlinedButton(
                        shape = ButtonShape,
                        onClick = { scanning = true },
                        contentPadding = PaddingValues(horizontal = 16.dp),
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Icon(painterResource(R.drawable.ic_qr), contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(stringResource(R.string.set_scan))
                    }
                }
                AnimatedVisibility(
                    configured,
                    enter = fadeIn(tween(160)) + expandVertically(tween(200, easing = Ease)),
                    exit = fadeOut(tween(100)) + shrinkVertically(tween(160, easing = Ease)),
                ) {
                    TextButton(shape = ButtonShape, onClick = { askRemove = true }, modifier = Modifier.padding(top = 4.dp).offset(x = (-12).dp).heightIn(min = 48.dp)) {
                        Text(stringResource(R.string.set_remove), color = MaterialTheme.colorScheme.error)
                    }
                }
            }

            Section(stringResource(R.string.set_upload)) {
                var wifiOnly by remember(version) { mutableStateOf(settings.wifiOnly) }
                SwitchRow(
                    title = stringResource(R.string.set_wifi_only),
                    text = stringResource(R.string.set_wifi_only_desc),
                    checked = wifiOnly,
                    onChange = {
                        wifiOnly = it
                        settings.wifiOnly = it
                        SyncScheduler.kick(context, replace = true)
                    },
                )
            }

            Section(stringResource(R.string.set_mic)) {
                var source by remember { mutableIntStateOf(settings.audioSource) }
                Column(Modifier.selectableGroup()) {
                    val choices = listOf(
                        Triple(MediaRecorder.AudioSource.VOICE_RECOGNITION, R.string.src_speech, R.string.src_speech_desc),
                        Triple(MediaRecorder.AudioSource.UNPROCESSED, R.string.src_unprocessed, R.string.src_unprocessed_desc),
                        Triple(MediaRecorder.AudioSource.MIC, R.string.src_default, R.string.src_default_desc),
                    )
                    choices.forEach { (value, title, text) ->
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .selectable(selected = source == value, role = Role.RadioButton) {
                                    source = value
                                    settings.audioSource = value
                                }
                                .padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(selected = source == value, onClick = null)
                            Spacer(Modifier.width(14.dp))
                            Column(Modifier.weight(1f)) {
                                Text(stringResource(title), style = MaterialTheme.typography.bodyLarge)
                                Text(
                                    stringResource(text),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
                Text(
                    stringResource(R.string.set_mic_next),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }

            Section(stringResource(R.string.set_lock)) {
                var locked by remember(version) { mutableStateOf(settings.appLock) }
                val available = remember { AppLock.available(context) }
                val activity = context.findActivity()
                val promptTitle = stringResource(R.string.lock_prompt_title)
                val promptSub = stringResource(R.string.lock_prompt_sub)
                val onText = stringResource(R.string.set_lock_on)
                val offText = stringResource(R.string.set_lock_off)
                SwitchRow(
                    title = stringResource(R.string.set_lock_title),
                    text = stringResource(if (available || locked) R.string.set_lock_desc else R.string.set_lock_unavailable),
                    checked = locked,
                    enabled = available || locked,
                    onChange = { want ->
                        // Turning it on or off both ask for the fingerprint or PIN first.
                        if (activity != null && available) {
                            AppLock.prompt(activity, promptTitle, promptSub) { ok ->
                                if (ok) {
                                    settings.appLock = want
                                    locked = want
                                    say(if (want) onText else offText)
                                }
                            }
                        } else if (!want) {
                            settings.appLock = false
                            locked = false
                        }
                    },
                )
            }

            Section(stringResource(R.string.set_keep)) {
                var staysHere by remember(version) { mutableStateOf(settings.privateStaysHere) }
                SwitchRow(
                    title = stringResource(R.string.set_private_here),
                    text = stringResource(R.string.set_private_here_desc),
                    checked = staysHere,
                    onChange = {
                        staysHere = it
                        settings.privateStaysHere = it
                    },
                )
                Spacer(Modifier.height(14.dp))
                var minimum by remember(version) { mutableIntStateOf(settings.minimumSeconds) }
                Text(stringResource(R.string.set_minimum), style = MaterialTheme.typography.bodyLarge)
                Text(
                    stringResource(R.string.set_minimum_desc),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(10.dp))
                Pills(
                    // A length saved by an earlier version, or by hand, is still shown as chosen.
                    choices = (MINIMUM_CHOICES + minimum).distinct().sorted(),
                    chosen = minimum,
                    label = { if (it == 0) stringResource(R.string.set_minimum_all) else stringResource(R.string.set_minimum_short, it) },
                    spoken = { if (it == 0) stringResource(R.string.set_minimum_all) else pluralStringResource(R.plurals.seconds, it, it) },
                    onChoose = {
                        minimum = it
                        settings.minimumSeconds = it
                    },
                )
                Text(
                    stringResource(R.string.set_mic_next),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 10.dp),
                )
            }

            Section(stringResource(R.string.set_shortcuts)) {
                val unsupported = stringResource(R.string.set_widget_unsupported)
                ActionRow(
                    title = stringResource(R.string.set_widget),
                    text = stringResource(R.string.set_widget_desc),
                    onClick = { if (!AkroaWidget.requestPin(context)) say(unsupported) },
                )
                HorizontalDivider(Modifier.padding(vertical = 6.dp), color = MaterialTheme.colorScheme.outlineVariant)
                val tileAdded = stringResource(R.string.set_tile_added)
                val tileManual = stringResource(R.string.set_tile_manual)
                val appName = stringResource(R.string.app_name)
                ActionRow(
                    title = stringResource(R.string.set_tile),
                    text = stringResource(R.string.set_tile_desc),
                    onClick = {
                        if (Build.VERSION.SDK_INT >= 33) {
                            context.getSystemService(StatusBarManager::class.java).requestAddTileService(
                                ComponentName(context, AkroaTile::class.java),
                                appName,
                                PlatformIcon.createWithResource(context, R.drawable.ic_mic),
                                context.mainExecutor,
                            ) { result ->
                                if (result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED ||
                                    result == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED
                                ) {
                                    say(tileAdded)
                                }
                            }
                        } else {
                            say(tileManual)
                        }
                    },
                )
            }

            Section(stringResource(R.string.set_about)) {
                Text(
                    stringResource(R.string.app_name) + "  ·  " + stringResource(R.string.set_version, BuildConfig.VERSION_NAME),
                    style = MaterialTheme.typography.bodyLarge,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    stringResource(R.string.set_licence),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(8.dp))
                Text(
                    stringResource(R.string.set_privacy),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                TextButton(shape = ButtonShape, onClick = { showLicences = true }, modifier = Modifier.padding(top = 4.dp).offset(x = (-12).dp).heightIn(min = 48.dp)) {
                    Text(stringResource(R.string.set_licences))
                }
            }
        }
    }

    if (scanning) {
        QrScan(
            onResult = { pair ->
                scanning = false
                address = pair.url
                token = pair.token
                addressError = null
                tokenError = null
                probe = Probe.None
                say(scannedText)
            },
            onClose = { scanning = false },
        )
    }

    if (askRemove) {
        AlertDialog(
            onDismissRequest = { askRemove = false },
            title = { Text(stringResource(R.string.set_remove_title)) },
            text = { Text(stringResource(R.string.set_remove_body)) },
            confirmButton = {
                TextButton(shape = ButtonShape, onClick = {
                    askRemove = false
                    settings.serverUrl = null
                    settings.token = null
                    SyncScheduler.stop(context)
                    address = ""
                    token = ""
                    probe = Probe.None
                    say(removedText)
                }) { Text(stringResource(R.string.set_remove), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(shape = ButtonShape, onClick = { askRemove = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }

    if (showLicences) {
        AlertDialog(
            onDismissRequest = { showLicences = false },
            title = { Text(stringResource(R.string.set_licences)) },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text(stringResource(R.string.lic_intro), style = MaterialTheme.typography.bodyMedium)
                    Spacer(Modifier.height(12.dp))
                    LIBRARIES.forEach { (name, owner) ->
                        Text(name, style = MaterialTheme.typography.bodyLarge)
                        Text(
                            owner,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(bottom = 10.dp),
                        )
                    }
                }
            },
            confirmButton = { TextButton(shape = ButtonShape, onClick = { showLicences = false }) { Text(stringResource(R.string.close)) } },
        )
    }
}

/** Names are proper nouns and stay as they are in every language. */
private val LIBRARIES = listOf(
    "Jetpack Compose, Activity, Lifecycle, Core, Fragment" to "The Android Open Source Project",
    "WorkManager, CameraX, Biometric" to "The Android Open Source Project",
    "Kotlin, kotlinx.coroutines, kotlinx.serialization" to "JetBrains",
    "OkHttp, Okio" to "Square",
    "ZXing core" to "The ZXing authors",
    "Material Icons" to "Google",
)

/** The shortest lengths on offer, in seconds. 0 keeps every recording. */
private val MINIMUM_CHOICES = listOf(0, 5, 10, 15, 30, 60)

/** One choice out of a few short ones, as a row of pills. The chosen one is filled, as the filters on the web pages are. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Pills(
    choices: List<Int>,
    chosen: Int,
    label: @Composable (Int) -> String,
    spoken: @Composable (Int) -> String,
    onChoose: (Int) -> Unit,
) {
    FlowRow(
        Modifier.selectableGroup(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        choices.forEach { value ->
            val selected = value == chosen
            val fill by animateColorAsState(
                if (selected) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.surfaceContainer,
                tween(160),
                label = "pill",
            )
            val ink by animateColorAsState(
                if (selected) MaterialTheme.colorScheme.surface else MaterialTheme.colorScheme.onSurface,
                tween(160),
                label = "pillText",
            )
            val said = spoken(value)
            Box(
                Modifier
                    .clip(ButtonShape)
                    .background(fill, ButtonShape)
                    .border(1.dp, if (selected) fill else MaterialTheme.colorScheme.outlineVariant, ButtonShape)
                    .selectable(selected = selected, role = Role.RadioButton) { onChoose(value) }
                    .heightIn(min = 48.dp)
                    .widthIn(min = 56.dp)
                    .padding(horizontal = 14.dp)
                    .semantics { contentDescription = said },
                contentAlignment = Alignment.Center,
            ) {
                Text(label(value), color = ink, style = MaterialTheme.typography.labelLarge, maxLines = 1)
            }
        }
    }
}

@Composable
private fun SwitchRow(title: String, text: String, checked: Boolean, onChange: (Boolean) -> Unit, enabled: Boolean = true) {
    Row(
        Modifier
            .fillMaxWidth()
            .toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Spacer(Modifier.width(16.dp))
        // On is teal, as the switches on the web pages are.
        val mode = LocalAkroaColors.current
        Switch(
            checked = checked,
            onCheckedChange = null,
            enabled = enabled,
            colors = SwitchDefaults.colors(
                checkedTrackColor = mode.workTint,
                checkedThumbColor = mode.onMode,
                checkedBorderColor = mode.workTint,
                uncheckedTrackColor = MaterialTheme.colorScheme.surfaceVariant,
                uncheckedThumbColor = MaterialTheme.colorScheme.onSurfaceVariant,
                uncheckedBorderColor = MaterialTheme.colorScheme.outlineVariant,
            ),
        )
    }
}

@Composable
private fun ActionRow(title: String, text: String, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = androidx.compose.material3.ripple(),
                role = Role.Button,
                onClick = onClick,
            )
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Spacer(Modifier.width(12.dp))
        Icon(
            painterResource(R.drawable.ic_chevron),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp),
        )
    }
}
