// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import android.Manifest
import android.os.SystemClock
import android.text.format.DateUtils
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.akroa.R
import app.akroa.core.EndReason
import app.akroa.core.Mode
import app.akroa.data.Battery
import app.akroa.graph
import app.akroa.rec.Notice
import app.akroa.rec.RecState
import app.akroa.rec.RecorderBus
import app.akroa.rec.RecorderService
import kotlinx.coroutines.delay

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Home(onOpenRecordings: () -> Unit, onOpenSettings: () -> Unit) {
    val context = LocalContext.current
    val graph = context.graph
    val state by RecorderBus.state.collectAsStateWithLifecycle()
    val notice by RecorderBus.notice.collectAsStateWithLifecycle()
    val recovered by graph.recoveredAtLaunch.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    var askForget by rememberSaveable { mutableStateOf(false) }
    var idleMode by remember { mutableStateOf(graph.modeChoice.next) }

    val active = state as? RecState.Active
    val mode = active?.mode ?: idleMode
    LaunchedEffect(active == null) { if (active == null) idleMode = graph.modeChoice.next }

    val micDenied = stringResource(R.string.onb_mic_denied)
    val openSettings = stringResource(R.string.open_settings)
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) RecorderService.start(context)
    }
    var showMicDenied by remember { mutableStateOf(false) }

    val toggle: () -> Unit = {
        when {
            active != null -> RecorderService.stop(context)
            has(context, Manifest.permission.RECORD_AUDIO) -> RecorderService.start(context)
            else -> {
                showMicDenied = true
                askMic.launch(Manifest.permission.RECORD_AUDIO)
            }
        }
    }

    LaunchedEffect(showMicDenied) {
        if (!showMicDenied) return@LaunchedEffect
        delay(600) // let the system dialog appear first; if it does not, the permission is blocked
        if (!has(context, Manifest.permission.RECORD_AUDIO)) {
            val r = snackbar.showSnackbar(micDenied, openSettings, duration = SnackbarDuration.Long)
            if (r == SnackbarResult.ActionPerformed) context.startActivity(Battery.appSettings(context))
        }
        showMicDenied = false
    }

    val noticeText = notice?.let { noticeText(it) }
    val recoveredText = if (recovered > 0) {
        pluralStringResource(R.plurals.recovered, recovered, recovered) + ". " + stringResource(R.string.recovered_text)
    } else {
        null
    }
    // Each message is cleared only after it has been shown in full. Clearing it first would change
    // this effect's own key, restart the effect and take the message off the screen at once.
    LaunchedEffect(notice, recovered) {
        val shown = notice
        if (shown != null && noticeText != null) {
            snackbar.showSnackbar(noticeText, duration = SnackbarDuration.Long)
            RecorderBus.notice.compareAndSet(shown, null)
        } else if (recoveredText != null) {
            snackbar.showSnackbar(recoveredText, duration = SnackbarDuration.Long)
            graph.recoveredAtLaunch.value = 0
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Mark(Modifier.size(22.dp))
                        Spacer(Modifier.width(10.dp))
                        Text(stringResource(R.string.app_name))
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
                actions = {
                    IconButton(onClick = onOpenRecordings) {
                        Icon(painterResource(R.drawable.ic_list), contentDescription = stringResource(R.string.recordings))
                    }
                    IconButton(onClick = onOpenSettings) {
                        Icon(painterResource(R.drawable.ic_settings), contentDescription = stringResource(R.string.settings))
                    }
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
        containerColor = MaterialTheme.colorScheme.background,
    ) { inner ->
        BoxWithConstraints(Modifier.fillMaxSize().padding(inner)) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .heightIn(min = maxHeight)
                    .padding(horizontal = 24.dp, vertical = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.SpaceEvenly,
            ) {
                StatusBlock(active)

                val stateText = when {
                    active == null -> stringResource(R.string.state_ready)
                    active.waiting -> stringResource(R.string.state_waiting)
                    else -> stringResource(R.string.state_recording)
                }
                RecordButton(
                    active = active != null,
                    waiting = active?.waiting == true,
                    stateText = stateText,
                    onClick = toggle,
                    modifier = Modifier.padding(vertical = 8.dp),
                )

                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    ModeSwitch(mode, onChange = { chosen ->
                        RecorderService.setMode(context, chosen)
                        idleMode = chosen
                    })
                    Spacer(Modifier.height(10.dp))
                    AnimatedContent(mode, transitionSpec = { fade() }, label = "modeHint") { m ->
                        Text(
                            stringResource(if (m == Mode.WORK) R.string.mode_work_hint else R.string.mode_private_hint),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                    AnimatedVisibility(
                        visible = active != null,
                        // Comes in when a recording starts and leaves when it ends.
                        enter = fadeIn(tween(160)) + expandVertically(tween(200, easing = Ease)),
                        exit = fadeOut(tween(100)) + shrinkVertically(tween(160, easing = Ease)),
                    ) {
                        OutlinedButton(
                            shape = ButtonShape,
                            onClick = { askForget = true },
                            modifier = Modifier.padding(top = 20.dp).heightIn(min = 48.dp),
                        ) {
                            Icon(painterResource(R.drawable.ic_forget), contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(stringResource(R.string.forget_10))
                        }
                    }
                }
            }
        }
    }

    if (askForget) {
        AlertDialog(
            onDismissRequest = { askForget = false },
            title = { Text(stringResource(R.string.forget_confirm_title)) },
            text = { Text(stringResource(R.string.forget_confirm_body)) },
            confirmButton = {
                TextButton(shape = ButtonShape, onClick = {
                    askForget = false
                    RecorderService.forget(context)
                }) { Text(stringResource(R.string.forget_yes), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(shape = ButtonShape, onClick = { askForget = false }) { Text(stringResource(R.string.forget_keep)) } },
        )
    }
}

/** The line above the button: what is happening, and for how long. */
@Composable
private fun StatusBlock(active: RecState.Active?) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        val label = when {
            active == null -> R.string.state_ready
            active.starting -> R.string.state_starting
            active.waiting -> R.string.state_waiting
            else -> R.string.state_recording
        }
        AnimatedContent(
            targetState = label,
            transitionSpec = { fade() },
            label = "status",
        ) { res ->
            val colors = LocalAkroaColors.current
            Row(
                verticalAlignment = Alignment.CenterVertically,
                // Announced when it changes, without TalkBack reading the timer every second.
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            ) {
                Text(
                    stringResource(res),
                    style = MaterialTheme.typography.titleLarge,
                    color = if (res == R.string.state_recording) colors.record else MaterialTheme.colorScheme.onSurface,
                )
            }
        }
        Spacer(Modifier.height(4.dp))
        if (active != null) {
            var now by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
            LaunchedEffect(active.startedElapsed) {
                while (true) {
                    now = SystemClock.elapsedRealtime()
                    delay(1000 - (now - active.startedElapsed).mod(1000L))
                }
            }
            val elapsed = DateUtils.formatElapsedTime(((now - active.startedElapsed) / 1000).coerceAtLeast(0))
            val spoken = stringResource(R.string.timer_cd, elapsed)
            Text(
                elapsed,
                style = MaterialTheme.typography.displayLarge,
                modifier = Modifier.clearAndSetSemantics { contentDescription = spoken },
            )
            if (active.waiting) {
                Text(
                    stringResource(R.string.state_waiting_hint),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
            }
        } else {
            Text(
                stringResource(R.string.state_ready_hint),
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
private fun noticeText(notice: Notice): String = when (notice) {
    is Notice.Forgot -> stringResource(if (notice.removedMs > 0) R.string.forget_done else R.string.forget_nothing)
    is Notice.Stopped -> stoppedTitle(notice.reason) + ". " + stoppedText(notice.reason)
    is Notice.Dropped -> {
        val short = pluralStringResource(R.plurals.dropped_short, notice.seconds, notice.seconds, notice.minimum)
        if (notice.reason != null) stoppedTitle(notice.reason) + ". " + short else short
    }
}

@Composable
private fun stoppedTitle(reason: EndReason): String = stringResource(
    when (reason) {
        EndReason.CALL -> R.string.stopped_call_title
        EndReason.MIC_TAKEN -> R.string.stopped_mic_taken_title
        EndReason.MIC_SILENT -> R.string.stopped_mic_silent_title
        else -> R.string.stopped_error_title
    },
)

@Composable
private fun stoppedText(reason: EndReason): String = stringResource(
    when (reason) {
        EndReason.CALL -> R.string.stopped_call_text
        EndReason.MIC_TAKEN -> R.string.stopped_mic_taken_text
        EndReason.MIC_SILENT -> R.string.stopped_mic_silent_text
        else -> R.string.stopped_error_text
    },
)
