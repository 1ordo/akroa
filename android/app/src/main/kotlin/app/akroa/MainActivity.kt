// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import app.akroa.core.Pairing
import app.akroa.quick.AkroaWidget
import app.akroa.rec.TestFlags
import app.akroa.ui.AppRoot
import app.akroa.ui.AkroaTheme
import kotlinx.coroutines.launch

class MainActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        TestFlags.pairFromIntent(this, intent)
        offerPairing(intent)
        // With the app lock on, the screen is also kept out of the recent-apps picture and screenshots.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.CREATED) {
                graph.settings.version.collect {
                    val secure = if (graph.settings.appLock) WindowManager.LayoutParams.FLAG_SECURE else 0
                    window.setFlags(secure, WindowManager.LayoutParams.FLAG_SECURE)
                }
            }
        }
        setContent {
            AkroaTheme {
                AppRoot()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // The widget's tap depends on whether the microphone is allowed, which may have changed.
        AkroaWidget.refresh(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        TestFlags.pairFromIntent(this, intent)
        offerPairing(intent)
    }

    /** A tapped pairing link. It is only offered to the Settings screen, never saved here. */
    private fun offerPairing(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        val pair = intent.dataString?.let(Pairing::parse) ?: return
        graph.pairingOffer.value = pair
        // The same link must not fill the fields again after a rotation.
        intent.data = null
    }
}
