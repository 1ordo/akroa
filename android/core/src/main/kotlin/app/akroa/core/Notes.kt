// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import java.util.Locale

/**
 * A recording's notes as something to take elsewhere: the title, when it was, the points, and the
 * transcript when asked for. The same words and order as the server's Export and the iPhone's.
 *
 * The words that depend on the language of the phone come in from the app, so this stays plain Kotlin.
 */
class Notes(result: Result, transcript: Boolean, private val words: Words) {
    /** What the app says in the phone's language. `day` is the date and the time of day, already written out. */
    class Words(
        val untitled: String,
        val points: String,
        val transcript: String,
        val lineFailed: String,
        val day: String,
        /** How long it was as a clock, 31:00, and in words, 31 min. */
        val length: String,
        val span: String,
        val voices: (Int) -> String,
    )

    class Point(val text: String, val company: String?)

    /** `opens` is true where a turn opens: somebody else spoke before, or the same voice comes back after a long silence. */
    class Line(val at: String, val speaker: String, val text: String, val opens: Boolean)

    val title: String = result.title?.takeIf { it.isNotBlank() } ?: words.untitled
    val whenText: String = listOf(words.day, words.length).filter { it.isNotBlank() }.joinToString(" · ")

    /** On paper the length is in words: 31:00 beside 10:00 reads as a second time. */
    val whenOnPaper: String = listOf(words.day, words.span).filter { it.isNotBlank() }.joinToString(" · ")
    val points: List<Point> = result.points.map { Point(oneLine(it.text), it.company) }
    val lines: List<Line> = if (!transcript) emptyList() else result.lines.mapIndexed { index, line ->
        val before = result.lines.getOrNull(index - 1)
        val opens = before == null || before.speaker != line.speaker || line.startMs - before.startMs > Turns.PAUSE_MS
        Line(clock(line.startMs), line.speaker, if (line.failed) words.lineFailed else oneLine(line.text), opens)
    }

    /** Who spoke, in the order they first did. Voices nobody named are only counted. */
    val heard: String = result.lines.map { it.speaker }.distinct().let { names ->
        when {
            names.isEmpty() -> ""
            names.all { UNNAMED.matches(it) } -> words.voices(names.size)
            else -> names.joinToString(", ")
        }
    }

    /** Plain text that reads well pasted into a chat or a mail. */
    val text: String
        get() = buildList {
            add(title)
            add(whenText)
            if (points.isNotEmpty()) {
                add("")
                add(words.points)
                points.forEachIndexed { index, point -> add("${index + 1}. ${point.text}" + (point.company?.let { " ($it)" } ?: "")) }
            }
            if (lines.isNotEmpty()) {
                add("")
                add(words.transcript)
                lines.forEach { add("[${it.at}] ${it.speaker}: ${it.text}") }
            }
        }.joinToString("\n") + "\n"

    /** A name for the file that every file system takes. */
    val fileName: String
        get() = oneLine(title.replace(UNSAFE, " ")).trim('.', ' ').take(80).trim().ifEmpty { "notes" } + ".pdf"

    companion object {
        private val UNNAMED = Regex("Speaker( \\d+)?")
        private val UNSAFE = Regex("[\\u0000-\\u001f/\\\\:?%*|\"<>]+")

        private fun oneLine(text: String): String = text.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")

        /** 0:15, 12:09, 1:02:03. The same as the server's page and the iPhone's. */
        fun clock(ms: Long): String {
            val s = maxOf(0, ms) / 1000
            // Always in the same digits as the server's page, whatever the language of the phone.
            return if (s >= 3600) "%d:%02d:%02d".format(Locale.ROOT, s / 3600, s % 3600 / 60, s % 60) else "%d:%02d".format(Locale.ROOT, s / 60, s % 60)
        }

        /** The length rounded for words: whole seconds under a minute, else hours and whole minutes. */
        fun spanParts(ms: Long): Triple<Long, Long, Long> {
            val s = maxOf(0, ms) / 1000
            if (s < 60) return Triple(0, 0, s)
            val minutes = (s + 30) / 60
            return Triple(minutes / 60, minutes % 60, 0)
        }

        /**
         * True when a line reads from the right: it has more Arabic or Hebrew letters than Latin ones.
         * The first word does not decide it, since Arabic speech often opens with an English name or word.
         */
        fun readsFromRight(text: String): Boolean {
            var right = 0
            var left = 0
            for (c in text) {
                when (c.code) {
                    in 0x0590..0x08FF, in 0xFB1D..0xFDFF, in 0xFE70..0xFEFF -> right++
                    in 0x41..0x5A, in 0x61..0x7A, in 0xC0..0x24F -> left++
                }
            }
            return right > left
        }
    }
}
