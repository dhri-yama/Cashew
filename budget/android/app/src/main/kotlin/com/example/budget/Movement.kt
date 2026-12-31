package com.budget.tracker_app

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.util.Log
import org.json.JSONArray

/**
 * Remembers where the phone was in the last hours. Someone who was elsewhere
 * just before paying a stranger probably pays a driver. The decision is made in
 * rideParser.dart.
 *
 * This mostly gets locations that other apps ask for anyway, such as a cab or
 * map app, and otherwise the rough one from the network. It never turns on GPS.
 */
object Movement {
    private const val TAG = "Movement"
    private const val KEPT_FOR = 4 * 60 * 60 * 1000L
    private const val MOST_KEPT = 60
    private const val LEAST_APART = 60_000L
    private const val USABLE_ACCURACY = 500f
    private var started = false

    /** Left out of backups by backup_rules.xml and data_extraction_rules.xml */
    private fun preferences(context: Context) =
        context.getSharedPreferences("recent_locations", Context.MODE_PRIVATE)

    private fun updates(context: Context, request: Int): PendingIntent = PendingIntent.getBroadcast(
        context, request, Intent(context, MovementReceiver::class.java),
        // Android puts the location into it
        PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
    )

    private fun manager(context: Context) =
        context.applicationContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager

    /** Android forgets this when the phone restarts, so it's called often */
    @SuppressLint("MissingPermission")
    fun start(context: Context) {
        if (started || !PlaceFinder.isEnabled(context) ||
            !PlaceFinder.hasBackgroundLocation(context)) return
        try {
            val manager = manager(context)
            manager.requestLocationUpdates(
                LocationManager.PASSIVE_PROVIDER, 2 * 60_000L, 100f, updates(context, 1))
            if (LocationManager.NETWORK_PROVIDER in manager.allProviders)
                manager.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER, 10 * 60_000L, 0f, updates(context, 2))
            started = true
        } catch (e: Exception) {
            Log.w(TAG, "Could not follow the location", e)
        }
    }

    fun stop(context: Context) {
        started = false
        try {
            manager(context).removeUpdates(updates(context, 1))
            manager(context).removeUpdates(updates(context, 2))
        } catch (e: Exception) {
            Log.w(TAG, "Could not stop following the location", e)
        }
        forget(context)
    }

    fun forget(context: Context) = preferences(context).edit().clear().apply()

    private fun load(context: Context): List<JSONArray> = try {
        val saved = JSONArray(preferences(context).getString("locations", "[]"))
        List(saved.length()) { saved.getJSONArray(it) }
    } catch (e: Exception) {
        listOf()
    }

    fun add(context: Context, locations: List<Location>) {
        if (!PlaceFinder.isEnabled(context)) return
        var known = load(context)
        for (location in locations.sortedBy { it.time }) {
            if (!location.hasAccuracy() || location.accuracy > USABLE_ACCURACY) continue
            if (known.any { kotlin.math.abs(it.getLong(3) - location.time) < LEAST_APART }) continue
            known = known + JSONArray(
                listOf(location.latitude, location.longitude, location.accuracy.toDouble(),
                    location.time)
            )
        }
        val oldest = System.currentTimeMillis() - KEPT_FOR
        known = known.filter { it.getLong(3) > oldest }.takeLast(MOST_KEPT)
        preferences(context).edit().putString("locations", JSONArray(known).toString()).apply()
    }

    fun recent(context: Context): List<List<Any>> = load(context).map {
        listOf(it.getDouble(0), it.getDouble(1), it.getDouble(2), it.getLong(3))
    }
}

class MovementReceiver : BroadcastReceiver() {
    @Suppress("DEPRECATION")
    override fun onReceive(context: Context, intent: Intent) {
        val several = if (Build.VERSION.SDK_INT >= 31)
            intent.getParcelableArrayExtra(LocationManager.KEY_LOCATIONS) else null
        val one = intent.getParcelableExtra<Location>(LocationManager.KEY_LOCATION_CHANGED)
        Movement.add(context, several?.filterIsInstance<Location>() ?: listOfNotNull(one))
    }
}
