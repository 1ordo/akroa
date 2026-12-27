// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.data

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import app.akroa.R

/**
 * Would this phone's battery management stop a recording with the screen off?
 *
 * Plain Android leaves a microphone foreground service alone. Several makers
 * add their own app killers on top, and each hides the switch in a different
 * place, so the advice names the exact path for the phone in hand.
 */
object Battery {
    enum class Verdict { FINE, MAY_STOP, RESTRICTED }

    data class State(val verdict: Verdict, val saverOn: Boolean, val maker: String, val advice: Int)

    private val AGGRESSIVE = mapOf(
        "samsung" to R.string.battery_samsung,
        "xiaomi" to R.string.battery_xiaomi,
        "redmi" to R.string.battery_xiaomi,
        "poco" to R.string.battery_xiaomi,
        "huawei" to R.string.battery_huawei,
        "honor" to R.string.battery_huawei,
        "oppo" to R.string.battery_oppo,
        "realme" to R.string.battery_oppo,
        "oneplus" to R.string.battery_oneplus,
        "vivo" to R.string.battery_vivo,
        "iqoo" to R.string.battery_vivo,
        "asus" to R.string.battery_asus,
        "tecno" to R.string.battery_transsion,
        "infinix" to R.string.battery_transsion,
        "itel" to R.string.battery_transsion,
    )

    fun check(context: Context): State {
        val pm = context.getSystemService(PowerManager::class.java)
        val am = context.getSystemService(ActivityManager::class.java)
        val maker = Build.MANUFACTURER.orEmpty()
        val key = maker.lowercase()
        val unrestricted = pm.isIgnoringBatteryOptimizations(context.packageName)
        val verdict = when {
            am.isBackgroundRestricted -> Verdict.RESTRICTED
            unrestricted -> Verdict.FINE
            key in AGGRESSIVE -> Verdict.MAY_STOP
            else -> Verdict.FINE
        }
        return State(
            verdict = verdict,
            saverOn = pm.isPowerSaveMode,
            maker = maker.replaceFirstChar { it.uppercase() },
            advice = AGGRESSIVE[key] ?: R.string.battery_stock,
        )
    }

    /** This app's own page in Android's settings, where every maker's path starts or ends. */
    fun appSettings(context: Context): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
}
