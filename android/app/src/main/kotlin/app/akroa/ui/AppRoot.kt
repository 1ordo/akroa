// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.akroa.data.AppLock
import app.akroa.graph

private const val ONBOARDING = "onboarding"
private const val HOME = "home"
private const val RECORDINGS = "recordings"
private const val SETTINGS = "settings"
private const val RECORDING = "recording"

@Composable
fun AppRoot() {
    val graph = LocalContext.current.graph
    var screen by rememberSaveable { mutableStateOf(if (graph.settings.onboardingDone) HOME else ONBOARDING) }
    // Settings opened from the list goes back to the list.
    var settingsFrom by rememberSaveable { mutableStateOf(HOME) }
    // The recording that is open, and the line search found in it, if it was opened from there.
    var reading by rememberSaveable { mutableStateOf<String?>(null) }
    var readingLine by rememberSaveable { mutableStateOf<Int?>(null) }
    val locked by AppLock.locked.collectAsStateWithLifecycle()
    // A tapped pairing link opens Settings, where the fields wait to be checked and saved.
    val pairingOffer by graph.pairingOffer.collectAsStateWithLifecycle()
    LaunchedEffect(pairingOffer, screen) {
        if (pairingOffer != null && screen != ONBOARDING && screen != SETTINGS) {
            settingsFrom = HOME
            screen = SETTINGS
        }
    }

    if (locked && screen != ONBOARDING) {
        LockScreen()
        return
    }

    BackHandler(enabled = screen == RECORDINGS || screen == SETTINGS || screen == RECORDING) {
        screen = when (screen) {
            SETTINGS -> settingsFrom
            RECORDING -> RECORDINGS
            else -> HOME
        }
    }

    AnimatedContent(
        targetState = screen,
        // A brief fade, nothing sliding. The first screen is simply there.
        transitionSpec = { fade() },
        label = "screen",
    ) { s ->
        when (s) {
            ONBOARDING -> Onboarding(onDone = {
                graph.settings.onboardingDone = true
                screen = HOME
            })
            RECORDING -> RecordingPage(id = reading.orEmpty(), line = readingLine, onBack = { screen = RECORDINGS })
            RECORDINGS -> Recordings(
                onBack = { screen = HOME },
                onRead = { id, line ->
                    reading = id
                    readingLine = line
                    screen = RECORDING
                },
                onOpenSettings = {
                    settingsFrom = RECORDINGS
                    screen = SETTINGS
                },
            )
            SETTINGS -> Settings(onBack = { screen = settingsFrom })
            else -> Home(
                onOpenRecordings = { screen = RECORDINGS },
                onOpenSettings = {
                    settingsFrom = HOME
                    screen = SETTINGS
                },
            )
        }
    }
}
