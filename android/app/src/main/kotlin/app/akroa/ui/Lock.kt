// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.akroa.R
import app.akroa.data.AppLock

/** Shown in place of every screen while the app lock is closed. */
@Composable
fun LockScreen() {
    val context = LocalContext.current
    val activity = context.findActivity()
    val title = stringResource(R.string.lock_prompt_title)
    val subtitle = stringResource(R.string.lock_prompt_sub)
    val unlock = {
        when {
            // The phone's own screen lock was removed, so there is nothing left to ask for.
            !AppLock.available(context) -> AppLock.locked.value = false
            activity != null -> AppLock.prompt(activity, title, subtitle) { }
        }
    }
    LaunchedEffect(Unit) { unlock() }

    Column(
        Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .safeDrawingPadding()
            .padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        IconTile(R.drawable.ic_lock)
        Spacer(Modifier.height(20.dp))
        Text(stringResource(R.string.lock_title), style = MaterialTheme.typography.headlineMedium)
        Spacer(Modifier.height(8.dp))
        Text(
            stringResource(R.string.lock_body),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(32.dp))
        Button(shape = ButtonShape, onClick = unlock, modifier = Modifier.heightIn(min = 52.dp).widthIn(min = 200.dp)) {
            Text(stringResource(R.string.lock_unlock))
        }
    }
}
