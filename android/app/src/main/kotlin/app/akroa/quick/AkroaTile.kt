// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.quick

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import app.akroa.MainActivity
import app.akroa.R
import app.akroa.rec.RecState
import app.akroa.rec.RecorderBus
import app.akroa.rec.RecorderService

/**
 * The quick settings tile. While recording, a tap stops. Otherwise a tap opens the app.
 *
 * A tile cannot start the microphone by itself. Tested on Android 15: with the app off
 * screen, startForegroundService() is accepted, and then startForeground() with type
 * "microphone" throws a SecurityException, because a tile tap is not one of the cases in
 * which Android gives a service the microphone. tests/emulator/tile_test.sh repeats this.
 */
class AkroaTile : TileService() {
    override fun onStartListening() = render()

    override fun onClick() {
        if (RecorderBus.state.value is RecState.Active) {
            RecorderService.stop(this)
            return
        }
        if (isLocked) unlockAndRun { openApp() } else openApp()
    }

    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 20, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
            startActivityAndCollapse(intent)
        }
    }

    private fun render() {
        val tile = qsTile ?: return
        val active = RecorderBus.state.value is RecState.Active
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.app_name)
        val line = getString(if (active) R.string.tile_recording else R.string.tile_idle)
        tile.subtitle = line
        // Read out what a tap does: with nothing recording it opens the app, it does not record.
        tile.contentDescription = getString(R.string.app_name) + ", " + line
        tile.updateTile()
    }

    companion object {
        fun refresh(context: Context) {
            try {
                requestListeningState(context, ComponentName(context, AkroaTile::class.java))
            } catch (_: Exception) {
                // The tile was never added.
            }
        }
    }
}
