// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.akroa.R
import app.akroa.data.Battery

/**
 * First launch. One question per page, each with a sentence on why:
 * the microphone, then notifications, then a look at the battery settings.
 */
@Composable
fun Onboarding(onDone: () -> Unit) {
    val context = LocalContext.current
    val needsNotif = Build.VERSION.SDK_INT >= 33
    val steps = remember { listOfNotNull("welcome", "mic", "notif".takeIf { needsNotif }, "battery") }
    var index by rememberSaveable { mutableIntStateOf(0) }
    val next: () -> Unit = { if (index < steps.lastIndex) index++ else onDone() }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        AnimatedContent(
            targetState = index,
            transitionSpec = { fade() },
            label = "onboarding",
        ) { i ->
            when (steps[i]) {
                "welcome" -> Page(
                    icon = null,
                    title = stringResource(R.string.onb_welcome_title),
                    body = stringResource(R.string.onb_welcome_body),
                    step = null,
                    primary = stringResource(R.string.onb_continue),
                    onPrimary = next,
                )

                "mic" -> {
                    var granted by remember { mutableStateOf(has(context, Manifest.permission.RECORD_AUDIO)) }
                    var refused by rememberSaveable { mutableStateOf(false) }
                    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
                        granted = ok
                        if (ok) next() else refused = true
                    }
                    LifecycleResumeEffect(Unit) {
                        granted = has(context, Manifest.permission.RECORD_AUDIO)
                        onPauseOrDispose { }
                    }
                    Page(
                        icon = R.drawable.ic_mic,
                        title = stringResource(R.string.onb_mic_title),
                        body = stringResource(R.string.onb_mic_body),
                        step = i to steps.lastIndex,
                        note = when {
                            granted -> stringResource(R.string.onb_mic_granted)
                            refused -> stringResource(R.string.onb_mic_denied)
                            else -> null
                        },
                        noteGood = granted,
                        primary = stringResource(
                            when {
                                granted -> R.string.onb_continue
                                refused -> R.string.open_settings
                                else -> R.string.onb_mic_allow
                            },
                        ),
                        onPrimary = {
                            when {
                                granted -> next()
                                refused -> context.startActivity(Battery.appSettings(context))
                                else -> ask.launch(Manifest.permission.RECORD_AUDIO)
                            }
                        },
                        secondary = stringResource(R.string.not_now).takeIf { !granted },
                        onSecondary = next,
                    )
                }

                // This step is only in the list on Android 13 and later, where the permission exists.
                "notif" -> @SuppressLint("InlinedApi") {
                    var granted by remember { mutableStateOf(has(context, Manifest.permission.POST_NOTIFICATIONS)) }
                    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
                        granted = ok
                        next()
                    }
                    Page(
                        icon = R.drawable.ic_bell,
                        title = stringResource(R.string.onb_notif_title),
                        body = stringResource(R.string.onb_notif_body),
                        step = i to steps.lastIndex,
                        note = stringResource(R.string.onb_notif_granted).takeIf { granted },
                        noteGood = true,
                        primary = stringResource(if (granted) R.string.onb_continue else R.string.onb_notif_allow),
                        onPrimary = { if (granted) next() else ask.launch(Manifest.permission.POST_NOTIFICATIONS) },
                        secondary = stringResource(R.string.not_now).takeIf { !granted },
                        onSecondary = next,
                    )
                }

                else -> BatteryPage(step = i to steps.lastIndex, onDone = onDone)
            }
        }
    }
}

@Composable
private fun BatteryPage(step: Pair<Int, Int>, onDone: () -> Unit) {
    val context = LocalContext.current
    var state by remember { mutableStateOf(Battery.check(context)) }
    LifecycleResumeEffect(Unit) {
        state = Battery.check(context)
        onPauseOrDispose { }
    }
    val app = stringResource(R.string.app_name)
    val fine = state.verdict == Battery.Verdict.FINE
    Page(
        icon = R.drawable.ic_battery,
        title = stringResource(R.string.onb_battery_title),
        body = stringResource(
            when (state.verdict) {
                Battery.Verdict.FINE -> R.string.onb_battery_ok
                Battery.Verdict.MAY_STOP -> R.string.onb_battery_optimized
                Battery.Verdict.RESTRICTED -> R.string.onb_battery_restricted
            },
        ),
        step = step,
        callout = if (fine) null else stringResource(R.string.onb_battery_maker, state.maker) to stringResource(state.advice, app),
        note = stringResource(R.string.onb_battery_saver_on).takeIf { state.saverOn },
        noteGood = false,
        primary = stringResource(if (fine) R.string.onb_done else R.string.onb_battery_open),
        onPrimary = { if (fine) onDone() else context.startActivity(Battery.appSettings(context)) },
        secondary = stringResource(R.string.onb_done).takeIf { !fine },
        onSecondary = onDone,
    )
}

@Composable
private fun Page(
    // What the page asks for, as a picture. The first page shows the mark and the name instead.
    icon: Int?,
    title: String,
    body: String,
    step: Pair<Int, Int>?,
    primary: String,
    onPrimary: () -> Unit,
    note: String? = null,
    noteGood: Boolean = false,
    callout: Pair<String, String>? = null,
    secondary: String? = null,
    onSecondary: () -> Unit = {},
) {
    Column(
        Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .padding(horizontal = 28.dp, vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (step != null) {
            Tag(
                stringResource(R.string.onb_step, step.first, step.second),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                container = MaterialTheme.colorScheme.surfaceVariant,
            )
        } else {
            // Holds the place, so the words sit at the same height on every page.
            Spacer(Modifier.height(22.dp))
        }
        // The words sit in the middle of the screen and scroll when large text needs the room.
        // The buttons stay at the bottom, where a thumb already is.
        Column(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Spacer(Modifier.height(16.dp))
            if (icon != null) {
                IconTile(icon)
            } else {
                IconTile(R.drawable.ic_mark, tint = LocalAkroaColors.current.record)
                Spacer(Modifier.height(14.dp))
                Text(stringResource(R.string.app_name), style = MaterialTheme.typography.titleMedium)
            }
            Spacer(Modifier.height(24.dp))
            Text(
                title,
                style = MaterialTheme.typography.headlineMedium,
                textAlign = TextAlign.Center,
                modifier = Modifier.semantics { heading() },
            )
            Spacer(Modifier.height(16.dp))
            Text(
                body,
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            if (callout != null) {
                Spacer(Modifier.height(20.dp))
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(CardShape)
                        .border(1.dp, MaterialTheme.colorScheme.outlineVariant, CardShape)
                        .background(MaterialTheme.colorScheme.surfaceContainer)
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Label(callout.first)
                    Text(callout.second, style = MaterialTheme.typography.bodyLarge)
                }
            }
            if (note != null) {
                Spacer(Modifier.height(16.dp))
                val tint = if (noteGood) LocalAkroaColors.current.good else MaterialTheme.colorScheme.error
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        painterResource(if (noteGood) R.drawable.ic_check else R.drawable.ic_error),
                        contentDescription = null,
                        tint = tint,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(note, style = MaterialTheme.typography.bodyMedium, color = tint)
                }
            }
            Spacer(Modifier.height(16.dp))
        }
        Button(shape = ButtonShape, onClick = onPrimary, modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp)) {
            Text(primary, style = MaterialTheme.typography.titleMedium)
        }
        if (secondary != null) {
            Spacer(Modifier.height(4.dp))
            TextButton(shape = ButtonShape, onClick = onSecondary, modifier = Modifier.heightIn(min = 48.dp)) { Text(secondary) }
        }
    }
}

fun has(context: android.content.Context, permission: String): Boolean =
    ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
