package com.budget.tracker_app

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.Telephony
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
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

    /** Checks Splitwise about once an hour, also while the app is closed */
    fun setSyncSplitwise(context: Context, enabled: Boolean) =
        if (enabled) BankMessageJob.scheduleSync(context) else BankMessageJob.cancelSync(context)

    /** To the app if it's open, otherwise to a job. Main thread only. */
    fun deliver(context: Context, sender: String, body: String, date: Long) {
        val channel = appChannel
        if (channel != null) {
            channel.invokeMethod(
                "onMessages",
                listOf(mapOf("sender" to sender, "body" to body, "date" to date))
            )
        } else {
            BankMessageJob.schedule(context, sender, body, date)
        }
    }

    /** Answers with null if the location isn't known */
    fun findPlace(context: Context, result: MethodChannel.Result) =
        PlaceFinder.find(context) { location ->
            result.success(location?.let {
                mapOf(
                    "latitude" to it.latitude,
                    "longitude" to it.longitude,
                    "accuracy" to it.accuracy.toDouble()
                )
            })
        }

    /** Messages from [since] up to but not including [until], oldest first */
    fun readInbox(
        context: Context,
        since: Long,
        until: Long,
        containing: String?
    ): List<Map<String, Any?>> {
        val filter = if (containing == null) "" else " AND ${Telephony.Sms.BODY} LIKE ?"
        val messages = mutableListOf<Map<String, Any?>>()
        context.contentResolver.query(
            Uri.parse("content://sms/inbox"),
            arrayOf(
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.THREAD_ID
            ),
            "${Telephony.Sms.DATE} >= ? AND ${Telephony.Sms.DATE} < ?$filter",
            listOfNotNull(since.toString(), until.toString(), containing?.let { "%$it%" })
                .toTypedArray(),
            "${Telephony.Sms.DATE} ASC"
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                messages.add(
                    mapOf(
                        "sender" to cursor.getString(0),
                        "body" to cursor.getString(1),
                        "date" to cursor.getLong(2),
                        "thread" to cursor.getLong(3)
                    )
                )
            }
        }
        return messages
    }

    /** Android has no way to open one message, only its conversation */
    fun openConversation(context: Context, thread: Long?, sender: String): Boolean {
        val messagingApp = Telephony.Sms.getDefaultSmsPackage(context)
        val targets = listOfNotNull(
            thread?.let { Uri.parse("content://mms-sms/conversations/$it") }
                ?.let { Intent(Intent.ACTION_VIEW, it).setPackage(messagingApp) },
            Intent(Intent.ACTION_VIEW, Uri.fromParts("sms", sender, null)),
            messagingApp?.let { context.packageManager.getLaunchIntentForPackage(it) }
        )
        for (intent in targets) {
            try {
                context.startActivity(intent)
                return true
            } catch (e: ActivityNotFoundException) {
                // Not every messaging app knows the first ones
            } catch (e: SecurityException) {
            }
        }
        return false
    }
}

class BankMessageReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!BankMessages.isEnabled(context)) return
        Movement.start(context)

        // Long messages arrive in parts. The inbox stores the time of arrival,
        // so use that here too instead of the network's timestamp.
        val now = System.currentTimeMillis()
        Telephony.Sms.Intents.getMessagesFromIntent(intent)
            .orEmpty()
            .filterNotNull()
            .groupBy { it.originatingAddress ?: "" }
            .forEach { (sender, parts) ->
                val body = parts.joinToString("") { it.messageBody ?: "" }
                if (PlaceFinder.mayBePayment(sender, body)) PlaceFinder.startEarly(context)
                BankMessages.deliver(context, sender, body, now)
            }
    }
}

/**
 * Handles messages while the app is closed. A receiver has to finish within 10
 * seconds, which starting Flutter can exceed on a slow or busy phone. A job has
 * the time, and Android runs it again if it was interrupted.
 */
class BankMessageJob : JobService() {
    private val waiting = mutableListOf<JobParameters>()
    private var running = listOf<JobParameters>()
    private var engine: FlutterEngine? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val channel = BankMessages.appChannel
        if (params.jobId == SYNC_JOB_ID && channel != null) {
            // The app is open, so it does this itself
            channel.invokeMethod("syncSplitwise", null)
            return false
        }
        waiting.add(params)
        startNext()
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        waiting.removeAll { it.jobId == params.jobId }
        running = running.filter { it.jobId != params.jobId }
        return true
    }

    override fun onDestroy() {
        stopEngine()
        super.onDestroy()
    }

    /** One engine at a time, so that two messages can't be added at once */
    private fun startNext() {
        if (engine != null || waiting.isEmpty()) return
        running = waiting.toList()
        waiting.clear()

        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        val engine = FlutterEngine(applicationContext)
        this.engine = engine
        MethodChannel(engine.dartExecutor.binaryMessenger, BankMessages.CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePending" -> result.success(
                        running.filter { it.jobId != SYNC_JOB_ID }.map {
                            mapOf(
                                "sender" to it.extras.getString("sender"),
                                "body" to it.extras.getString("body"),
                                "date" to it.extras.getLong("date")
                            )
                        }
                    )
                    "shouldSyncSplitwise" ->
                        result.success(running.any { it.jobId == SYNC_JOB_ID })
                    "findPlace" -> BankMessages.findPlace(this, result)
                    "rideNotifications" -> result.success(RideNotifications.recent(this))
                    "recentLocations" -> result.success(Movement.recent(this))
                    "backgroundDone" -> {
                        result.success(null)
                        val failed = call.arguments == false
                        Handler(Looper.getMainLooper()).post {
                            stopEngine()
                            running.forEach { jobFinished(it, failed) }
                            running = listOf()
                            startNext()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                loader.findAppBundlePath(),
                "package:budget/struct/bankMessages/bankMessageService.dart",
                "bankMessagesBackgroundMain"
            )
        )
    }

    private fun stopEngine() {
        engine?.destroy()
        engine = null
    }

    companion object {
        /** Below the ids of messages */
        private const val SYNC_JOB_ID = 499_999
        private const val SYNC_INTERVAL = 60 * 60 * 1000L

        private fun scheduler(context: Context) =
            context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler

        /** Does nothing if it is scheduled already, that would start the hour again */
        fun scheduleSync(context: Context) {
            if (scheduler(context).allPendingJobs.any { it.id == SYNC_JOB_ID }) return
            scheduler(context).schedule(
                JobInfo.Builder(SYNC_JOB_ID, ComponentName(context, BankMessageJob::class.java))
                    .setPeriodic(SYNC_INTERVAL)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPersisted(true)
                    .build()
            )
        }

        fun cancelSync(context: Context) = scheduler(context).cancel(SYNC_JOB_ID)

        fun schedule(context: Context, sender: String, body: String, date: Long) {
            val extras = PersistableBundle().apply {
                putString("sender", sender)
                putString("body", body)
                putLong("date", date)
            }
            // Every message is its own job, a repeated id would replace the last one
            val id = 500_000 + ((date + body.hashCode()) and 0xFFFFFF).toInt()
            val job = JobInfo.Builder(id, ComponentName(context, BankMessageJob::class.java))
                .setExtras(extras)
            if (Build.VERSION.SDK_INT >= 31) job.setExpedited(true)
            else job.setOverrideDeadline(0)
            val scheduler = scheduler(context)
            if (scheduler.schedule(job.build()) != JobScheduler.RESULT_SUCCESS &&
                Build.VERSION.SDK_INT >= 31
            ) {
                // Out of expedited time for now
                scheduler.schedule(job.setExpedited(false).setOverrideDeadline(0).build())
            }
        }
    }
}
