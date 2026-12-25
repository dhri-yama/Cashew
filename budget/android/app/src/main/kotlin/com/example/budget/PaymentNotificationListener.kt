package com.budget.tracker_app

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationManagerCompat

/**
 * Hands payment notifications to the same code as bank messages, for wallets that
 * don't send any. Android shows it every notification, but anything that isn't
 * from an app the user picked is ignored.
 */
class PaymentNotificationListener : NotificationListenerService() {
    /** Apps often post the same notification again */
    private val handled = ArrayDeque<String>()

    override fun onNotificationPosted(posted: StatusBarNotification?) {
        val app = posted?.packageName ?: return
        if (!BankMessages.isEnabled(this) || app !in pickedApps(this)) return
        val notification = posted.notification ?: return
        val unwanted = Notification.FLAG_GROUP_SUMMARY or Notification.FLAG_ONGOING_EVENT
        if (notification.flags and unwanted != 0) return

        val extras = notification.extras ?: return
        val text = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_TEXT)
        val body = listOfNotNull(extras.getCharSequence(Notification.EXTRA_TITLE), text)
            .map { it.toString().trim() }
            .filter { it.isNotEmpty() }
            .distinct()
            .joinToString("\n")
        if (body.none { it.isDigit() }) return

        val identity = posted.key + body
        if (identity in handled) return
        handled.addLast(identity)
        if (handled.size > 50) handled.removeFirst()
        BankMessages.deliver(this, SENDER_PREFIX + app, body, System.currentTimeMillis())
    }

    companion object {
        const val SENDER_PREFIX = "app:"

        /** Also listed under <queries> in the manifest, to see if they're installed */
        private val supportedApps = listOf(
            "in.amazon.mShop.android.shopping",
            "net.one97.paytm",
            "com.phonepe.app",
            "com.mobikwik_new"
        )

        private fun preferences(context: Context) =
            context.getSharedPreferences("bank_messages", Context.MODE_PRIVATE)

        fun pickedApps(context: Context): Set<String> =
            preferences(context).getStringSet("notificationApps", null) ?: setOf()

        fun setPickedApps(context: Context, apps: List<String>) =
            preferences(context).edit().putStringSet("notificationApps", apps.toSet()).apply()

        fun hasAccess(context: Context) =
            context.packageName in NotificationManagerCompat.getEnabledListenerPackages(context)

        fun openAccessSettings(context: Context) {
            val listener = ComponentName(context, PaymentNotificationListener::class.java)
            val intent = if (Build.VERSION.SDK_INT >= 30)
                Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                    Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                    listener.flattenToString()
                )
            else Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
            context.startActivity(intent)
        }

        /** The supported apps on this phone, with the name that the user knows */
        fun installedApps(context: Context): List<Map<String, String>> =
            supportedApps.mapNotNull { app ->
                try {
                    val info = context.packageManager.getApplicationInfo(app, 0)
                    mapOf(
                        "package" to app,
                        "name" to context.packageManager.getApplicationLabel(info).toString()
                    )
                } catch (e: Exception) {
                    null
                }
            }
    }
}
