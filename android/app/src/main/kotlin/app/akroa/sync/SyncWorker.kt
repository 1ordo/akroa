// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.sync

import android.content.Context
import android.util.Log
import androidx.work.Worker
import androidx.work.WorkerParameters
import app.akroa.core.AkroaApi
import app.akroa.core.Sync
import app.akroa.graph
import app.akroa.rec.Notifications
import okhttp3.OkHttpClient

/**
 * One pass of the upload queue: server-side forgets and deletes first, then
 * uploads oldest first, then mode changes, then a look at how processing is
 * going. All of the rules live in [Sync], which is plain Kotlin and has tests.
 *
 * WorkManager keeps the request across restarts, runs it only when the network
 * rule holds, and waits longer after each failed try.
 */
class SyncWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    @Volatile private var http: OkHttpClient? = null

    override fun doWork(): Result {
        val graph = applicationContext.graph
        val url = graph.settings.serverUrl
        val token = graph.settings.token
        // With no server set, recordings simply stay on the phone.
        if (url.isNullOrBlank() || token.isNullOrBlank()) return Result.success()

        graph.sync.value = graph.sync.value.copy(running = true)
        val client = AkroaApi.defaultClient().also { http = it }
        val report = try {
            Sync(graph.store, graph.ops, AkroaApi(url, token, client)).run(recheck = inputData.getBoolean(SyncScheduler.RECHECK, false))
        } catch (e: Exception) {
            Log.w(TAG, "sync pass failed", e)
            graph.refresh()
            graph.sync.value = SyncInfo(running = false, unreachable = true, at = System.currentTimeMillis())
            return Result.retry()
        }
        graph.refresh()
        graph.sync.value = SyncInfo(
            running = false,
            unreachable = report.unreachable,
            error = report.failures.lastOrNull(),
            at = System.currentTimeMillis(),
        )
        // An answer the server will not change its mind about is shown, not retried.
        report.failures.lastOrNull()?.let { Notifications.uploadFailed(applicationContext, it.message) }
        Log.i(TAG, "sync: confirmed ${report.confirmed}, ops ${report.opsDone}, retry ${report.retry}, failures ${report.failures.size}")
        return if (report.retry) Result.retry() else Result.success()
    }

    /** The network rule stopped holding, for example Wi-Fi dropped: let go of the connection now. */
    override fun onStopped() {
        http?.dispatcher?.cancelAll()
    }

    private companion object {
        const val TAG = "Akroa"
    }
}
