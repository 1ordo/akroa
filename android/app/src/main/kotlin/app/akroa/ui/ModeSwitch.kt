// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.akroa.R
import app.akroa.core.Mode

private val TrackShape = RoundedCornerShape(10.dp)
private val ThumbShape = RoundedCornerShape(7.dp)
private const val SLIDE_MS = 220

/**
 * Private or Work, as two halves of one track with a solid thumb under the chosen one. The
 * thumb slides across when the choice changes and takes the colour of the mode: purple for
 * Private, teal for Work. Works before, during and after a recording.
 */
@Composable
fun ModeSwitch(mode: Mode, onChange: (Mode) -> Unit, modifier: Modifier = Modifier) {
    val colors = LocalAkroaColors.current
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val work = mode == Mode.WORK
    // Both start at their target, so nothing moves when the screen first appears.
    val slide by animateFloatAsState(if (work) 1f else 0f, tween(SLIDE_MS, easing = Ease), label = "thumb")
    val thumb by animateColorAsState(if (work) colors.workTint else colors.privateTint, tween(SLIDE_MS), label = "thumbColor")

    Row(
        modifier
            .selectableGroup()
            .width(IntrinsicSize.Max)
            .background(MaterialTheme.colorScheme.surfaceContainer, TrackShape)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, TrackShape)
            .padding(3.dp)
            .drawBehind {
                val half = size.width / 2
                // Private is the first half: on the left, or on the right in Arabic.
                val at = if (rtl) 1f - slide else slide
                val r = 7.dp.toPx()
                drawRoundRect(thumb, Offset(at * half, 0f), Size(half, size.height), CornerRadius(r, r))
            },
    ) {
        Half(Mode.PRIVATE, !work, Modifier.weight(1f)) { onChange(Mode.PRIVATE) }
        Half(Mode.WORK, work, Modifier.weight(1f)) { onChange(Mode.WORK) }
    }
}

@Composable
private fun Half(mode: Mode, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val text by animateColorAsState(
        if (selected) LocalAkroaColors.current.onMode else MaterialTheme.colorScheme.onSurfaceVariant,
        tween(SLIDE_MS),
        label = "halfText",
    )
    Box(
        modifier
            .clip(ThumbShape)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
            .heightIn(min = 44.dp)
            .padding(horizontal = 26.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            stringResource(if (mode == Mode.WORK) R.string.mode_work else R.string.mode_private),
            color = text,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
        )
    }
}
