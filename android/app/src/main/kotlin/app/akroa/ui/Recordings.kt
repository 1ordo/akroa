// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.text.format.DateFormat
import android.text.format.DateUtils
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.akroa.R
import app.akroa.core.Decide
import app.akroa.core.Decision
import app.akroa.core.Delete
import app.akroa.core.EndReason
import app.akroa.core.FoundLine
import app.akroa.core.HeldWhy
import app.akroa.core.Hold
import app.akroa.core.Listing
import app.akroa.core.LocalState
import app.akroa.core.Mode
import app.akroa.core.Modes
import app.akroa.core.RecordingMeta
import app.akroa.core.RemoteRow
import app.akroa.core.ServerAddress
import app.akroa.core.ServerStatus
import app.akroa.core.Sync
import app.akroa.graph
import app.akroa.rec.AfterRecording
import app.akroa.sync.ServerList
import app.akroa.sync.SyncInfo
import app.akroa.sync.SyncScheduler
import java.time.LocalDate
import java.time.ZoneId
import java.util.Date
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Every recording, newest first: what this phone recorded, each with where it is on its way to the
 * server, and what other devices sent there. [onRead] opens one, at a line when search found it.
 */
@Composable
fun Recordings(onBack: () -> Unit, onOpenSettings: () -> Unit, onRead: (String, Int?) -> Unit) {
    val context = LocalContext.current
    val graph = context.graph
    val list by graph.recordings.collectAsStateWithLifecycle()
    val sync by graph.sync.collectAsStateWithLifecycle()
    val server by graph.server.state.collectAsStateWithLifecycle()
    val settingsVersion by graph.settings.version.collectAsStateWithLifecycle()
    val configured = remember(settingsVersion) { graph.settings.serverConfigured }
    val serverUrl = remember(settingsVersion) { graph.settings.serverUrl }
    val wifiOnly = remember(settingsVersion) { graph.settings.wifiOnly }
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    var open by rememberSaveable { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf<RecordingMeta?>(null) }
    /** The recording whose answer is on its way to the server. */
    var deciding by remember { mutableStateOf<String?>(null) }

    val deletedText = stringResource(R.string.rec_deleted)
    val retryingText = stringResource(R.string.rec_retrying)
    val nowPrivate = stringResource(R.string.mode_now_private)
    val nowWork = stringResource(R.string.mode_now_work)
    val noBrowser = stringResource(R.string.rec_no_browser)
    val sendingHeld = stringResource(R.string.held_sending)
    val answeredWork = stringResource(R.string.ask_done_work)
    val answeredPrivate = stringResource(R.string.ask_done_private)
    val answeredTranscribe = stringResource(R.string.ask_done_transcribe)
    val answerRefused = stringResource(R.string.ask_refused)
    val answerOffline = stringResource(R.string.ask_offline)
    val answerGone = stringResource(R.string.ask_gone)

    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            graph.refresh()
            // Opening the list is a good moment to ask the server how processing is going, and
            // whether a question it had was answered on the web page.
            val questions = SyncScheduler.hasQuestions(graph)
            if (questions || SyncScheduler.hasWork(graph)) SyncScheduler.kick(context, recheck = questions)
            graph.server.load()
        }
    }
    // Search waits for a pause in the typing, so a word is not asked for letter by letter.
    LaunchedEffect(server.query) {
        val words = server.query.trim()
        if (words.length >= 2) {
            delay(350)
            withContext(Dispatchers.IO) { graph.server.search(words) }
        }
    }

    /** Sends the owner's answer for a recording the server did not process, and says how it went. */
    fun decide(meta: RecordingMeta, decision: Decision) {
        if (deciding != null) return
        deciding = meta.clientId
        scope.launch {
            val outcome = withContext(Dispatchers.IO) {
                val api = graph.api()
                val result = if (api == null) Decide.Outcome.Unreachable else Decide.apply(graph.store, api, meta.clientId, decision)
                graph.refresh()
                result
            }
            deciding = null
            // "Process as Work" and "Transcribe" start work on the server: follow it.
            AfterRecording.changed(context)
            snackbar.currentSnackbarData?.dismiss()
            snackbar.showSnackbar(
                when (outcome) {
                    is Decide.Outcome.Done -> when {
                        outcome.meta == null -> answerGone
                        decision == Decision.WORK -> answeredWork
                        decision == Decision.TRANSCRIBE -> answeredTranscribe
                        else -> answeredPrivate
                    }
                    is Decide.Outcome.Refused -> answerRefused.format(outcome.message)
                    Decide.Outcome.Unreachable -> answerOffline
                },
            )
        }
    }

    /** Changes files off the main thread, then tells the screen and the queue. */
    fun change(message: String?, work: () -> Unit) {
        scope.launch {
            withContext(Dispatchers.IO) {
                work()
                graph.refresh()
            }
            AfterRecording.changed(context)
            if (message != null) {
                snackbar.currentSnackbarData?.dismiss()
                snackbar.showSnackbar(message)
            }
        }
    }

    Scaffold(
        topBar = { ScreenBar(stringResource(R.string.recordings), onBack) },
        snackbarHost = { SnackbarHost(snackbar) },
        containerColor = MaterialTheme.colorScheme.background,
    ) { inner ->
        val direction = LocalLayoutDirection.current
        val items = remember(list, server.rows) { Listing.merge(list, server.rows) }
        val today = remember(items) { LocalDate.now() }
        val days = remember(items) {
            items.groupBy { it.started?.atZoneSameInstant(ZoneId.systemDefault())?.toLocalDate() ?: UNDATED }.toList()
        }
        val searching = server.query.isNotBlank()
        LazyColumn(
            contentPadding = PaddingValues(
                start = inner.calculateStartPadding(direction) + 16.dp,
                end = inner.calculateEndPadding(direction) + 16.dp,
                top = inner.calculateTopPadding() + 4.dp,
                bottom = inner.calculateBottomPadding() + 24.dp,
            ),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            item(key = "banner") {
                SyncBanner(
                    list = list,
                    sync = sync,
                    configured = configured,
                    wifiOnly = wifiOnly,
                    onSetUp = onOpenSettings,
                    onSendNow = { SyncScheduler.kick(context, replace = true) },
                )
            }
            if (configured) {
                item(key = "search") { SearchField(server.query, server.searching, onChange = graph.server::setQuery) }
            }
            if (searching) {
                val found = server.found
                if (found != null && found.recordings.isEmpty() && found.lines.isEmpty()) {
                    item(key = "none") {
                        Text(
                            stringResource(R.string.search_none),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(start = 4.dp, top = 12.dp),
                        )
                    }
                }
                items(found?.recordings.orEmpty(), key = { "t-" + it.clientId }) { row ->
                    RemoteCard(row, onClick = { onRead(row.clientId, null) })
                }
                if (!found?.lines.isNullOrEmpty()) {
                    item(key = "said") { Label(stringResource(R.string.search_said), Modifier.padding(start = 4.dp, top = 12.dp, bottom = 2.dp)) }
                }
                items(found?.lines.orEmpty(), key = { "f-" + it.clientId + "-" + it.n }) { line ->
                    FoundCard(line, onClick = { onRead(line.clientId, line.n) })
                }
            }
            if (!searching && items.isEmpty() && !server.loading) {
                item(key = "empty") { Empty(Modifier.fillParentMaxHeight(0.7f)) }
            }
            (if (searching) emptyList() else days).forEach { (day, group) ->
                item(key = "day-$day") { DayHeader(day, today) }
                items(group, key = { it.clientId }) { item ->
                    if (item is Listing.Item.Elsewhere) {
                        RemoteCard(item.row, onClick = { onRead(item.clientId, null) })
                        return@items
                    }
                    val meta = (item as Listing.Item.Here).meta
                    RecordingCard(
                        meta = meta,
                        configured = configured,
                        expanded = open == meta.clientId,
                        canOpen = meta.onServer && serverUrl != null,
                        // What the server found in it, once it has: the phone's own record does not hold that.
                        facts = Listing.rowOf(server.rows, meta.clientId)?.let { facts(it) },
                        canRead = configured && meta.state == LocalState.CONFIRMED && meta.serverStatus in READABLE,
                        onRead = { onRead(meta.clientId, null) },
                        onToggle = { open = if (open == meta.clientId) null else meta.clientId },
                        onMode = { mode ->
                            if (mode != meta.mode) {
                                change(if (mode == Mode.WORK) nowWork else nowPrivate) {
                                    Modes.change(graph.store, meta.clientId, mode, graph.keepRules.holdPrivate)
                                }
                            }
                        },
                        onOpen = {
                            val page = ServerAddress.recordingPage(serverUrl.orEmpty(), meta.clientId)
                            try {
                                context.startActivity(Intent(Intent.ACTION_VIEW, page.toUri()))
                            } catch (_: ActivityNotFoundException) {
                                scope.launch { snackbar.showSnackbar(noBrowser) }
                            }
                        },
                        onRetry = {
                            change(retryingText) {
                                Sync.requeue(graph.store, meta.clientId)
                                graph.ops.retryFailed()
                            }
                        },
                        onDelete = { deleting = meta },
                        onSend = { change(sendingHeld) { Hold.release(graph.store, meta.clientId) } },
                        onDecide = { decide(meta, it) },
                        deciding = deciding == meta.clientId,
                    )
                }
            }
            if (!searching && configured) {
                item(key = "foot") {
                    ListFoot(server, onMore = { scope.launch { withContext(Dispatchers.IO) { graph.server.load(more = true) } } })
                }
            }
        }
    }

    deleting?.let { meta ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.rec_delete_title)) },
            text = {
                Text(stringResource(if (meta.onServer) R.string.rec_delete_body_server else R.string.rec_delete_body_local))
            },
            confirmButton = {
                TextButton(shape = ButtonShape, onClick = {
                    deleting = null
                    change(deletedText) { Delete.apply(graph.store, graph.ops, meta.clientId) }
                }) { Text(stringResource(R.string.rec_delete), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(shape = ButtonShape, onClick = { deleting = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

@Composable
private fun Empty(modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxWidth().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        IconTile(R.drawable.ic_mic, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(18.dp))
        Text(stringResource(R.string.rec_empty_title), style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        Spacer(Modifier.height(6.dp))
        Text(
            stringResource(R.string.rec_empty_body),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun DayHeader(day: LocalDate, today: LocalDate, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val text = when (day) {
        today -> stringResource(R.string.today)
        today.minusDays(1) -> stringResource(R.string.yesterday)
        else -> DateUtils.formatDateTime(
            context,
            day.atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli(),
            DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_WEEKDAY or DateUtils.FORMAT_ABBREV_MONTH,
        )
    }
    Label(text, modifier.padding(start = 4.dp, top = 12.dp, bottom = 2.dp))
}

private enum class BannerKind { NO_SERVER, SENDING, WAITING, FAILED, ALL_SENT, NONE }

/** One line above the list that says what is happening with the uploads as a whole. */
@Composable
private fun SyncBanner(
    list: List<RecordingMeta>,
    sync: SyncInfo,
    configured: Boolean,
    wifiOnly: Boolean,
    onSetUp: () -> Unit,
    onSendNow: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val waiting = list.count { it.waitsToBeSent }
    val failed = list.count { it.state == LocalState.FAILED }
    val kind = when {
        !configured -> BannerKind.NO_SERVER
        sync.running -> BannerKind.SENDING
        waiting > 0 -> BannerKind.WAITING
        failed > 0 -> BannerKind.FAILED
        // Not true while something is kept here on purpose, so say nothing then.
        list.any { it.state == LocalState.CONFIRMED } && list.none { it.held } -> BannerKind.ALL_SENT
        else -> BannerKind.NONE
    }
    val colors = LocalAkroaColors.current
    AnimatedContent(
        targetState = kind,
        // The banner comes in from just above and the list makes room for it. Opening the
        // screen shows it in place, with no motion.
        transitionSpec = {
            (fadeIn(tween(200)) + slideInVertically(tween(200, easing = Ease)) { -it / 3 })
                .togetherWith(fadeOut(tween(90)))
                .using(SizeTransform(clip = false) { _, _ -> tween(200, easing = Ease) })
        },
        label = "banner",
        modifier = modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
    ) { k ->
        if (k == BannerKind.NONE) {
            Spacer(Modifier.height(0.dp))
            return@AnimatedContent
        }
        Surface(
            shape = CardShape,
            color = MaterialTheme.colorScheme.surfaceContainer,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                when (k) {
                    BannerKind.SENDING -> CircularProgressIndicator(Modifier.size(20.dp), color = colors.wait, strokeWidth = 2.dp)
                    else -> Icon(
                        painterResource(
                            when (k) {
                                BannerKind.NO_SERVER -> R.drawable.ic_phone
                                BannerKind.FAILED -> R.drawable.ic_error
                                BannerKind.ALL_SENT -> R.drawable.ic_cloud_done
                                else -> R.drawable.ic_cloud_up
                            },
                        ),
                        contentDescription = null,
                        tint = when (k) {
                            BannerKind.FAILED -> MaterialTheme.colorScheme.error
                            BannerKind.ALL_SENT -> colors.good
                            BannerKind.WAITING -> colors.wait
                            else -> MaterialTheme.colorScheme.onSurfaceVariant
                        },
                        modifier = Modifier.size(20.dp),
                    )
                }
                Spacer(Modifier.width(12.dp))
                var action: Pair<String, () -> Unit>? = null
                Column(Modifier.weight(1f)) {
                    when (k) {
                        BannerKind.NO_SERVER -> {
                            Text(stringResource(R.string.sync_no_server), style = MaterialTheme.typography.bodyMedium)
                            action = stringResource(R.string.sync_set_up) to onSetUp
                        }
                        BannerKind.SENDING -> Text(stringResource(R.string.sync_sending), style = MaterialTheme.typography.bodyMedium)
                        BannerKind.WAITING -> {
                            val onWifiHold = wifiOnly && isMetered(context)
                            Text(
                                pluralStringResource(R.plurals.waiting_count, waiting, waiting),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            Text(
                                stringResource(
                                    when {
                                        onWifiHold -> R.string.sync_reason_wifi
                                        sync.unreachable -> R.string.sync_reason_unreachable
                                        else -> R.string.sync_reason_soon
                                    },
                                ),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            if (!onWifiHold) action = stringResource(R.string.sync_now) to onSendNow
                        }
                        BannerKind.FAILED -> Text(
                            pluralStringResource(R.plurals.failed_count, failed, failed),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.error,
                        )
                        else -> Text(stringResource(R.string.sync_all_sent), style = MaterialTheme.typography.bodyMedium)
                    }
                }
                action?.let { (label, run) ->
                    TextButton(shape = ButtonShape, onClick = run, modifier = Modifier.heightIn(min = 48.dp)) { Text(label) }
                }
            }
        }
    }
}

private fun isMetered(context: Context): Boolean {
    val cm = context.getSystemService(ConnectivityManager::class.java) ?: return false
    return cm.activeNetwork == null || cm.isActiveNetworkMetered
}

private data class StateLook(val icon: Int, val text: String, val color: Color)

@Composable
private fun stateLook(meta: RecordingMeta, configured: Boolean): StateLook {
    val colors = LocalAkroaColors.current
    val quiet = MaterialTheme.colorScheme.onSurfaceVariant
    val error = MaterialTheme.colorScheme.error
    return when {
        meta.state == LocalState.RECORDING -> StateLook(R.drawable.ic_mic, stringResource(R.string.st_recording), colors.record)
        meta.state == LocalState.FAILED ->
            StateLook(R.drawable.ic_error, stringResource(R.string.st_failed, meta.error?.message.orEmpty()), error)
        meta.held -> StateLook(R.drawable.ic_phone, stringResource(R.string.st_held), quiet)
        meta.state == LocalState.CONFIRMED -> when (meta.serverStatus) {
            ServerStatus.WAITING -> StateLook(R.drawable.ic_error, stringResource(R.string.st_needs_you), colors.wait)
            ServerStatus.UNPROCESSED -> StateLook(R.drawable.ic_lock, stringResource(R.string.st_unprocessed), quiet)
            "done" -> StateLook(R.drawable.ic_cloud_done, stringResource(R.string.st_done), colors.good)
            "failed" -> StateLook(R.drawable.ic_error, stringResource(R.string.st_server_failed), error)
            "processing" -> StateLook(R.drawable.ic_cloud_done, stringResource(R.string.st_processing), colors.wait)
            else -> StateLook(R.drawable.ic_cloud_done, stringResource(R.string.st_sent), colors.good)
        }
        !configured -> StateLook(R.drawable.ic_phone, stringResource(R.string.st_on_phone), quiet)
        meta.state == LocalState.REGISTERED -> StateLook(R.drawable.ic_cloud_up, stringResource(R.string.st_sending), colors.wait)
        else -> StateLook(R.drawable.ic_cloud_up, stringResource(R.string.st_waiting), quiet)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RecordingCard(
    meta: RecordingMeta,
    configured: Boolean,
    expanded: Boolean,
    canOpen: Boolean,
    facts: String?,
    canRead: Boolean,
    onRead: () -> Unit,
    onToggle: () -> Unit,
    onMode: (Mode) -> Unit,
    onOpen: () -> Unit,
    onRetry: () -> Unit,
    onDelete: () -> Unit,
    onSend: () -> Unit,
    onDecide: (Decision) -> Unit,
    deciding: Boolean,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val look = stateLook(meta, configured)
    val asked = meta.state == LocalState.CONFIRMED && meta.serverStatus == ServerStatus.WAITING
    val unprocessed = meta.state == LocalState.CONFIRMED && meta.serverStatus == ServerStatus.UNPROCESSED
    val time = remember(meta.startedAt) { DateFormat.getTimeFormat(context).format(Date(meta.started.toInstant().toEpochMilli())) }
    val length = DateUtils.formatElapsedTime(meta.track.durationMs / 1000)
    val busy = meta.state == LocalState.RECORDING
    // The chevron points to the end of the line when closed and down when open, in both directions of writing.
    val quarter = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -90f else 90f
    val turn by animateFloatAsState(if (expanded) quarter else 0f, tween(180, easing = Ease), label = "chevron")

    Surface(
        shape = CardShape,
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(
            Modifier
                .clip(CardShape)
                // A recording the server has finished opens on a tap. Its actions are behind the chevron.
                .clickable(
                    enabled = !busy,
                    onClickLabel = stringResource(
                        if (canRead) R.string.rec_read else if (expanded) R.string.rec_details_hide else R.string.rec_details_show,
                    ),
                    onClick = if (canRead) onRead else onToggle,
                )
                .padding(16.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        meta.title ?: time,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        listOfNotNull(time.takeIf { meta.title != null }, length, facts).joinToString("  ·  "),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.width(10.dp))
                ModeTag(meta.mode)
                if (!busy) {
                    if (canRead) {
                        IconButton(onClick = onToggle) {
                            Icon(
                                painterResource(R.drawable.ic_chevron),
                                contentDescription = stringResource(if (expanded) R.string.rec_details_hide else R.string.rec_details_show),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp).rotate(turn),
                            )
                        }
                    } else {
                        Spacer(Modifier.width(6.dp))
                        Icon(
                            painterResource(R.drawable.ic_chevron),
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(20.dp).rotate(turn),
                        )
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(painterResource(look.icon), contentDescription = null, tint = look.color, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(8.dp))
                Text(look.text, style = MaterialTheme.typography.bodyMedium, color = look.color)
            }
            val notes = buildList {
                when (meta.endedReason) {
                    EndReason.CALL -> add(stringResource(R.string.reason_call))
                    EndReason.MIC_TAKEN -> add(stringResource(R.string.reason_mic_taken))
                    EndReason.MIC_SILENT -> add(stringResource(R.string.reason_mic_silent))
                    else -> Unit
                }
                if (meta.recovered) add(stringResource(R.string.rec_recovered))
                if (meta.previousClientId != null) add(stringResource(R.string.rec_continues))
                if (meta.held) add(stringResource(if (meta.heldWhy == HeldWhy.PRIVATE) R.string.held_private else R.string.held_other))
                if (unprocessed) add(stringResource(R.string.unprocessed_note))
            }
            notes.forEach {
                Text(
                    it,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(start = 24.dp, top = 2.dp),
                )
            }
            // A question is shown with its answers, not behind a tap.
            if (asked) {
                Spacer(Modifier.height(12.dp))
                Question(personal = meta.serverReason == "personal", busy = deciding, onDecide = onDecide, onDelete = onDelete)
            }
            AnimatedVisibility(
                visible = expanded && !busy,
                // A card opening, kept short.
                enter = expandVertically(tween(200, easing = Ease)) + fadeIn(tween(160, delayMillis = 40)),
                exit = shrinkVertically(tween(160, easing = Ease)) + fadeOut(tween(80)),
            ) {
                Column {
                    Spacer(Modifier.height(14.dp))
                    ModeSwitch(meta.mode, onChange = onMode)
                    Spacer(Modifier.height(10.dp))
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (meta.held && configured) CardAction(R.drawable.ic_cloud_up, stringResource(R.string.held_send), onSend)
                        if (unprocessed) {
                            CardAction(R.drawable.ic_eye, stringResource(R.string.ask_transcribe), { onDecide(Decision.TRANSCRIBE) }, enabled = !deciding)
                        }
                        if (canOpen) CardAction(R.drawable.ic_open, stringResource(R.string.rec_open), onOpen)
                        if (meta.state == LocalState.FAILED) CardAction(R.drawable.ic_retry, stringResource(R.string.rec_retry), onRetry)
                        // The question above has its own Delete.
                        if (!asked) CardAction(R.drawable.ic_delete, stringResource(R.string.rec_delete), onDelete, danger = true)
                    }
                }
            }
        }
    }
}

/**
 * The server heard the opening of a Work recording, kept nothing from it, and did not process
 * the recording. The owner says what it is.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Question(personal: Boolean, busy: Boolean, onDecide: (Decision) -> Unit, onDelete: () -> Unit) {
    val colors = LocalAkroaColors.current
    Surface(
        shape = ButtonShape,
        color = colors.waitContainer,
        modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Column(Modifier.padding(14.dp)) {
            Text(
                stringResource(if (personal) R.string.ask_personal else R.string.ask_unsure),
                style = MaterialTheme.typography.titleSmall,
            )
            Text(
                stringResource(R.string.ask_body),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 2.dp),
            )
            Spacer(Modifier.height(10.dp))
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    shape = ButtonShape,
                    enabled = !busy,
                    onClick = { onDecide(Decision.WORK) },
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text(stringResource(R.string.ask_work)) }
                OutlinedButton(
                    shape = ButtonShape,
                    enabled = !busy,
                    onClick = { onDecide(Decision.PRIVATE) },
                    contentPadding = PaddingValues(horizontal = 14.dp),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text(stringResource(R.string.ask_private), color = MaterialTheme.colorScheme.onSurface) }
                TextButton(
                    shape = ButtonShape,
                    enabled = !busy,
                    onClick = onDelete,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) { Text(stringResource(R.string.rec_delete), color = MaterialTheme.colorScheme.error) }
                if (busy) {
                    CircularProgressIndicator(
                        Modifier.padding(start = 4.dp).size(20.dp).align(Alignment.CenterVertically),
                        color = colors.wait,
                        strokeWidth = 2.dp,
                    )
                }
            }
        }
    }
}

@Composable
private fun CardAction(icon: Int, label: String, onClick: () -> Unit, danger: Boolean = false, enabled: Boolean = true) {
    val tint = if (danger) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
    OutlinedButton(
        shape = ButtonShape,
        enabled = enabled,
        onClick = onClick,
        contentPadding = PaddingValues(horizontal = 14.dp),
        modifier = Modifier.heightIn(min = 48.dp),
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(label, color = tint)
    }
}

/** Where a row sorts whose time the server sent in a form that cannot be read. */
private val UNDATED: LocalDate = LocalDate.of(1970, 1, 1)

/** The states in which the server has something to read, or will have shortly. */
private val READABLE = setOf("done", "failed", "processing", "queued")

/** How many voices and points the server found, in the reader's language. Empty parts are left out. */
@Composable
private fun facts(row: RemoteRow): String? = listOfNotNull(
    row.speakers.takeIf { it > 0 }?.let { pluralStringResource(R.plurals.n_voices, it, it) },
    row.points.takeIf { it > 0 }?.let { pluralStringResource(R.plurals.n_points, it, it) },
).joinToString("  ·  ").ifEmpty { null }

@Composable
private fun SearchField(query: String, busy: Boolean, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = query,
        onValueChange = onChange,
        singleLine = true,
        shape = CardShape,
        placeholder = { Text(stringResource(R.string.search_prompt)) },
        leadingIcon = {
            Icon(painterResource(R.drawable.ic_search), contentDescription = null, modifier = Modifier.size(20.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        },
        trailingIcon = {
            when {
                busy -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                query.isNotEmpty() -> IconButton(onClick = { onChange("") }) {
                    Icon(painterResource(R.drawable.ic_close), contentDescription = stringResource(R.string.close), modifier = Modifier.size(18.dp))
                }
            }
        },
        modifier = Modifier.fillMaxWidth(),
    )
}

/** A recording another device sent. The server's row is all the phone knows of it, and a tap reads it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RemoteCard(row: RemoteRow, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val colors = LocalAkroaColors.current
    val quiet = MaterialTheme.colorScheme.onSurfaceVariant
    val time = remember(row.startedAt) {
        row.started?.let { DateFormat.getTimeFormat(context).format(Date(it.toInstant().toEpochMilli())) }.orEmpty()
    }
    val look = when (row.status) {
        "done" -> null
        ServerStatus.WAITING -> StateLook(R.drawable.ic_error, stringResource(R.string.st_needs_you), colors.wait)
        ServerStatus.UNPROCESSED -> StateLook(R.drawable.ic_lock, stringResource(R.string.st_unprocessed), quiet)
        "failed" -> StateLook(R.drawable.ic_error, stringResource(R.string.st_server_failed), MaterialTheme.colorScheme.error)
        else -> StateLook(R.drawable.ic_cloud_done, stringResource(R.string.st_processing), colors.wait)
    }
    Surface(
        shape = CardShape,
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(Modifier.clip(CardShape).clickable(onClickLabel = stringResource(R.string.rec_read), onClick = onClick).padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        row.title ?: time.ifEmpty { stringResource(R.string.untitled) },
                        style = MaterialTheme.typography.titleMedium.copy(textDirection = TextDirection.Content),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        listOfNotNull(
                            time.takeIf { row.title != null && it.isNotEmpty() },
                            DateUtils.formatElapsedTime(row.lengthMs / 1000),
                            facts(row),
                        ).joinToString("  ·  "),
                        style = MaterialTheme.typography.bodyMedium,
                        color = quiet,
                    )
                }
                Spacer(Modifier.width(10.dp))
                row.mode?.let { ModeTag(it) }
            }
            if (look != null) {
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(painterResource(look.icon), contentDescription = null, tint = look.color, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(look.text, style = MaterialTheme.typography.bodyMedium, color = look.color)
                }
            }
            if (row.companies.isNotEmpty()) {
                Spacer(Modifier.height(10.dp))
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    row.companies.forEach { Tag(it.name, color = colors.workTint, container = colors.workContainer) }
                }
            }
        }
    }
}

/** A line that search found, with the recording it is in. A tap opens the recording at that line. */
@Composable
private fun FoundCard(line: FoundLine, onClick: () -> Unit) {
    val quiet = MaterialTheme.colorScheme.onSurfaceVariant
    Surface(
        shape = CardShape,
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.clip(CardShape).clickable(onClickLabel = stringResource(R.string.rec_read), onClick = onClick).padding(14.dp)) {
            Text(line.text, style = MaterialTheme.typography.bodyLarge.copy(textDirection = sideOf(line.text)), modifier = Modifier.fillMaxWidth())
            Spacer(Modifier.height(6.dp))
            Text(
                listOfNotNull(line.speaker.ifEmpty { null }, DateUtils.formatElapsedTime(line.startMs / 1000), line.title).joinToString("  ·  "),
                style = MaterialTheme.typography.bodySmall,
                color = quiet,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** Under the list: the way to older recordings, how many the server holds, and a word when it did not answer. */
@Composable
private fun ListFoot(server: ServerList.State, onMore: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        if (server.next != null) {
            OutlinedButton(shape = ButtonShape, enabled = !server.loading, onClick = onMore, modifier = Modifier.heightIn(min = 48.dp)) {
                Text(stringResource(R.string.list_more))
            }
            Spacer(Modifier.height(8.dp))
        }
        val note = when {
            server.failed -> stringResource(R.string.list_failed)
            server.total > 0 -> stringResource(R.string.list_count, server.total)
            else -> null
        }
        if (note != null) {
            Text(note, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        }
    }
}
