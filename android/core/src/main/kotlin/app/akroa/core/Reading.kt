// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import java.time.OffsetDateTime

/**
 * What the server made of recordings, read back so the app can show and change it: the list of
 * every recording on the server, one recording's lines, points and voices, and search.
 */

@Serializable data class CompanyRef(val id: Long = 0, val name: String = "")

/** One recording as the list gives it. It holds none of its words. */
@Serializable
data class RemoteRow(
    @SerialName("client_id") val clientId: String = "",
    val status: String = "",
    val reason: String? = null,
    val mode: Mode? = null,
    val title: String? = null,
    val error: JsonElement? = null,
    @SerialName("started_at") val startedAt: String = "",
    @SerialName("ended_at") val endedAt: String? = null,
    @SerialName("length_ms") val lengthMs: Long = 0,
    val source: String = "",
    val apps: List<String> = emptyList(),
    val speakers: Int = 0,
    val points: Int = 0,
    val companies: List<CompanyRef> = emptyList(),
) {
    /** Null when the server sent a time that cannot be read. Such a row sorts last. */
    val started: OffsetDateTime? get() = runCatching { OffsetDateTime.parse(startedAt) }.getOrNull()
}

@Serializable
data class RemotePage(
    val recordings: List<RemoteRow> = emptyList(),
    val next: String? = null,
    val total: Int = 0,
)

@Serializable
data class FoundLine(
    @SerialName("client_id") val clientId: String = "",
    val n: Int = 0,
    @SerialName("start_ms") val startMs: Long = 0,
    val speaker: String = "",
    val text: String = "",
    val title: String? = null,
    @SerialName("started_at") val startedAt: String = "",
    val mode: Mode? = null,
)

@Serializable
data class Found(
    val recordings: List<RemoteRow> = emptyList(),
    val lines: List<FoundLine> = emptyList(),
    /** A row for every recording a line was found in, so one that is not listed yet can be opened. */
    val from: List<RemoteRow> = emptyList(),
)

@Serializable
data class ResultLine(
    val n: Int = 0,
    @SerialName("start_ms") val startMs: Long = 0,
    @SerialName("end_ms") val endMs: Long = 0,
    val label: String = "",
    val speaker: String = "",
    val text: String = "",
    val failed: Boolean = false,
)

@Serializable
data class ResultPoint(
    val id: Long = 0,
    val text: String = "",
    val lines: List<Int> = emptyList(),
    @SerialName("company_id") val companyId: Long? = null,
    val company: String? = null,
)

@Serializable data class Guess(@SerialName("person_id") val personId: Long = 0, val name: String = "")

@Serializable
data class Voice(
    val label: String = "",
    val name: String = "",
    @SerialName("person_id") val personId: Long? = null,
    val me: Boolean = false,
    val match: String? = null,
    val guess: Guess? = null,
    val remembered: Boolean = false,
)

@Serializable
data class CutPart(
    val id: Long = 0,
    @SerialName("start_ms") val startMs: Long = 0,
    @SerialName("end_ms") val endMs: Long = 0,
    val lines: Int = 0,
)

/** One recording with its lines, points and voices: the answer of the result route and of every change. */
@Serializable
data class Result(
    @SerialName("client_id") val clientId: String = "",
    val status: String = "",
    val reason: String? = null,
    val mode: Mode? = null,
    val title: String? = null,
    val error: JsonElement? = null,
    val lines: List<ResultLine> = emptyList(),
    val points: List<ResultPoint> = emptyList(),
    val companies: List<CompanyRef> = emptyList(),
    val speakers: List<Voice> = emptyList(),
    val cuts: List<CutPart> = emptyList(),
    @SerialName("points_stale") val pointsStale: Boolean = false,
    val language: String? = null,
    @SerialName("length_ms") val lengthMs: Long = 0,
) {
    val errorText: String?
        get() = (error as? JsonPrimitive)?.content?.takeIf { it.isNotBlank() && it != "null" }
}

@Serializable
data class Person(val id: Long = 0, val name: String = "", val me: Boolean = false)

@Serializable data class People(val people: List<Person> = emptyList())

@Serializable data class Companies(val companies: List<CompanyRef> = emptyList())

/** The list the app shows: what this phone recorded, and what only the server holds. */
object Listing {
    sealed interface Item {
        val clientId: String
        val started: OffsetDateTime?

        /** Recorded on this phone. The phone's own record says where it stands. */
        data class Here(val meta: RecordingMeta) : Item {
            override val clientId get() = meta.clientId
            override val started: OffsetDateTime get() = meta.started
        }

        /** Recorded on another device. The server's row is all there is. */
        data class Elsewhere(val row: RemoteRow) : Item {
            override val clientId get() = row.clientId
            override val started get() = row.started
        }
    }

    /** Newest first. A recording the phone holds is shown once, as the phone's. */
    fun merge(here: List<RecordingMeta>, server: List<RemoteRow>): List<Item> {
        val own = here.mapTo(HashSet()) { it.clientId }
        val items = here.map { Item.Here(it) } + server.filter { it.clientId !in own }.distinctBy { it.clientId }.map { Item.Elsewhere(it) }
        return items.sortedWith(compareByDescending<Item, OffsetDateTime?>(nullsFirst()) { it.started }.thenBy { it.clientId })
    }

    /** What the server's row adds to a recording made here: how many voices and points it found. */
    fun rowOf(server: List<RemoteRow>, clientId: String): RemoteRow? = server.firstOrNull { it.clientId == clientId }
}

/** A transcript laid out for reading: who speaks is said once per turn, long silences and cut parts get a row. */
object Turns {
    /** A silence this long between two lines is worth a row of its own. */
    const val PAUSE_MS = 60_000L

    sealed interface Row {
        /** [opens] is true on the first line of a turn, where the speaker and the time are shown. */
        data class Said(val line: ResultLine, val opens: Boolean) : Row
        data class Pause(val ms: Long, val before: Int) : Row
        data class Cut(val part: CutPart) : Row
    }

    fun rows(lines: List<ResultLine>, cuts: List<CutPart>): List<Row> {
        val out = ArrayList<Row>(lines.size + cuts.size)
        val waiting = ArrayDeque(cuts.sortedBy { it.startMs })
        var before: ResultLine? = null
        var afterBreak = true
        for (line in lines) {
            var cutHere = false
            while (waiting.isNotEmpty() && waiting.first().startMs <= line.startMs) {
                out += Row.Cut(waiting.removeFirst())
                cutHere = true
            }
            val gap = before?.let { line.startMs - it.endMs } ?: 0
            // A cut part explains the gap already.
            if (!cutHere && gap >= PAUSE_MS) {
                out += Row.Pause(gap, line.n)
                afterBreak = true
            }
            out += Row.Said(line, opens = afterBreak || cutHere || before?.label != line.label)
            before = line
            afterBreak = false
        }
        while (waiting.isNotEmpty()) out += Row.Cut(waiting.removeFirst())
        return out
    }

    /** The numbers of the first and last line between two picked lines, whichever was picked first. */
    fun range(a: Int, b: Int): Pair<Int, Int> = minOf(a, b) to maxOf(a, b)
}
