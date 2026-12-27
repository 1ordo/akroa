// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.sync

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import app.akroa.Graph
import app.akroa.core.ErrorInfo
import app.akroa.core.LocalState
import app.akroa.core.ServerStatus
import app.akroa.graph
import java.util.concurrent.TimeUnit

/** What the last pass of the queue found. Shown above the list of recordings. */
data class SyncInfo(
    val running: Boolean = false,
    val unreachable: Boolean = false,
    val error: ErrorInfo? = null,
    val at: Long = 0,
)

object SyncScheduler {
    private const val NAME = "akroa-sync"

    /**
     * Asks for a pass of the queue. Safe to call as often as you like.
     *
     * A pass that is already waiting or running is kept and one more is lined up behind
     * it, so a recording that finishes while an upload is under way is not missed and an
     * upload is never cut off half way. [replace] starts over instead, which is what a
     * changed server address or a changed Wi-Fi rule needs.
     *
     * [recheck] also asks about recordings the server is waiting on the owner for, in case
     * the answer was given on the web page.
     */
    fun kick(context: Context, replace: Boolean = false, recheck: Boolean = false) {
        val settings = context.graph.settings
        if (!settings.serverConfigured) return
        val request = OneTimeWorkRequestBuilder<SyncWorker>()
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(if (settings.wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
                    .build(),
            )
            // 30 s, 1 min, 2 min, 4 min and so on, up to WorkManager's ceiling of five hours.
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .setInputData(workDataOf(RECHECK to recheck))
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            NAME,
            if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.APPEND_OR_REPLACE,
            request,
        )
    }

    /** True when something on the phone is still waiting for the server. */
    fun hasWork(graph: Graph): Boolean =
        graph.ops.pending().isNotEmpty() || graph.store.list().any {
            it.waitsToBeSent || it.modeChangePending ||
                (it.state == LocalState.CONFIRMED && !ServerStatus.rests(it.serverStatus))
        }

    /** True when the server waits for the owner's answer on something, or keeps it unprocessed. */
    fun hasQuestions(graph: Graph): Boolean =
        graph.store.list().any { it.state == LocalState.CONFIRMED && ServerStatus.asks(it.serverStatus) }

    const val RECHECK = "recheck"

    fun stop(context: Context) {
        WorkManager.getInstance(context).cancelUniqueWork(NAME)
    }
}
