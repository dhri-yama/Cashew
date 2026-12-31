package com.budget.tracker_app

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * What cab apps showed in the last days, so that a payment to an unknown person
 * can be recognised as one to the driver. They update their notifications all
 * the time, so these are only written down here, and looked at when a payment
 * arrives. The meaning is worked out in rideParser.dart.
 */
object RideNotifications {
    val apps = setOf(
        "com.ubercab",
        "com.olacabs.customer",
        "com.rapido.passenger",
        "in.juspay.nammayatri",
        "in.juspay.jatrisaathi",
        "sinet.startup.inDriver",
        "com.blusmart.rider"
    )

    private const val KEPT_FOR = 3 * 24 * 60 * 60 * 1000L
    private const val MOST_KEPT = 60
    private val code = Regex("(?<![\\d₹.,])\\d{4,6}(?![\\d.,]\\d|\\d)")
    private val number = Regex("\\d+")

    /** Left out of backups by backup_rules.xml and data_extraction_rules.xml */
    private fun preferences(context: Context) =
        context.getSharedPreferences("ride_notifications", Context.MODE_PRIVATE)

    private fun load(context: Context): List<JSONObject> = try {
        val saved = JSONArray(preferences(context).getString("notices", "[]"))
        List(saved.length()) { saved.getJSONObject(it) }
    } catch (e: Exception) {
        listOf()
    }

    private fun save(context: Context, notices: List<JSONObject>) {
        val oldest = System.currentTimeMillis() - KEPT_FOR
        val kept = notices.filter { it.getLong("last") > oldest }.takeLast(MOST_KEPT)
        preferences(context).edit().putString("notices", JSONArray(kept).toString()).apply()
    }

    fun posted(context: Context, app: String, text: String, ongoing: Boolean) {
        // The PIN for the driver is nobody else's business
        val body = if (text.contains(Regex("\\b(?:pin|otp|code)\\b", RegexOption.IGNORE_CASE)))
            text.replace(code, "••••") else text
        val now = System.currentTimeMillis()
        val notices = load(context).toMutableList()
        val latest = notices.lastOrNull { it.getString("app") == app }
        // "Arriving in 4 min" becomes "Arriving in 3 min"
        if (latest != null && !latest.optBoolean("removed") &&
            latest.getString("body").replace(number, "#") == body.replace(number, "#")
        ) {
            if (latest.getString("body") == body && now - latest.getLong("last") < 60_000) return
            latest.put("body", body).put("last", now)
        } else {
            notices.add(
                JSONObject().put("app", app).put("body", body).put("ongoing", ongoing)
                    .put("first", now).put("last", now)
            )
        }
        save(context, notices)
    }

    /** The notification of a ride disappears when it is over */
    fun removed(context: Context, app: String) {
        val notices = load(context)
        val latest = notices.lastOrNull { it.getString("app") == app } ?: return
        if (!latest.optBoolean("ongoing") || latest.optBoolean("removed")) return
        latest.put("last", System.currentTimeMillis()).put("removed", true)
        save(context, notices)
    }

    fun recent(context: Context): List<Map<String, Any?>> = load(context).map {
        mapOf(
            "app" to it.getString("app"),
            "body" to it.getString("body"),
            "ongoing" to it.optBoolean("ongoing"),
            "removed" to it.optBoolean("removed"),
            "first" to it.getLong("first"),
            "last" to it.getLong("last")
        )
    }

    fun forget(context: Context) = preferences(context).edit().clear().apply()
}
