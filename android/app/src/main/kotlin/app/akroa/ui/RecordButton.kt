// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.akroa.R
import app.akroa.rec.RecorderBus

/**
 * The one button.
 *
 * A disc in the card colour with a hairline. Idle it holds a dot in the accent colour. While
 * recording the dot is a stop square, the hairline takes the accent, and a short bar under the
 * square shows how loud the room is, so it is clear the microphone hears something. The only
 * motion is the dot squaring off and the bar following the sound. The change starts the
 * instant the finger lifts; the microphone catches up a fraction of a second later.
 */
@Composable
fun RecordButton(
    active: Boolean,
    waiting: Boolean,
    stateText: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    size: Dp = 208.dp,
) {
    val accent = LocalAkroaColors.current.record
    val disc = MaterialTheme.colorScheme.surfaceContainer
    val discPressed = MaterialTheme.colorScheme.surfaceVariant
    val rim = MaterialTheme.colorScheme.outlineVariant
    val focusRing = MaterialTheme.colorScheme.onSurface
    val haptics = LocalHapticFeedback.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val focused by interaction.collectIsFocusedAsState()

    val level by RecorderBus.level.collectAsStateWithLifecycle()
    val morph by animateFloatAsState(if (active) 1f else 0f, tween(200, easing = Ease), label = "morph")
    val voice by animateFloatAsState(if (active && !waiting) level else 0f, tween(140), label = "voice")

    val label = stringResource(if (active) R.string.action_stop else R.string.action_start)

    Box(
        modifier
            .size(size)
            .semantics(mergeDescendants = true) {
                role = Role.Button
                contentDescription = label
                stateDescription = stateText
            }
            .clickable(interactionSource = interaction, indication = null) {
                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                onClick()
            },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val r = this.size.minDimension / 2
            val core = r - 6.dp.toPx()

            // The disc. A press darkens it; nothing grows or shrinks.
            drawCircle(if (pressed) discPressed else disc, radius = core)
            drawCircle(if (active) accent else rim, radius = core, style = Stroke(1.5.dp.toPx()))
            if (focused) drawCircle(focusRing, radius = core + 4.dp.toPx(), style = Stroke(2.dp.toPx()))

            // In the middle: a dot to start, a square to stop.
            val half = lerp(core * 0.30f, core * 0.24f, morph)
            val corner = lerp(half, half * 0.22f, morph)
            drawRoundRect(
                color = accent,
                topLeft = Offset(center.x - half, center.y - half),
                size = Size(half * 2, half * 2),
                cornerRadius = CornerRadius(corner, corner),
            )

            // The sound in the room, as a bar.
            if (active) {
                val w = core * 0.62f
                val h = 3.dp.toPx()
                val top = center.y + core * 0.56f
                val round = CornerRadius(h / 2, h / 2)
                drawRoundRect(rim, Offset(center.x - w / 2, top), Size(w, h), round)
                // Drawn from the middle outwards, so it reads the same in Arabic.
                val fill = w * voice.coerceIn(0f, 1f)
                if (fill > 0f) drawRoundRect(accent, Offset(center.x - fill / 2, top), Size(fill, h), round)
            }
        }
    }
}
