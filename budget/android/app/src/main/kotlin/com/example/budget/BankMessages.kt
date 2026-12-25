package com.budget.tracker_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Hands bank SMS alerts to lib/struct/bankMessages/bankMessageService.dart */
object BankMessages {
    const val CHANNEL = "com.budget.tracker_app/bankMessages"

    /** The running app's channel, null while the app is closed. Main thread only. */
    var appChannel: MethodChannel? = null

    private fun preferences(context: Context) =
        context.getSharedPreferences("bank_messages", Context.MODE_PRIVATE)

    fun isEnabled(context: Context) = preferences(context).getBoolean("enabled", false)

    fun setEnabled(context: Context, enabled: Boolean) =
        preferences(context).edit().putBoolean("enabled", enabled).apply()

    fun readInbox(context: Context, since: Long): List<Map<String, Any?>> {
        val messages = mutableListOf<Map<String, Any?>>()
        context.contentResolver.query(
            Uri.parse("content://sms/inbox"),
            arrayOf(Telephony.Sms.ADDRESS, Telephony.Sms.BODY, Telephony.Sms.DATE),
            "${Telephony.Sms.DATE} >= ?",
            arrayOf(since.toString()),
            "${Telephony.Sms.DATE} ASC"
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                messages.add(
                    mapOf(
                        "sender" to cursor.getString(0),
                        "body" to cursor.getString(1),
                        "date" to cursor.getLong(2)
                    )
                )
            }
        }
        return messages
    }
}

class BankMessageReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!BankMessages.isEnabled(context)) return

        // Long messages arrive in parts. The inbox stores the time of arrival,
        // so use that here too instead of the network's timestamp.
        val now = System.currentTimeMillis()
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
            .orEmpty()
            .filterNotNull()
            .groupBy { it.originatingAddress ?: "" }
            .map { (sender, parts) ->
                mapOf(
                    "sender" to sender,
                    "body" to parts.joinToString("") { it.messageBody ?: "" },
                    "date" to now
                )
            }
        if (messages.isEmpty()) return

        val appChannel = BankMessages.appChannel
        if (appChannel != null) {
            appChannel.invokeMethod("onMessages", messages)
        } else {
            runInBackground(context.applicationContext, messages, goAsync())
        }
    }

    private fun runInBackground(
        context: Context,
        messages: List<Map<String, Any?>>,
        pending: PendingResult
    ) {
        val handler = Handler(Looper.getMainLooper())
        var engine: FlutterEngine? = null
        var released = false
        val release = Runnable {
            if (!released) {
                released = true
                pending.finish()
            }
        }
        val stop = Runnable {
            engine?.destroy()
            engine = null
        }
        // Android kills the app if a receiver takes over 10 seconds. This
        // normally takes one or two. If it's slower, let go of the receiver and
        // carry on. Should Android end the app before it's done, the message is
        // read from the inbox when the app is next opened.
        handler.postDelayed(release, 7_000)
        handler.postDelayed(stop, 60_000)

        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(context)
        loader.ensureInitializationCompleteAsync(context, null, handler) {
            engine = FlutterEngine(context).also { start(it, messages) {
                handler.removeCallbacks(stop)
                handler.post(stop)
                release.run()
            } }
        }
    }

    private fun start(
        engine: FlutterEngine,
        messages: List<Map<String, Any?>>,
        onDone: () -> Unit
    ) {
        MethodChannel(engine.dartExecutor.binaryMessenger, BankMessages.CHANNEL)
            .setMethodCallHandler { call: MethodCall, result: MethodChannel.Result ->
                when (call.method) {
                    "takePending" -> result.success(messages)
                    "backgroundDone" -> {
                        result.success(null)
                        onDone()
                    }
                    else -> result.notImplemented()
                }
            }
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                "package:budget/struct/bankMessages/bankMessageService.dart",
                "bankMessagesBackgroundMain"
            )
        )
    }
}
