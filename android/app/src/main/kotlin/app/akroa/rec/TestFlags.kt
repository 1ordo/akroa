// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.rec

import android.content.Context
import android.content.Intent
import app.akroa.BuildConfig
import app.akroa.core.Pairing
import app.akroa.core.ServerAddress
import app.akroa.graph
import app.akroa.sync.SyncScheduler
import java.io.File

/**
 * Switches for the emulator checks. They exist in the debug build only: the release build
 * answers false to every one of them, whatever files are present.
 *
 * A flag is an empty file in the app's private files folder, made with
 * `adb shell run-as <app id> touch files/<name>`.
 */
object TestFlags {
    /**
     * The emulator's sound card stops delivering when its screen turns off, and Android fills
     * in pure zeros. The app rightly stops on that. With this flag it keeps writing, so the
     * check can show that the service itself survives a dark screen.
     */
    fun keepZeros(context: Context): Boolean = flag(context, "test_keep_zeros")

    /**
     * The same sound card stalls for good a few minutes into a recording, so the emulator
     * cannot play a sound after five quiet minutes. With this flag the quiet period is 20
     * seconds, which lets a check show the end, the wait and the linked new recording.
     * The five minutes themselves are covered by the unit tests, which count fed-in sound.
     */
    fun silenceMs(context: Context): Long? = if (flag(context, "test_short_silence")) 20_000L else null

    /**
     * The emulator checks record a few seconds at a time, as Private, and expect each one to
     * be kept and sent. With this flag the two keep rules are off: no shortest length, and
     * Private recordings go up. The rules themselves are covered by the unit tests.
     */
    fun keepAll(context: Context): Boolean = flag(context, "test_keep_all")

    /**
     * Points the debug build at a server without the Settings screen:
     *
     *   adb shell "am start -n <app id>/app.akroa.MainActivity \\
     *       --es akroa_pair 'akroa://pair?url=http://10.0.2.2:8795&token=test-token'"
     *
     * `--ez akroa_wifi_only false` changes the Wi-Fi rule the same way, and
     * `--ez akroa_unpair true` removes the server again.
     */
    fun pairFromIntent(context: Context, intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        val settings = context.graph.settings
        var changed = false
        intent.getStringExtra("akroa_pair")?.let(Pairing::parse)?.let { pair ->
            val ok = ServerAddress.check(pair.url, allowCleartext = true) as? ServerAddress.Check.Ok ?: return@let
            settings.serverUrl = ok.url
            settings.token = pair.token
            changed = true
        }
        if (intent.getBooleanExtra("akroa_unpair", false)) {
            settings.serverUrl = null
            settings.token = null
            changed = true
        }
        if (intent.hasExtra("akroa_wifi_only")) {
            settings.wifiOnly = intent.getBooleanExtra("akroa_wifi_only", true)
            changed = true
        }
        if (changed) SyncScheduler.kick(context, replace = true)
    }

    private fun flag(context: Context, name: String): Boolean =
        BuildConfig.DEBUG && File(context.filesDir, name).exists()
}
