// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.text.format.DateUtils
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Switch
import app.akroa.data.NotesExport
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.akroa.R
import app.akroa.core.Notes
import app.akroa.core.ApiResult
import app.akroa.core.CompanyRef
import app.akroa.core.CutPart
import app.akroa.core.Delete
import app.akroa.core.Mode
import app.akroa.core.Modes
import app.akroa.core.Person
import app.akroa.core.AkroaApi
import app.akroa.core.Result
import app.akroa.core.ResultLine
import app.akroa.core.ServerAddress
import app.akroa.core.Turns
import app.akroa.core.Voice
import app.akroa.core.VoiceChange
import app.akroa.graph
import app.akroa.rec.AfterRecording
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val WORKING = setOf("queued", "processing")

/** A voice the owner is about to say something about, and what kind of thing. */
private sealed interface VoiceAsk {
    val voice: Voice

    data class Rename(override val voice: Voice) : VoiceAsk
    data class Who(override val voice: Voice) : VoiceAsk
    data class Remember(override val voice: Voice) : VoiceAsk
}

/**
 * One recording as the server made it: the points, who spoke, and the transcript. From here a
 * part is cut out or put back, a voice is named, and a part of the work is run again. It reads
 * the server each time. Nothing of a recording made elsewhere is kept on the phone.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RecordingPage(id: String, line: Int?, onBack: () -> Unit) {
    val context = LocalContext.current
    val graph = context.graph
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val clipboard = LocalClipboardManager.current
    val mine by graph.recordings.collectAsStateWithLifecycle()
    val here = mine.firstOrNull { it.clientId == id }
    val row = remember(id) { graph.server.row(id) }

    var result by remember { mutableStateOf<Result?>(null) }
    var failed by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var companies by remember { mutableStateOf(emptyList<CompanyRef>()) }
    var people by remember { mutableStateOf(emptyList<Person>()) }
    var cutFrom by remember { mutableStateOf<ResultLine?>(null) }
    var menu by remember { mutableStateOf(false) }
    var asking by remember { mutableStateOf<VoiceAsk?>(null) }
    var hearAgain by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }
    var withTranscript by remember { mutableStateOf(false) }

    val offline = stringResource(R.string.ask_offline)
    val refused = stringResource(R.string.server_refused)
    val cutDone = stringResource(R.string.cut_done)
    val backDone = stringResource(R.string.cut_back_done)
    val voiceDone = stringResource(R.string.voice_done)
    val companyDone = stringResource(R.string.company_done)
    val started = stringResource(R.string.again_started)
    val copied = stringResource(R.string.copied)
    val noBrowser = stringResource(R.string.rec_no_browser)
    val deleted = stringResource(R.string.rec_deleted)
    val nowPrivate = stringResource(R.string.mode_now_private)
    val nowWork = stringResource(R.string.mode_now_work)
    val pdfFailed = stringResource(R.string.export_pdf_failed)

    fun say(text: String) {
        scope.launch {
            snackbar.currentSnackbarData?.dismiss()
            snackbar.showSnackbar(text)
        }
    }

    /** What the list shows for this recording follows what was just read. */
    fun took(r: Result) {
        result = r
        failed = false
        graph.server.row(id)?.let {
            graph.server.put(it.copy(status = r.status, title = r.title, mode = r.mode ?: it.mode, points = r.points.size, speakers = r.speakers.size, companies = r.companies))
        }
    }

    suspend fun load() {
        when (val answer = withContext(Dispatchers.IO) { graph.api()?.result(id) }) {
            is ApiResult.Ok -> took(answer.value)
            else -> failed = result == null
        }
    }

    /** One change on the server. Its answer is the recording as it stands now. */
    fun change(done: String, call: (AkroaApi) -> ApiResult<Result>) {
        if (busy) return
        busy = true
        scope.launch {
            val answer = withContext(Dispatchers.IO) { graph.api()?.let(call) }
            busy = false
            when (answer) {
                is ApiResult.Ok -> {
                    took(answer.value)
                    say(done)
                }
                is ApiResult.Refused -> say(refused.format(answer.message))
                else -> say(offline)
            }
        }
    }

    fun again(what: String, language: String? = null) {
        if (busy) return
        busy = true
        scope.launch {
            val answer = withContext(Dispatchers.IO) { graph.api()?.again(id, what, language) }
            busy = false
            when (answer) {
                is ApiResult.Ok -> {
                    say(started)
                    load()
                }
                is ApiResult.Refused -> say(refused.format(answer.message))
                else -> say(offline)
            }
        }
    }

    fun setMode(mode: Mode) {
        if (busy || mode == (result?.mode ?: here?.mode ?: row?.mode)) return
        busy = true
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                if (here != null) {
                    // A recording made here keeps the phone's own record as the truth. The queue tells the server.
                    Modes.change(graph.store, id, mode, graph.keepRules.holdPrivate)
                    graph.refresh()
                    true
                } else {
                    graph.api()?.patchMode(id, mode) is ApiResult.Ok
                }
            }
            busy = false
            if (here != null) AfterRecording.changed(context)
            if (ok) {
                result = result?.copy(mode = mode)
                graph.server.row(id)?.let { graph.server.put(it.copy(mode = mode)) }
                say(if (mode == Mode.WORK) nowWork else nowPrivate)
                load()
            } else {
                say(offline)
            }
        }
    }

    LaunchedEffect(id) {
        load()
        withContext(Dispatchers.IO) {
            val api = graph.api() ?: return@withContext
            (api.companies() as? ApiResult.Ok)?.let { companies = it.value.companies }
            (api.people() as? ApiResult.Ok)?.let { people = it.value.people }
        }
    }
    // While the server works on it, ask now and then. A finished recording is not asked about again.
    LaunchedEffect(result?.status) {
        while (result?.status in WORKING) {
            delay(4_000)
            load()
        }
    }

    val r = result
    val mode = r?.mode ?: here?.mode ?: row?.mode
    val rows = remember(r) { if (r == null) emptyList() else Turns.rows(r.lines, r.cuts) }
    val tones = voiceTones()
    val toneOf = remember(r?.speakers) { r?.speakers.orEmpty().mapIndexed { i, v -> v.label to i }.toMap() }
    val state = rememberLazyListState()
    // What comes before the transcript in the list below, so a found line can be scrolled to.
    val above = 3 + (if (r?.pointsStale == true) 1 else 0)
    LaunchedEffect(r != null, line) {
        if (r != null && line != null) {
            val at = rows.indexOfFirst { it is Turns.Row.Said && it.line.n == line }
            if (at >= 0) state.scrollToItem(above + at)
        }
    }

    Scaffold(
        topBar = {
            ScreenBar(stringResource(R.string.recordings), onBack) {
                Box {
                    IconButton(onClick = { menu = true }) {
                        Icon(painterResource(R.drawable.ic_more), contentDescription = stringResource(R.string.page_more))
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        if (r != null && r.status in setOf("done", "failed")) {
                            MenuLabel(stringResource(R.string.again))
                            DropdownMenuItem(text = { Text(stringResource(R.string.again_points)) }, onClick = { menu = false; again("points") })
                            if (mode == Mode.WORK) {
                                DropdownMenuItem(text = { Text(stringResource(R.string.again_speakers)) }, onClick = { menu = false; again("speakers") })
                            }
                            DropdownMenuItem(text = { Text(stringResource(R.string.again_transcript)) }, onClick = { menu = false; hearAgain = true })
                            HorizontalDivider()
                        }
                        if (r != null && (r.points.isNotEmpty() || r.lines.isNotEmpty())) {
                            DropdownMenuItem(text = { Text(stringResource(R.string.export)) }, onClick = { menu = false; exporting = true })
                        }
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.rec_open)) },
                            onClick = {
                                menu = false
                                val page = ServerAddress.recordingPage(graph.settings.serverUrl.orEmpty(), id)
                                try {
                                    context.startActivity(Intent(Intent.ACTION_VIEW, page.toUri()))
                                } catch (_: ActivityNotFoundException) {
                                    say(noBrowser)
                                }
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.rec_delete), color = MaterialTheme.colorScheme.error) },
                            onClick = { menu = false; deleting = true },
                        )
                    }
                }
            }
        },
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            cutFrom?.let { from ->
                Surface(color = MaterialTheme.colorScheme.surfaceContainerHigh, border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 10.dp, bottom = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            stringResource(R.string.cut_hint, DateUtils.formatElapsedTime(from.startMs / 1000)),
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(shape = ButtonShape, onClick = { cutFrom = null }) { Text(stringResource(R.string.cancel)) }
                    }
                }
            }
        },
        containerColor = MaterialTheme.colorScheme.background,
    ) { inner ->
        val direction = LocalLayoutDirection.current
        LazyColumn(
            state = state,
            contentPadding = PaddingValues(
                start = inner.calculateStartPadding(direction) + 16.dp,
                end = inner.calculateEndPadding(direction) + 16.dp,
                top = inner.calculateTopPadding() + 4.dp,
                bottom = inner.calculateBottomPadding() + 32.dp,
            ),
        ) {
            item(key = "head") {
                Column {
                    Text(
                        r?.title ?: row?.title ?: here?.title ?: stringResource(R.string.untitled),
                        style = MaterialTheme.typography.headlineSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    val at = (here?.started ?: row?.started)?.toInstant()?.toEpochMilli()
                    val length = r?.lengthMs?.takeIf { it > 0 } ?: row?.lengthMs ?: here?.track?.durationMs ?: 0
                    Text(
                        listOfNotNull(
                            at?.let { DateUtils.formatDateTime(context, it, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH) },
                            DateUtils.formatElapsedTime(length / 1000).takeIf { length > 0 },
                        ).joinToString("  ·  "),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(top = 2.dp),
                    )
                    if (mode != null) {
                        Spacer(Modifier.height(14.dp))
                        ModeSwitch(mode, onChange = ::setMode)
                    }
                    when {
                        r == null && failed -> Note(stringResource(R.string.page_failed), MaterialTheme.colorScheme.error) {
                            OutlinedButton(shape = ButtonShape, onClick = { scope.launch { load() } }) { Text(stringResource(R.string.rec_retry)) }
                        }
                        r == null -> Row(Modifier.padding(top = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                        }
                        r.status in WORKING -> Note(stringResource(R.string.result_wait), LocalAkroaColors.current.wait)
                        r.status == "waiting" -> Note(stringResource(R.string.st_needs_you), LocalAkroaColors.current.wait)
                        r.status == "unprocessed" -> Note(stringResource(R.string.unprocessed_note), MaterialTheme.colorScheme.onSurfaceVariant)
                        r.status == "failed" -> Note(r.errorText ?: stringResource(R.string.st_server_failed), MaterialTheme.colorScheme.error)
                        r.errorText != null -> Note(r.errorText.orEmpty(), MaterialTheme.colorScheme.error)
                    }
                }
            }
            if (r?.pointsStale == true) {
                item(key = "stale") {
                    Note(stringResource(R.string.stale_note), LocalAkroaColors.current.wait) {
                        OutlinedButton(shape = ButtonShape, enabled = !busy, onClick = { again("points") }) { Text(stringResource(R.string.again_points)) }
                    }
                }
            }
            item(key = "points") {
                if (r != null && r.points.isNotEmpty()) {
                    Column(Modifier.padding(top = 22.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Label(stringResource(R.string.points_title), Modifier.weight(1f).padding(start = 4.dp))
                            if (mode == Mode.WORK && companies.isNotEmpty()) {
                                CompanyPick(r, companies, enabled = !busy) { pick -> change(companyDone) { it.setCompany(id, pick) } }
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Surface(shape = CardShape, color = MaterialTheme.colorScheme.surfaceContainer, border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                                r.points.forEachIndexed { i, point ->
                                    if (i > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                                    Column(Modifier.padding(vertical = 10.dp)) {
                                        Text(point.text, style = MaterialTheme.typography.bodyLarge.copy(textDirection = sideOf(point.text)))
                                        if (point.company != null && r.companies.size > 1) {
                                            Text(
                                                point.company.orEmpty(),
                                                style = MaterialTheme.typography.labelMedium,
                                                color = LocalAkroaColors.current.workTint,
                                                modifier = Modifier.padding(top = 4.dp),
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            item(key = "voices") {
                if (r != null && r.speakers.isNotEmpty()) {
                    Column(Modifier.padding(top = 22.dp)) {
                        Label(stringResource(R.string.voices_title), Modifier.padding(start = 4.dp, bottom = 8.dp))
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            r.speakers.forEachIndexed { i, voice ->
                                VoicePill(
                                    voice = voice,
                                    tone = tones[i % tones.size],
                                    canRemember = mode == Mode.WORK,
                                    enabled = !busy,
                                    onAsk = { asking = it },
                                    onChange = { c -> change(voiceDone) { it.setVoice(id, voice.label, c) } },
                                )
                            }
                        }
                        r.speakers.filter { it.guess != null && it.match == "guess" }.forEach { voice ->
                            val who = voice.guess?.name.orEmpty()
                            Note(stringResource(R.string.voice_guess, voice.name, who), MaterialTheme.colorScheme.onSurface) {
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    OutlinedButton(shape = ButtonShape, enabled = !busy, onClick = { change(voiceDone) { it.setVoice(id, voice.label, VoiceChange.Confirm(true)) } }) {
                                        Text(stringResource(R.string.voice_yes, who))
                                    }
                                    TextButton(shape = ButtonShape, enabled = !busy, onClick = { change(voiceDone) { it.setVoice(id, voice.label, VoiceChange.Confirm(false)) } }) {
                                        Text(stringResource(R.string.no))
                                    }
                                }
                            }
                        }
                        Label(stringResource(R.string.transcript_title), Modifier.padding(start = 4.dp, top = 22.dp))
                    }
                }
            }
            itemsIndexed(rows, key = { _, it ->
                when (it) {
                    is Turns.Row.Said -> "l${it.line.n}"
                    is Turns.Row.Pause -> "p${it.before}"
                    is Turns.Row.Cut -> "c${it.part.id}"
                }
            }) { _, item ->
                when (item) {
                    is Turns.Row.Said -> SaidRow(
                        line = item.line,
                        opens = item.opens,
                        tone = tones[(toneOf[item.line.label] ?: 0) % tones.size],
                        lit = item.line.n == line || item.line.n == cutFrom?.n,
                        cutFrom = cutFrom,
                        enabled = !busy && r?.status in setOf("done", "failed"),
                        onStart = { cutFrom = item.line },
                        onEnd = {
                            val (a, b) = Turns.range(cutFrom?.n ?: item.line.n, item.line.n)
                            cutFrom = null
                            change(cutDone) { it.cut(id, a, b) }
                        },
                        onOne = {
                            cutFrom = null
                            change(cutDone) { it.cut(id, item.line.n, item.line.n) }
                        },
                        onCopy = {
                            clipboard.setText(AnnotatedString(item.line.text))
                            say(copied)
                        },
                    )
                    is Turns.Row.Pause -> Text(
                        pluralStringResource(R.plurals.min_silence, (item.ms / 60_000).toInt(), (item.ms / 60_000).toInt()),
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth().padding(top = 18.dp, bottom = 2.dp, start = 4.dp),
                    )
                    is Turns.Row.Cut -> CutRow(item.part, enabled = !busy) { change(backDone) { it.restoreCut(id, item.part.id) } }
                }
            }
        }
    }

    when (val ask = asking) {
        is VoiceAsk.Rename -> NameDialog(
            title = stringResource(R.string.voice_rename),
            start = ask.voice.name,
            onDismiss = { asking = null },
            onSave = { name ->
                asking = null
                change(voiceDone) { it.setVoice(id, ask.voice.label, VoiceChange.Name(name)) }
            },
        )
        is VoiceAsk.Who -> WhoDialog(
            people = people,
            onDismiss = { asking = null },
            onPerson = { person ->
                asking = null
                change(voiceDone) { it.setVoice(id, ask.voice.label, VoiceChange.Known(person.id, remember = false)) }
            },
            onNew = { name ->
                asking = null
                change(voiceDone) { it.setVoice(id, ask.voice.label, VoiceChange.Is(name, remember = false)) }
            },
        )
        is VoiceAsk.Remember -> AlertDialog(
            onDismissRequest = { asking = null },
            title = { Text(stringResource(R.string.voice_remember)) },
            text = { Text(stringResource(R.string.voice_remember_body)) },
            confirmButton = {
                TextButton(shape = ButtonShape, onClick = {
                    asking = null
                    val v = ask.voice
                    change(voiceDone) {
                        it.setVoice(id, v.label, if (v.me) VoiceChange.Me(remember = true) else VoiceChange.Known(v.personId ?: 0, remember = true))
                    }
                }) { Text(stringResource(R.string.voice_remember)) }
            },
            dismissButton = { TextButton(shape = ButtonShape, onClick = { asking = null }) { Text(stringResource(R.string.cancel)) } },
        )
        null -> Unit
    }

    if (hearAgain) {
        val locale = LocalConfiguration.current.locales[0]
        AlertDialog(
            onDismissRequest = { hearAgain = false },
            title = { Text(stringResource(R.string.again_ask_title)) },
            text = {
                Column {
                    Text(stringResource(R.string.again_ask_body))
                    Spacer(Modifier.height(12.dp))
                    val choices = listOf("auto" to stringResource(R.string.again_any)) +
                        listOf("ar", "en").map { it to stringResource(R.string.again_only, Locale.forLanguageTag(it).getDisplayLanguage(locale)) }
                    choices.forEach { (code, label) ->
                        TextButton(shape = ButtonShape, modifier = Modifier.fillMaxWidth(), onClick = {
                            hearAgain = false
                            again("transcript", code)
                        }) { Text(label, Modifier.fillMaxWidth()) }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(shape = ButtonShape, onClick = { hearAgain = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }

    val taken = result
    if (exporting && taken != null) {
        val at = (here?.started ?: row?.started)?.toInstant()?.toEpochMilli()
        val length = taken.lengthMs.takeIf { it > 0 } ?: row?.lengthMs ?: here?.track?.durationMs ?: 0
        // With no points the transcript is all there is to take.
        val both = taken.points.isNotEmpty() && taken.lines.isNotEmpty()
        fun notes() = NotesExport.notes(context, taken, at, length, transcript = withTranscript || taken.points.isEmpty())
        AlertDialog(
            onDismissRequest = { exporting = false },
            title = { Text(stringResource(R.string.export)) },
            text = {
                Column {
                    if (both) {
                        Row(
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { withTranscript = !withTranscript }.padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(stringResource(R.string.export_transcript), Modifier.weight(1f))
                            Switch(checked = withTranscript, onCheckedChange = { withTranscript = it })
                        }
                        Spacer(Modifier.height(8.dp))
                    }
                    TextButton(shape = ButtonShape, modifier = Modifier.fillMaxWidth(), onClick = {
                        exporting = false
                        NotesExport.shareText(context, notes())
                    }) { Text(stringResource(R.string.export_share), Modifier.fillMaxWidth()) }
                    TextButton(shape = ButtonShape, modifier = Modifier.fillMaxWidth(), onClick = {
                        exporting = false
                        clipboard.setText(AnnotatedString(notes().text))
                        say(copied)
                    }) { Text(stringResource(R.string.export_copy), Modifier.fillMaxWidth()) }
                    TextButton(shape = ButtonShape, modifier = Modifier.fillMaxWidth(), onClick = {
                        exporting = false
                        val made = notes()
                        scope.launch {
                            val file = withContext(Dispatchers.IO) { runCatching { NotesExport.pdf(context, made) }.getOrNull() }
                            if (file == null) say(pdfFailed) else NotesExport.sharePdf(context, file, made.title)
                        }
                    }) { Text(stringResource(R.string.export_pdf), Modifier.fillMaxWidth()) }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(shape = ButtonShape, onClick = { exporting = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }

    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text(stringResource(R.string.rec_delete_title)) },
            text = { Text(stringResource(R.string.rec_delete_body_server)) },
            confirmButton = {
                TextButton(shape = ButtonShape, onClick = {
                    deleting = false
                    scope.launch {
                        val ok = withContext(Dispatchers.IO) {
                            if (here != null) {
                                Delete.apply(graph.store, graph.ops, id)
                                graph.refresh()
                                true
                            } else {
                                graph.api()?.delete(id) is ApiResult.Ok
                            }
                        }
                        if (ok) {
                            graph.server.drop(id)
                            if (here != null) AfterRecording.changed(context)
                            say(deleted)
                            onBack()
                        } else {
                            say(offline)
                        }
                    }
                }) { Text(stringResource(R.string.rec_delete), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(shape = ButtonShape, onClick = { deleting = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

/** A colour per voice, so a turn is told from the next at a glance. The web page uses the same order. */
@Composable
private fun voiceTones(): List<Color> {
    val c = LocalAkroaColors.current
    return listOf(c.workTint, c.privateTint, c.record, c.wait, c.good)
}

/** A line of explanation on the page, with room for the one thing to do about it. */
@Composable
private fun Note(text: String, color: Color, action: (@Composable () -> Unit)? = null) {
    Surface(
        shape = CardShape,
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth().padding(top = 14.dp),
    ) {
        Column(Modifier.padding(14.dp)) {
            Text(text, style = MaterialTheme.typography.bodyMedium, color = color)
            if (action != null) {
                Spacer(Modifier.height(10.dp))
                action()
            }
        }
    }
}

@Composable
private fun MenuLabel(text: String) {
    Label(text, Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
}

/** Which company the whole recording belongs to. Each point may still have its own. */
@Composable
private fun CompanyPick(r: Result, companies: List<CompanyRef>, enabled: Boolean, onPick: (Long?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val current = when (r.companies.size) {
        0 -> stringResource(R.string.company_none)
        1 -> r.companies.single().name
        else -> stringResource(R.string.company_each)
    }
    Box {
        TextButton(shape = ButtonShape, enabled = enabled, onClick = { open = true }, contentPadding = PaddingValues(horizontal = 10.dp)) {
            Text(current, color = LocalAkroaColors.current.workTint)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            MenuLabel(stringResource(R.string.company_whole))
            DropdownMenuItem(text = { Text(stringResource(R.string.company_none)) }, onClick = { open = false; onPick(null) })
            companies.forEach { c ->
                DropdownMenuItem(text = { Text(c.name) }, onClick = { open = false; onPick(c.id) })
            }
        }
    }
}

@Composable
private fun VoicePill(
    voice: Voice,
    tone: Color,
    canRemember: Boolean,
    enabled: Boolean,
    onAsk: (VoiceAsk) -> Unit,
    onChange: (VoiceChange) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box {
        Surface(
            shape = TagShape,
            color = MaterialTheme.colorScheme.surfaceContainer,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            modifier = Modifier.heightIn(min = 40.dp).clip(TagShape).clickable(enabled = enabled) { open = true },
        ) {
            Row(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).background(tone, RoundedCornerShape(50)))
                Spacer(Modifier.width(8.dp))
                Text(voice.name, style = MaterialTheme.typography.labelLarge)
                if (voice.remembered) {
                    Spacer(Modifier.width(6.dp))
                    Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = LocalAkroaColors.current.good, modifier = Modifier.size(14.dp))
                }
            }
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(text = { Text(stringResource(R.string.voice_rename)) }, onClick = { open = false; onAsk(VoiceAsk.Rename(voice)) })
            if (!voice.me) {
                DropdownMenuItem(text = { Text(stringResource(R.string.voice_me)) }, onClick = { open = false; onChange(VoiceChange.Me(remember = false)) })
            }
            DropdownMenuItem(text = { Text(stringResource(R.string.voice_person)) }, onClick = { open = false; onAsk(VoiceAsk.Who(voice)) })
            // A voice is remembered for a person, so it has to be linked to one first.
            if (canRemember && !voice.remembered && (voice.me || voice.personId != null)) {
                DropdownMenuItem(text = { Text(stringResource(R.string.voice_remember)) }, onClick = { open = false; onAsk(VoiceAsk.Remember(voice)) })
            }
            DropdownMenuItem(text = { Text(stringResource(R.string.voice_clear)) }, onClick = { open = false; onChange(VoiceChange.Name(null)) })
        }
    }
}

/** One line of the transcript. Who speaks and when is said on the first line of a turn only. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SaidRow(
    line: ResultLine,
    opens: Boolean,
    tone: Color,
    lit: Boolean,
    cutFrom: ResultLine?,
    enabled: Boolean,
    onStart: () -> Unit,
    onEnd: () -> Unit,
    onOne: () -> Unit,
    onCopy: () -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.padding(top = if (opens) 14.dp else 0.dp)) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .background(if (lit) LocalAkroaColors.current.waitContainer else Color.Transparent)
                .combinedClickable(onClick = { open = true }, onLongClick = { open = true })
                .padding(horizontal = 6.dp, vertical = 3.dp),
        ) {
            if (opens) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(line.speaker, style = MaterialTheme.typography.labelLarge, color = tone)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        DateUtils.formatElapsedTime(line.startMs / 1000),
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.height(2.dp))
            }
            if (line.failed) {
                Text(stringResource(R.string.line_failed), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else {
                // The line's own script decides which side it starts on, so Arabic and English sit right in one transcript.
                Text(line.text, style = MaterialTheme.typography.bodyLarge.copy(textDirection = sideOf(line.text)), modifier = Modifier.fillMaxWidth())
            }
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            if (enabled) {
                if (cutFrom == null) {
                    DropdownMenuItem(text = { Text(stringResource(R.string.cut_start)) }, onClick = { open = false; onStart() })
                } else {
                    DropdownMenuItem(text = { Text(stringResource(R.string.cut_end)) }, onClick = { open = false; onEnd() })
                }
                DropdownMenuItem(text = { Text(stringResource(R.string.cut_one)) }, onClick = { open = false; onOne() })
            }
            if (!line.failed) {
                DropdownMenuItem(text = { Text(stringResource(R.string.export_copy)) }, onClick = { open = false; onCopy() })
            }
        }
    }
}

/** The side a line starts on, from its letters and not from its first word, so Arabic and English sit right in one transcript. */
internal fun sideOf(text: String): TextDirection = if (Notes.readsFromRight(text)) TextDirection.Rtl else TextDirection.Ltr

/** A part that was cut out. It stays where it was, closed, with the way back on it. */
@Composable
private fun CutRow(part: CutPart, enabled: Boolean, onBack: () -> Unit) {
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = Color.Transparent,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth().padding(top = 14.dp),
    ) {
        Row(Modifier.padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(
                stringResource(R.string.cut_row, DateUtils.formatElapsedTime((part.endMs - part.startMs) / 1000)),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
            )
            TextButton(shape = ButtonShape, enabled = enabled, onClick = onBack) { Text(stringResource(R.string.cut_back)) }
        }
    }
}

@Composable
private fun NameDialog(title: String, start: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var text by remember { mutableStateOf(start) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(value = text, onValueChange = { text = it.take(60) }, singleLine = true) },
        confirmButton = {
            TextButton(shape = ButtonShape, enabled = text.isNotBlank(), onClick = { onSave(text.trim()) }) { Text(stringResource(R.string.save)) }
        },
        dismissButton = { TextButton(shape = ButtonShape, onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}

/** The people the owner approved, and a field for someone who is not among them yet. */
@Composable
private fun WhoDialog(people: List<Person>, onDismiss: () -> Unit, onPerson: (Person) -> Unit, onNew: (String) -> Unit) {
    var text by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.voice_person)) },
        text = {
            Column {
                people.filter { !it.me }.take(12).forEach { person ->
                    TextButton(shape = ButtonShape, modifier = Modifier.fillMaxWidth(), onClick = { onPerson(person) }) {
                        Text(person.name, Modifier.fillMaxWidth())
                    }
                }
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it.take(60) },
                    singleLine = true,
                    label = { Text(stringResource(R.string.voice_name_new)) },
                )
            }
        },
        confirmButton = {
            TextButton(shape = ButtonShape, enabled = text.isNotBlank(), onClick = { onNew(text.trim()) }) { Text(stringResource(R.string.save)) }
        },
        dismissButton = { TextButton(shape = ButtonShape, onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}
