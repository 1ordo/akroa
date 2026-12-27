// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import android.content.Context
import android.content.ContextWrapper
import androidx.annotation.DrawableRes
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.fragment.app.FragmentActivity
import app.akroa.R
import app.akroa.core.Mode

/** Cards: 12 dp with a hairline. */
val CardShape = RoundedCornerShape(12.dp)

/** Buttons: 8 dp. Fields take 10 dp from the theme. */
val ButtonShape = RoundedCornerShape(8.dp)

/** Tags are small pills. */
val TagShape = RoundedCornerShape(50)

/** The curve every move uses: quick to start, soft to stop. The web pages use the same one. */
val Ease = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ScreenBar(title: String, onBack: () -> Unit, actions: @Composable RowScope.() -> Unit = {}) {
    TopAppBar(
        title = { Text(title) },
        navigationIcon = {
            IconButton(onClick = onBack) {
                Icon(painterResource(R.drawable.ic_back), contentDescription = stringResource(R.string.back))
            }
        },
        actions = actions,
        colors = TopAppBarDefaults.topAppBarColors(
            containerColor = MaterialTheme.colorScheme.background,
            scrolledContainerColor = MaterialTheme.colorScheme.background,
        ),
    )
}

/** One thing replaces another with no motion at all, size included. */
fun still(): ContentTransform = ContentTransform(EnterTransition.None, ExitTransition.None, sizeTransform = null)

/**
 * One screen or line replaces another with a brief fade. The size is not animated, so nothing
 * around it drifts. Android's "Remove animations" setting turns the fade off.
 */
fun fade(): ContentTransform =
    ContentTransform(fadeIn(tween(140, delayMillis = 40)), fadeOut(tween(80)), sizeTransform = null)

/** The mark, an A with a dot, in the accent colour unless told otherwise. */
@Composable
fun Mark(modifier: Modifier = Modifier, tint: Color = LocalAkroaColors.current.record) {
    Icon(painterResource(R.drawable.ic_mark), contentDescription = null, tint = tint, modifier = modifier)
}

/** An icon on a small bordered tile, as the mark sits on the web sign-in page. */
@Composable
fun IconTile(
    @DrawableRes icon: Int,
    modifier: Modifier = Modifier,
    tint: Color = MaterialTheme.colorScheme.onSurface,
    size: Dp = 56.dp,
) {
    Box(
        modifier
            .size(size)
            .background(MaterialTheme.colorScheme.surfaceContainer, CardShape)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, CardShape),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(size * 0.46f))
    }
}

/** A small pill with a word in it. */
@Composable
fun Tag(text: String, color: Color, container: Color, modifier: Modifier = Modifier) {
    Text(
        text,
        color = color,
        style = MaterialTheme.typography.labelSmall,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.sp,
        maxLines = 1,
        modifier = modifier.background(container, TagShape).padding(horizontal = 9.dp, vertical = 3.dp),
    )
}

/** Private in purple, Work in teal, as on the web pages. */
@Composable
fun ModeTag(mode: Mode, modifier: Modifier = Modifier) {
    val colors = LocalAkroaColors.current
    val work = mode == Mode.WORK
    Tag(
        stringResource(if (work) R.string.mode_work else R.string.mode_private),
        color = if (work) colors.workTint else colors.privateTint,
        container = if (work) colors.workContainer else colors.privateContainer,
        modifier = modifier,
    )
}

/** The small capital label above a group. */
@Composable
fun Label(text: String, modifier: Modifier = Modifier) {
    // Scripts without capitals, Arabic among them, get a larger size in place of the capitals.
    val capitals = text.uppercase()
    val cased = capitals != text.lowercase()
    Text(
        capitals,
        style = if (cased) MaterialTheme.typography.labelMedium else MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = if (cased) 0.9.sp else 0.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        // Read out as written, not as capitals.
        modifier = modifier.semantics {
            heading()
            contentDescription = text
        },
    )
}

/** A titled group of settings on one card. */
@Composable
fun Section(title: String, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.fillMaxWidth()) {
        Label(title, Modifier.padding(start = 4.dp, bottom = 8.dp))
        Surface(
            shape = CardShape,
            color = MaterialTheme.colorScheme.surfaceContainer,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(Modifier.padding(16.dp), content = content)
        }
    }
}

fun Context.findActivity(): FragmentActivity? {
    var c: Context? = this
    while (c is ContextWrapper) {
        if (c is FragmentActivity) return c
        c = c.baseContext
    }
    return null
}
