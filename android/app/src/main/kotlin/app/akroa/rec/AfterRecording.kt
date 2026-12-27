// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.rec

import android.content.Context

/**
 * Called whenever the set of recordings on the phone changed. The upload queue,
 * the widget and the tile hook in here.
 */
object AfterRecording {
    @Volatile var hook: ((Context) -> Unit)? = null

    fun changed(context: Context) {
        hook?.invoke(context.applicationContext)
    }
}
