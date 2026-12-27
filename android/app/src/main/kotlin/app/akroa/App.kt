// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa

import android.app.Application
import android.content.Context
import app.akroa.data.NotesExport
import app.akroa.core.KeepRules
import app.akroa.core.ModeChoice
import app.akroa.core.AkroaApi
import app.akroa.core.RecordingMeta
import app.akroa.core.RecordingStore
import app.akroa.core.Recovery
import app.akroa.core.ServerOps
import app.akroa.data.AppLock
import app.akroa.data.Settings
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import app.akroa.rec.AfterRecording
import app.akroa.quick.AkroaTile
import app.akroa.quick.AkroaWidget
import app.akroa.rec.Notifications
import app.akroa.rec.RecState
import app.akroa.rec.RecorderBus
import app.akroa.rec.TestFlags
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import app.akroa.sync.ServerList
import app.akroa.sync.SyncInfo
import app.akroa.sync.SyncScheduler
import kotlinx.coroutines.flow.MutableStateFlow
import java.io.File

class App : Application() {
    lateinit var graph: Graph
        private set

    override fun onCreate() {
        super.onCreate()
        Notifications.createChannels(this)
        graph = Graph(this)
        graph.recoverAtLaunch()
        // A PDF of notes that was shared earlier is not kept.
        NotesExport.clear(this)
        // Every finished recording, forget or mode change asks the queue for a pass.
        AfterRecording.hook = { SyncScheduler.kick(it) }
        if (SyncScheduler.hasWork(graph)) SyncScheduler.kick(this)
        AppLock.start(graph.settings)
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStop(owner: LifecycleOwner) = AppLock.onBackground(graph.settings)
        })
        // The widget and the tile follow the recorder, whoever started or stopped it.
        ProcessLifecycleOwner.get().lifecycleScope.launch {
            RecorderBus.state.map { it is RecState.Active }.distinctUntilChanged().collect {
                AkroaWidget.refresh(this@App)
                AkroaTile.refresh(this@App)
            }
        }
    }
}

/** The few long-lived objects of the app, built once per process. */
class Graph(private val app: Application) {
    /** Private app storage that Android never backs up. */
    val store = RecordingStore(File(app.noBackupFilesDir, "recordings"))
    val ops = ServerOps(store.dir)
    val settings = Settings(app)
    val modeChoice = ModeChoice()

    val recordings = MutableStateFlow<List<RecordingMeta>>(emptyList())

    /** What the upload queue last found. */
    val sync = MutableStateFlow(SyncInfo())

    /** Every recording on the server, whichever device made it. In memory only. */
    val server = ServerList { api() }

    /**
     * An address and token from a pairing link, waiting to be shown in Settings.
     * Kept in memory only, and never saved from here: the person presses Save.
     */
    val pairingOffer = MutableStateFlow<app.akroa.core.Pairing.Payload?>(null)

    /** How many unfinished recordings this launch found and kept. Shown once, then set back to 0. */
    val recoveredAtLaunch = MutableStateFlow(0)

    /**
     * Runs before anything can record in this process, so a recording still
     * marked as "being written" can only be one that a kill or an empty
     * battery left behind.
     */
    fun recoverAtLaunch() {
        val kept = Recovery.run(store, keepRules.holdPrivate)
        refresh()
        if (kept.isNotEmpty()) {
            recoveredAtLaunch.value = kept.size
            Notifications.recovered(app, kept.size)
        }
    }

    fun refresh() {
        recordings.value = store.list()
    }

    /** The person's two rules for what is kept and what is sent, as they are set right now. */
    val keepRules: KeepRules
        get() = if (TestFlags.keepAll(app)) KeepRules() else KeepRules(settings.minimumSeconds * 1000L, settings.privateStaysHere)

    /** A client for the server in Settings, or null when none is set. Reads the token: call off the main thread. */
    fun api(): AkroaApi? {
        val url = settings.serverUrl
        val token = settings.token
        return if (url.isNullOrBlank() || token.isNullOrBlank()) null else AkroaApi(url, token)
    }
}

val Context.graph: Graph get() = (applicationContext as App).graph
