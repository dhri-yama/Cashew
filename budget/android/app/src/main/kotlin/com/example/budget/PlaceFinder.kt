package com.budget.tracker_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/** Finds out where the phone is when a payment is made. Main thread only. */
object PlaceFinder {
    private const val TAG = "PlaceFinder"
    private const val SEARCH_MILLIS = 12_000L
    private const val GOOD_ACCURACY = 50f
    private const val USABLE_ACCURACY = 150f
    private const val FRESH_MILLIS = 60_000L
    private const val USABLE_MILLIS = 3 * 60_000L

    private val handler = Handler(Looper.getMainLooper())
    private val callbacks = mutableListOf<(Location?) -> Unit>()
    private var listener: LocationListener? = null
    private var best: Location? = null

    private fun preferences(context: Context) =
        context.getSharedPreferences("bank_messages", Context.MODE_PRIVATE)

    fun isEnabled(context: Context) = preferences(context).getBoolean("useLocation", false)

    fun setEnabled(context: Context, enabled: Boolean) {
        preferences(context).edit().putBoolean("useLocation", enabled).apply()
        if (enabled) Movement.start(context) else Movement.stop(context)
    }

    private fun has(context: Context, permission: String) =
        ContextCompat.checkSelfPermission(context, permission) ==
            PackageManager.PERMISSION_GRANTED

    fun hasPreciseLocation(context: Context) =
        has(context, Manifest.permission.ACCESS_FINE_LOCATION)

    fun hasBackgroundLocation(context: Context) = hasPreciseLocation(context) &&
        (Build.VERSION.SDK_INT < 29 ||
            has(context, Manifest.permission.ACCESS_BACKGROUND_LOCATION))

    private fun ageMillis(location: Location) =
        (SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos) / 1_000_000

    private fun isGood(location: Location) =
        location.accuracy <= GOOD_ACCURACY && ageMillis(location) <= FRESH_MILLIS

    private fun offer(location: Location?) {
        if (location == null || !location.hasAccuracy()) return
        if (location.accuracy > USABLE_ACCURACY || ageMillis(location) > USABLE_MILLIS) return
        val current = best
        if (current == null || ageMillis(current) > USABLE_MILLIS ||
            location.accuracy <= current.accuracy ||
            ageMillis(current) - ageMillis(location) > FRESH_MILLIS
        ) best = location
    }

    /**
     * Calls back with where the phone is now, or null if that isn't known well
     * enough. [restart] asks Android again during a search that already runs.
     */
    @SuppressLint("MissingPermission")
    fun find(context: Context, restart: Boolean = false, callback: (Location?) -> Unit) {
        if (!isEnabled(context) || !hasPreciseLocation(context)) {
            callback(null)
            return
        }
        callbacks.add(callback)
        val searching = listener != null
        if (searching && !restart) return

        val manager =
            context.applicationContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        try {
            val providers = manager.getProviders(true)
            providers.forEach { offer(manager.getLastKnownLocation(it)) }
            if (best?.let { isGood(it) } == true) {
                finish(manager)
                return
            }
            listener?.let { manager.removeUpdates(it) }
            val newListener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    offer(location)
                    if (best?.let { isGood(it) } == true) finish(manager)
                }

                // Android 10 and older call these, and crash if they are missing
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
            }
            listener = newListener
            providers.filter { it != LocationManager.PASSIVE_PROVIDER }.forEach {
                manager.requestLocationUpdates(it, 0L, 0f, newListener, Looper.getMainLooper())
            }
            if (!searching) handler.postDelayed({ finish(manager) }, SEARCH_MILLIS)
        } catch (e: Exception) {
            Log.w(TAG, "Could not ask for the location", e)
            finish(manager)
        }
    }

    private fun finish(manager: LocationManager) {
        handler.removeCallbacksAndMessages(null)
        listener?.let { manager.removeUpdates(it) }
        listener = null
        val found = best?.takeIf { ageMillis(it) <= USABLE_MILLIS }
        val waiting = callbacks.toList()
        callbacks.clear()
        waiting.forEach { it(found) }
    }

    /**
     * Starts looking as soon as the message arrives, before the app is loaded.
     * Android only gives a closed app a new location a few times an hour, unless
     * a foreground service is running.
     */
    fun startEarly(context: Context) {
        if (!isEnabled(context) || !hasBackgroundLocation(context)) return
        try {
            ContextCompat.startForegroundService(
                context, Intent(context, PlaceService::class.java))
        } catch (e: Exception) {
            // Not allowed right now: a recent location may still be available
            Log.w(TAG, "Could not start the location service", e)
        }
    }

    private val amount = Regex("(?:\\brs|\\binr|₹)[.:\\s]*\\d", RegexOption.IGNORE_CASE)

    /** A quick check that saves battery. The real one is in bankMessageParser.dart */
    fun mayBePayment(sender: String, body: String) =
        sender.any { it.isLetter() } &&
            !sender.uppercase().endsWith("-P") &&
            !body.contains("OTP") &&
            amount.containsMatchIn(body)
}

class PlaceService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            showNotification()
        } catch (e: Exception) {
            Log.w("PlaceService", "Could not run in the foreground", e)
            stopSelf()
            return START_NOT_STICKY
        }
        PlaceFinder.find(this, restart = true) { stopSelf() }
        return START_NOT_STICKY
    }

    private fun showNotification() {
        if (Build.VERSION.SDK_INT >= 26) {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .createNotificationChannel(
                    NotificationChannel(
                        "bankMessagesPlace",
                        "Checking where a payment was made",
                        NotificationManager.IMPORTANCE_MIN
                    )
                )
        }
        val notification = NotificationCompat.Builder(this, "bankMessagesPlace")
            .setSmallIcon(R.drawable.notification_icon_android2)
            .setContentTitle("Checking where you paid")
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .build()
        if (Build.VERSION.SDK_INT >= 29)
            startForeground(7302, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        else startForeground(7302, notification)
    }
}
