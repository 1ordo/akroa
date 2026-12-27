// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.quick

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.view.View
import android.widget.RemoteViews
import app.akroa.R
import app.akroa.rec.Notifications
import app.akroa.rec.RecState
import app.akroa.rec.RecorderBus

/** The home screen widget: the same one button, with the timer while it records. */
class AkroaWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        manager.updateAppWidget(ids, views(context))
    }

    companion object {
        private fun component(context: Context) = ComponentName(context, AkroaWidget::class.java)

        fun isPlaced(context: Context): Boolean =
            AppWidgetManager.getInstance(context).getAppWidgetIds(component(context)).isNotEmpty()

        /** Redraws every copy of the widget from what the recorder is doing now. */
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            val ids = manager.getAppWidgetIds(component(context))
            if (ids.isNotEmpty()) manager.updateAppWidget(ids, views(context))
        }

        /** Asks the home screen to place the widget. Returns false where the home screen cannot. */
        fun requestPin(context: Context): Boolean {
            val manager = AppWidgetManager.getInstance(context) ?: return false
            if (!manager.isRequestPinAppWidgetSupported) return false
            return manager.requestPinAppWidget(component(context), null, null)
        }

        private fun views(context: Context): RemoteViews {
            val v = RemoteViews(context.packageName, R.layout.widget_akroa)
            val active = RecorderBus.state.value as? RecState.Active
            if (active == null) {
                v.setImageViewResource(R.id.widget_button, R.drawable.widget_btn_idle)
                v.setViewVisibility(R.id.widget_timer, View.GONE)
                v.setViewVisibility(R.id.widget_title, View.VISIBLE)
                v.setTextViewText(R.id.widget_title, context.getString(R.string.widget_record))
                v.setTextViewText(R.id.widget_sub, context.getString(R.string.widget_tap_start))
                v.setContentDescription(R.id.widget_root, context.getString(R.string.action_start))
                v.setOnClickPendingIntent(R.id.widget_root, ToggleActivity.pending(context, ToggleActivity.ACTION_START))
            } else {
                v.setImageViewResource(R.id.widget_button, R.drawable.widget_btn_rec)
                v.setViewVisibility(R.id.widget_title, View.GONE)
                v.setViewVisibility(R.id.widget_timer, View.VISIBLE)
                v.setChronometer(R.id.widget_timer, active.startedElapsed, null, true)
                // The red square and the running time already say "recording". The line under it says how.
                v.setTextViewText(R.id.widget_sub, Notifications.modeName(context, active.mode))
                v.setContentDescription(R.id.widget_root, context.getString(R.string.action_stop))
                v.setOnClickPendingIntent(R.id.widget_root, ToggleActivity.pending(context, ToggleActivity.ACTION_STOP))
            }
            return v
        }
    }
}
