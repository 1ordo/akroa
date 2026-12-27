// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.data

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.icu.text.MeasureFormat
import android.icu.util.Measure
import android.icu.util.MeasureUnit
import android.text.Layout
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.format.DateUtils
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.view.View
import androidx.core.content.FileProvider
import androidx.core.graphics.withTranslation
import app.akroa.R
import app.akroa.core.Notes
import app.akroa.core.Result
import java.io.File
import java.io.OutputStream

/**
 * Takes a recording's notes out of the app: as text for the share sheet, and as a PDF.
 *
 * The PDF is a file in the app's cache, handed to the app the owner picks. It is removed at the
 * next export and when the app starts, so notes of a recording do not pile up on the phone.
 */
object NotesExport {
    private const val FOLDER = "exports"

    /** The words of the notes in the phone's language. */
    fun notes(context: Context, result: Result, startedAt: Long?, lengthMs: Long, transcript: Boolean): Notes {
        val day = startedAt?.let {
            DateUtils.formatDateTime(context, it, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_WEEKDAY or DateUtils.FORMAT_SHOW_YEAR) +
                " · " + DateUtils.formatDateTime(context, it, DateUtils.FORMAT_SHOW_TIME)
        }.orEmpty()
        val locale = context.resources.configuration.locales[0]
        val (hours, minutes, seconds) = Notes.spanParts(lengthMs)
        val parts = listOfNotNull(
            Measure(hours, MeasureUnit.HOUR).takeIf { hours > 0 },
            Measure(minutes, MeasureUnit.MINUTE).takeIf { minutes > 0 },
            Measure(seconds, MeasureUnit.SECOND).takeIf { hours == 0L && minutes == 0L },
        )
        return Notes(
            result, transcript,
            Notes.Words(
                untitled = context.getString(R.string.untitled),
                points = context.getString(R.string.points_title),
                transcript = context.getString(R.string.transcript_title),
                lineFailed = context.getString(R.string.line_failed),
                day = day,
                length = if (lengthMs > 0) Notes.clock(lengthMs) else "",
                span = if (lengthMs > 0) MeasureFormat.getInstance(locale, MeasureFormat.FormatWidth.SHORT).formatMeasures(*parts.toTypedArray()) else "",
                voices = { context.resources.getQuantityString(R.plurals.n_voices, it, it) },
            ),
        )
    }

    fun shareText(context: Context, notes: Notes) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, notes.title).putExtra(Intent.EXTRA_TEXT, notes.text)
        context.startActivity(Intent.createChooser(send, null))
    }

    /** Writes the PDF. Not for the main thread. */
    fun pdf(context: Context, notes: Notes): File {
        clear(context)
        val file = File(File(context.cacheDir, FOLDER).apply { mkdirs() }, notes.fileName)
        file.outputStream().use { write(context, notes, it) }
        return file
    }

    fun sharePdf(context: Context, file: File, title: String) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        val send = Intent(Intent.ACTION_SEND).setType("application/pdf").putExtra(Intent.EXTRA_STREAM, uri).putExtra(Intent.EXTRA_SUBJECT, title)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        send.clipData = ClipData.newRawUri(title, uri)
        context.startActivity(Intent.createChooser(send, null))
    }

    fun clear(context: Context) {
        File(context.cacheDir, FOLDER).deleteRecursively()
    }

    /**
     * A4 pages laid out like the server's page to print: a header, the points, and the transcript in three
     * columns, when, who and what, with a name only where a turn opens. An Arabic line starts from the right
     * of its column and is drawn a little larger, since its letters are smaller at the same size.
     */
    fun write(context: Context, notes: Notes, out: OutputStream) {
        val paper = Paper(context.resources.configuration.layoutDirection == View.LAYOUT_DIRECTION_RTL, context.getString(R.string.app_name))
        paper.row(listOf(Paper.cell(notes.title, 20f, bold = 700, leading = 1.12f)), below = 0f)
        paper.row(listOf(Paper.cell(notes.whenOnPaper, 9.5f, color = Paper.SOFT)), below = 3f)
        if (notes.heard.isNotEmpty()) {
            paper.row(listOf(Paper.cell(context.getString(R.string.notes_heard), 9f, color = Paper.QUIET, width = 58f), Paper.cell(notes.heard, 9f)), below = 7f)
        }
        paper.rule(below = 10f)
        if (notes.points.isNotEmpty()) {
            paper.heading(context.getString(R.string.points_title))
            notes.points.forEachIndexed { index, point ->
                val said = SpannableStringBuilder(point.text)
                point.company?.let {
                    val from = said.length
                    said.append("  ·\u00A0" + it.replace(' ', '\u00A0'))
                    said.setSpan(AbsoluteSizeSpan(9), from, said.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    said.setSpan(ForegroundColorSpan(Paper.QUIET), from, said.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                val right = Notes.readsFromRight(point.text)
                paper.row(
                    listOf(Paper.cell("${index + 1}.", 10.5f, color = Paper.QUIET, width = 20f, rtl = right), Paper.cell(said, Paper.body(point.text), rtl = right)),
                    below = 4f, flip = right,
                )
            }
        }
        if (notes.lines.isNotEmpty()) {
            paper.heading(context.getString(R.string.transcript_title))
            notes.lines.forEach { line ->
                paper.row(
                    listOf(
                        Paper.cell(line.at, 8.5f, color = Paper.FAINT, width = 36f, rise = 2.2f, rtl = false),
                        Paper.cell(if (line.opens) line.speaker else "", 9.5f, bold = 600, width = 92f, rise = 1f),
                        Paper.cell(line.text, Paper.body(line.text)),
                    ),
                    below = if (line.opens) 7f else 2f,
                )
            }
        }
        paper.write(out)
    }
}

/**
 * Rows of text placed on A4 pages. Everything is measured first, so a row is never cut by the end of a
 * page, and the number of pages is known before the first one is drawn. Sizes are in points.
 */
private class Paper(private val mirrored: Boolean, private val name: String) {
    class Cell(val text: CharSequence, val paint: TextPaint, val width: Float?, val rtl: Boolean, val rise: Float, val leading: Float)

    private class Mark(var top: Float, val height: Float, val heading: Boolean, val draw: (Canvas, Float) -> Unit)

    private val pages = mutableListOf(mutableListOf<Mark>())
    private var y = EDGE

    private fun place(height: Float, below: Float, heading: Boolean = false, draw: (Canvas, Float) -> Unit) {
        var top = y + if (y == EDGE) 0f else below
        if (top + height > HEIGHT - EDGE && y > EDGE) {
            // A heading goes to the next page together with the first row under it.
            val held = pages.last().lastOrNull()?.takeIf { it.heading }?.also { pages.last().removeAt(pages.last().lastIndex) }
            pages.add(mutableListOf())
            top = EDGE
            if (held != null) {
                held.top = top
                top += held.height + below
                pages.last().add(held)
            }
        }
        pages.last().add(Mark(top, height, heading, draw))
        y = top + height
    }

    /** Cells side by side. A cell with no width takes what is left. A flipped row starts from the right. */
    fun row(cells: List<Cell>, below: Float, flip: Boolean? = null, heading: Boolean = false) {
        val fixed = cells.mapNotNull { it.width }.sum()
        val widths = cells.map { it.width ?: (WIDTH - 2 * SIDE - fixed + GAP) }
        val layouts = cells.mapIndexed { index, cell ->
            if (cell.text.isEmpty()) null else StaticLayout.Builder.obtain(cell.text, 0, cell.text.length, cell.paint, (widths[index] - GAP).toInt())
                .setAlignment(Layout.Alignment.ALIGN_NORMAL)
                .setTextDirection(if (cell.rtl) TextDirectionHeuristics.RTL else TextDirectionHeuristics.LTR)
                .setLineSpacing(0f, cell.leading)
                .setIncludePad(false)
                .build()
        }
        val height = layouts.mapIndexed { index, layout -> if (layout == null) 0f else layout.height + cells[index].rise }.maxOrNull() ?: 0f
        val right = flip ?: mirrored
        place(height, below, heading) { canvas, top ->
            var x = if (right) WIDTH - SIDE else SIDE
            layouts.forEachIndexed { index, layout ->
                val width = widths[index]
                if (layout != null) {
                    canvas.withTranslation(if (right) x - width + GAP else x, top + cells[index].rise) { layout.draw(this) }
                }
                x += if (right) -width else width
            }
        }
    }

    fun rule(below: Float) {
        val ink = Paint().apply { color = INK }
        place(1.5f, below) { canvas, top -> canvas.drawRect(SIDE, top, WIDTH - SIDE, top + 1.5f, ink) }
    }

    fun heading(text: String) {
        val right = Notes.readsFromRight(text)
        row(listOf(cell(text.uppercase(), 8f, bold = 600, color = QUIET, leading = 1.9f, spacing = if (right) 0f else 0.11f)), below = 16f, heading = true)
    }

    fun write(out: OutputStream) {
        val margin = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 8.5f; color = 0xFF8C8C8C.toInt() }
        val document = PdfDocument()
        try {
            pages.forEachIndexed { index, marks ->
                val page = document.startPage(PdfDocument.PageInfo.Builder(WIDTH.toInt(), HEIGHT.toInt(), index + 1).create())
                val canvas = page.canvas
                marks.forEach { it.draw(canvas, it.top) }
                val number = "${index + 1} / ${pages.size}"
                canvas.drawText(name, if (mirrored) WIDTH - SIDE - margin.measureText(name) else SIDE, 34f, margin)
                canvas.drawText(number, if (mirrored) SIDE else WIDTH - SIDE - margin.measureText(number), HEIGHT - 28f, margin)
                document.finishPage(page)
            }
            document.writeTo(out)
        } finally {
            document.close()
        }
    }

    companion object {
        const val WIDTH = 595f
        const val HEIGHT = 842f
        const val SIDE = 46f
        const val EDGE = 52f

        /** The space between two columns, kept free at the far end of each cell. */
        const val GAP = 6f
        const val INK = 0xFF121212.toInt()
        const val SOFT = 0xFF454545.toInt()
        const val QUIET = 0xFF666666.toInt()
        const val FAINT = 0xFF787878.toInt()

        /** Arabic letters are drawn smaller than Latin ones at the same size. */
        fun body(text: String): Float = if (Notes.readsFromRight(text)) 11.5f else 10.5f

        /** `rise` moves a small text down so that it sits on the line of the larger text beside it. */
        fun cell(
            text: CharSequence, size: Float, bold: Int = 400, color: Int = INK, width: Float? = null,
            rtl: Boolean = Notes.readsFromRight(text.toString()), rise: Float = 0f, leading: Float = 1.3f, spacing: Float = 0f,
        ): Cell {
            val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                textSize = size
                this.color = color
                typeface = Typeface.create(Typeface.DEFAULT, bold, false)
                letterSpacing = spacing
                // On paper a letter keeps its true width. Fitting it to screen pixels closes up the words.
                isLinearText = true
                isSubpixelText = true
                hinting = Paint.HINTING_OFF
            }
            return Cell(text, paint, width, rtl, rise, leading)
        }
    }
}
