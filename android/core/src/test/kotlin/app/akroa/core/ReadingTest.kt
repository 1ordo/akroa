// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlinx.serialization.json.Json
import org.testng.SkipException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The list of every recording on the server, and a transcript laid out for reading. All of it made up. */
class ReadingTest {
    private val json = Json { ignoreUnknownKeys = true }
    private val clock = TestClock()

    private fun row(id: String, at: String, title: String? = null) =
        RemoteRow(clientId = id, status = "done", mode = Mode.WORK, title = title, startedAt = at)

    private fun line(n: Int, start: Long, end: Long, label: String) =
        ResultLine(n = n, startMs = start, endMs = end, label = label, speaker = label, text = "line $n")

    @Test fun theListShowsWhatThePhoneHoldsOnceAndAddsTheRest() {
        val store = RecordingStore(tempDir(), clock)
        val mine = finished(store, clock.now().minusHours(2), 20_000, Mode.WORK)
        val server = listOf(
            row("from-the-mac", clock.now().minusHours(1).toString(), "Harbour rota"),
            row(mine.clientId, mine.startedAt, "Lantern order"),
            row("from-the-browser", clock.now().minusHours(3).toString()),
        )

        val items = Listing.merge(store.list(), server)

        assertEquals(listOf("from-the-mac", mine.clientId, "from-the-browser"), items.map { it.clientId })
        assertIs<Listing.Item.Here>(items[1], "the phone's own record wins over the server's row")
        assertEquals("Lantern order", Listing.rowOf(server, mine.clientId)?.title)
    }

    @Test fun aRowWithATimeThatCannotBeReadIsStillListed() {
        val items = Listing.merge(emptyList(), listOf(row("a", "not a time"), row("b", "2026-12-22T09:00:00+02:00")))
        assertEquals(setOf("a", "b"), items.map { it.clientId }.toSet())
        assertNull(items.first { it.clientId == "a" }.started)
    }

    @Test fun aSpeakerIsNamedOncePerTurn() {
        val rows = Turns.rows(
            listOf(line(1, 0, 2_000, "mic:0"), line(2, 2_100, 4_000, "mic:0"), line(3, 4_200, 6_000, "app:1")),
            emptyList(),
        )
        assertEquals(listOf(true, false, true), rows.map { (it as Turns.Row.Said).opens })
    }

    @Test fun aLongSilenceGetsARowAndTheSpeakerIsNamedAgainAfterIt() {
        val rows = Turns.rows(listOf(line(1, 0, 2_000, "mic:0"), line(2, 95_000, 97_000, "mic:0")), emptyList())
        val pause = assertIs<Turns.Row.Pause>(rows[1])
        assertEquals(93_000, pause.ms)
        assertTrue((rows[2] as Turns.Row.Said).opens)
    }

    @Test fun aCutPartSitsWhereItWasAndIsNotCountedAsSilence() {
        val cut = CutPart(id = 7, startMs = 2_500, endMs = 90_000, lines = 12)
        val rows = Turns.rows(listOf(line(1, 0, 2_000, "mic:0"), line(14, 91_000, 93_000, "mic:0")), listOf(cut))
        assertEquals(listOf("Said", "Cut", "Said"), rows.map { it::class.simpleName })
        assertEquals(cut, (rows[1] as Turns.Row.Cut).part)
    }

    @Test fun aCutAtTheVeryEndIsStillShown() {
        val rows = Turns.rows(listOf(line(1, 0, 2_000, "mic:0")), listOf(CutPart(id = 1, startMs = 3_000, endMs = 9_000, lines = 2)))
        assertIs<Turns.Row.Cut>(rows.last())
    }

    @Test fun aCutRunsBetweenTwoPickedLinesWhicheverWasPickedFirst() {
        assertEquals(4 to 9, Turns.range(9, 4))
        assertEquals(4 to 9, Turns.range(4, 9))
    }

    @Test fun theDocumentedAnswersAreRead() {
        val page = json.decodeFromString(
            RemotePage.serializer(),
            """{"recordings":[{"client_id":"0b8f","status":"done","reason":null,"mode":"work","title":"Harbour rota","error":null,
               "started_at":"2026-12-22T09:00:00+02:00","ended_at":"2026-12-22T09:05:00+02:00","length_ms":300000,"source":"room",
               "apps":[],"speakers":2,"points":1,"companies":[{"id":2,"name":"Quillon Labs"}]}],"next":null,"total":1}""",
        )
        assertEquals(1, page.total)
        assertEquals("Quillon Labs", page.recordings.single().companies.single().name)

        val result = json.decodeFromString(
            Result.serializer(),
            """{"client_id":"6f1c","status":"done","reason":null,"mode":"work","title":"Falcon pricing","error":null,
               "lines":[{"n":1,"start_ms":1200,"end_ms":2600,"label":"mic:0","speaker":"Me","text":"Good morning.","failed":false}],
               "points":[{"id":41,"text":"The price stays fixed until March.","lines":[1],"company_id":2,"company":"Quillon Labs","company_manual":false}],
               "companies":[{"id":2,"name":"Quillon Labs"}],
               "speakers":[{"label":"app:1","name":"Speaker 1","person_id":null,"me":false,"match":"guess",
                            "guess":{"person_id":3,"name":"Omar Farouk"},"remembered":false}],
               "cuts":[{"id":7,"start_ms":754000,"end_ms":905000,"lines":18}],"points_stale":true,"language":null,
               "speaker_counts":{},"length_ms":1860000}""",
        )
        assertEquals("Omar Farouk", result.speakers.single().guess?.name)
        assertEquals(18, result.cuts.single().lines)
        assertTrue(result.pointsStale)
        assertNull(result.errorText)
    }

    @Test fun whatIsSaidAboutAVoiceIsSentAsTheContractHasIt() {
        assertEquals("""{"name":null}""", VoiceChange.Name(null).json())
        assertEquals("""{"name":"Nadia","remember":true}""", VoiceChange.Is("Nadia", true).json())
        assertEquals("""{"me":true,"remember":false}""", VoiceChange.Me(false).json())
        assertEquals("""{"confirm":false}""", VoiceChange.Confirm(false).json())
    }

    /**
     * The same calls against the demo server (`server/scripts/demo.py`), whose recordings are made up.
     * It cuts two lines out of one and puts them back, so never point it at a server with real recordings:
     *
     *   AKROA_DEMO_SERVER=http://127.0.0.1:8791 AKROA_DEMO_TOKEN=… ./gradlew :core:test --tests '*ReadingTest'
     */
    @Test fun theDemoServerListsSearchesCutsAndPutsBack() {
        val url = System.getenv("AKROA_DEMO_SERVER")
        val token = System.getenv("AKROA_DEMO_TOKEN")
        if (url.isNullOrBlank() || token.isNullOrBlank()) throw SkipException("Set AKROA_DEMO_SERVER and AKROA_DEMO_TOKEN")
        val api = AkroaApi(url, token)

        val page = assertIs<ApiResult.Ok<RemotePage>>(api.recordings(limit = 100)).value
        assertTrue(page.recordings.isNotEmpty() && page.total >= page.recordings.size)
        val done = page.recordings.first { it.status == "done" && it.mode == Mode.WORK && it.points > 0 }

        val before = assertIs<ApiResult.Ok<Result>>(api.result(done.clientId)).value
        assertTrue(before.lines.size >= 4, "the demo's finished recordings have lines")
        val word = before.lines.first().text.split(" ").first { it.length > 3 }
        val found = assertIs<ApiResult.Ok<Found>>(api.search(word)).value
        assertTrue(found.lines.any { it.clientId == done.clientId })

        val (from, to) = before.lines[1].n to before.lines[2].n
        val cut = assertIs<ApiResult.Ok<Result>>(api.cut(done.clientId, from, to)).value
        assertEquals(before.lines.size - 2, cut.lines.size)
        val part = cut.cuts.single { it.lines == 2 }
        val back = assertIs<ApiResult.Ok<Result>>(api.restoreCut(done.clientId, part.id)).value
        assertEquals(before.lines.map { it.n }, back.lines.map { it.n })

        // A name on one voice of this recording, and off again. Nobody is added to memory by it.
        val voice = back.speakers.first { !it.me }
        val named = assertIs<ApiResult.Ok<Result>>(api.setVoice(done.clientId, voice.label, VoiceChange.Name("Test Name"))).value
        assertEquals("Test Name", named.speakers.first { it.label == voice.label }.name)
        val cleared = assertIs<ApiResult.Ok<Result>>(api.setVoice(done.clientId, voice.label, VoiceChange.Name(null))).value
        assertEquals(voice.name, cleared.speakers.first { it.label == voice.label }.name)

        assertIs<ApiResult.Ok<People>>(api.people())
        assertIs<ApiResult.Ok<Companies>>(api.companies())
    }

    // --- taking the notes out

    private val words = Notes.Words(
        untitled = "Untitled recording", points = "Points", transcript = "Transcript", lineFailed = "This part could not be heard.",
        day = "Tuesday, 22 December 2026 · 10:00", length = "2:05", span = "2 min", voices = { "$it voices" },
    )

    private fun spoken(n: Int, at: Long, who: String, text: String, failed: Boolean = false) =
        ResultLine(n = n, startMs = at, endMs = at + 1500, label = who, speaker = who, text = text, failed = failed)

    @Test
    fun theNotesNameAVoiceWhereItsTurnOpens() {
        val result = Result(
            title = "Crates",
            points = listOf(ResultPoint(1, "Forty crates\ncame on Monday", company = "Lantern Freight"), ResultPoint(2, "الصناديق وصلت يوم الاثنين")),
            lines = listOf(
                spoken(1, 0, "Speaker 1", "The crates came on Monday"), spoken(2, 4_000, "Speaker 1", "Forty of them"),
                spoken(3, 8_000, "Speaker 2", "تمام"), spoken(4, 95_000, "Speaker 2", "", failed = true),
            ),
        )
        val notes = Notes(result, transcript = true, words)
        assertEquals(listOf(true, false, true, true), notes.lines.map { it.opens })
        assertEquals(listOf("0:00", "0:04", "0:08", "1:35"), notes.lines.map { it.at })
        assertEquals("This part could not be heard.", notes.lines.last().text)
        assertEquals("2 voices", notes.heard)
        assertEquals("Tuesday, 22 December 2026 · 10:00 · 2 min", notes.whenOnPaper)
        assertEquals(
            "Crates\nTuesday, 22 December 2026 · 10:00 · 2:05\n\nPoints\n1. Forty crates came on Monday (Lantern Freight)\n" +
                "2. الصناديق وصلت يوم الاثنين\n\nTranscript\n[0:00] Speaker 1: The crates came on Monday\n[0:04] Speaker 1: Forty of them\n" +
                "[0:08] Speaker 2: تمام\n[1:35] Speaker 2: This part could not be heard.\n",
            notes.text,
        )
        // Without the transcript the lines stay out, and who was heard is still known.
        val short = Notes(result.copy(speakers = emptyList()), transcript = false, words)
        assertTrue(short.lines.isEmpty() && "Transcript" !in short.text && short.heard == "2 voices")
        val named = Notes(result.copy(lines = result.lines + spoken(5, 99_000, "Me", "Good")), transcript = true, words)
        assertEquals("Speaker 1, Speaker 2, Me", named.heard)
    }

    @Test
    fun theNotesHaveASafeFileNameAndKnowTheSideOfALine() {
        assertEquals("عرض الأسعار Q1 plan.pdf", Notes(Result(title = "عرض الأسعار / Q1: plan"), false, words).fileName)
        assertEquals("Untitled recording.pdf", Notes(Result(), false, words).fileName)
        assertEquals("notes.pdf", Notes(Result(title = "..//.."), false, words).fileName)
        assertTrue(Notes.readsFromRight("تمام.") && Notes.readsFromRight("Omar قال إنه هيراجع الأرقام") && !Notes.readsFromRight("The dock schedule يعني goes out") && !Notes.readsFromRight("0:15"))
        assertEquals(listOf("0:00", "0:59", "12:09", "1:02:03"), listOf(0L, 59_999L, 729_000L, 3_723_000L).map { Notes.clock(it) })
        assertEquals(Triple(0L, 0L, 45L), Notes.spanParts(45_900))
        assertEquals(Triple(0L, 31L, 0L), Notes.spanParts(31 * 60_000L + 20_000))
        assertEquals(Triple(1L, 13L, 0L), Notes.spanParts(72 * 60_000L + 40_000))
    }
}
