// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.sync

import app.akroa.core.ApiResult
import app.akroa.core.Found
import app.akroa.core.AkroaApi
import app.akroa.core.RemoteRow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update

/**
 * Every recording on the server, as the list route gives them, whichever device made them.
 * Held in memory only: the server is where they live, and the phone asks again each time the
 * list is opened. Nothing here is written to the phone's storage.
 */
class ServerList(private val api: () -> AkroaApi?) {
    data class State(
        val rows: List<RemoteRow> = emptyList(),
        /** How many the server holds in all. */
        val total: Int = 0,
        /** Where the next page starts, or null on the last one. */
        val next: String? = null,
        val loading: Boolean = false,
        /** The last ask did not get an answer. What was listed before stays. */
        val failed: Boolean = false,
        /** What the search field holds. Kept here so it is still there after reading a recording. */
        val query: String = "",
        val found: Found? = null,
        val searching: Boolean = false,
    )

    val state = MutableStateFlow(State())

    /** Asks for the newest page, or with [more] for the page after what is listed. Blocks: call off the main thread. */
    fun load(more: Boolean = false) {
        val api = api() ?: return clear()
        val before = if (more) state.value.next ?: return else null
        if (state.value.loading) return
        state.update { it.copy(loading = true) }
        when (val answer = api.recordings(before)) {
            is ApiResult.Ok -> state.update { old ->
                val page = answer.value
                val seen = page.recordings.mapTo(HashSet()) { it.clientId }
                if (more) {
                    old.copy(
                        rows = old.rows.filter { it.clientId !in seen } + page.recordings,
                        total = page.total, next = page.next, loading = false, failed = false,
                    )
                } else {
                    // The newest page again. Older pages fetched before stay below it, so the list
                    // does not shrink each time it is opened. Anything as new as this page comes
                    // from this page only, so a recording deleted elsewhere leaves the list.
                    val last = page.recordings.lastOrNull()?.started
                    val older = if (page.next == null || last == null) emptyList()
                    else old.rows.filter { it.clientId !in seen && it.started?.isBefore(last) == true }
                    old.copy(
                        rows = page.recordings + older,
                        total = page.total,
                        next = if (older.isEmpty()) page.next else old.next,
                        loading = false, failed = false,
                    )
                }
            }
            else -> state.update { it.copy(loading = false, failed = true) }
        }
    }

    fun setQuery(text: String) = state.update { it.copy(query = text, found = if (text.isBlank()) null else it.found) }

    /** Blocks: call off the main thread. An answer for words that are no longer in the field is dropped. */
    fun search(words: String) {
        val api = api() ?: return
        state.update { it.copy(searching = true) }
        val answer = api.search(words)
        state.update {
            if (it.query.trim() != words) it.copy(searching = false)
            else it.copy(searching = false, found = (answer as? ApiResult.Ok)?.value ?: Found())
        }
    }

    /** The row of a recording, from the list or from what search found. */
    fun row(clientId: String): RemoteRow? = state.value.let { s ->
        s.rows.firstOrNull { it.clientId == clientId }
            ?: s.found?.from?.firstOrNull { it.clientId == clientId }
            ?: s.found?.recordings?.firstOrNull { it.clientId == clientId }
    }

    /** A recording that was changed or read: its row is replaced where it stands. */
    fun put(row: RemoteRow) = state.update { s -> s.copy(rows = s.rows.map { if (it.clientId == row.clientId) row else it }) }

    fun drop(clientId: String) = state.update { s ->
        s.copy(rows = s.rows.filter { it.clientId != clientId }, total = (s.total - 1).coerceAtLeast(0))
    }

    /** No server is set, or it was changed: what was listed belongs to the old one. */
    fun clear() = state.update { State() }
}
