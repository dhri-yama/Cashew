package com.budget.tracker_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterFragmentActivity() {
    private val smsPermissions =
        arrayOf(Manifest.permission.RECEIVE_SMS, Manifest.permission.READ_SMS)
    private val smsRequestCode = 7301
    private var permissionResult: MethodChannel.Result? = null
    private val locationRequestCode = 7303
    private val backgroundLocationRequestCode = 7304
    private var locationResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BankMessages.CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermission" -> requestSmsPermission(result)
                "setEnabled" -> {
                    BankMessages.setEnabled(this, call.arguments as Boolean)
                    result.success(null)
                }
                "setSyncSplitwise" -> {
                    BankMessages.setSyncSplitwise(this, call.arguments as Boolean)
                    result.success(null)
                }
                "activeFeatures" -> result.success(
                    mapOf(
                        "messages" to (BankMessages.isEnabled(this) && hasSmsPermission()),
                        "location" to (PlaceFinder.isEnabled(this) &&
                            PlaceFinder.hasPreciseLocation(this))
                    )
                )
                "readInbox" -> try {
                    val since = call.argument<Number>("since")!!.toLong()
                    val until = call.argument<Number>("until")?.toLong() ?: Long.MAX_VALUE
                    val containing = call.argument<String>("containing")
                    result.success(BankMessages.readInbox(this, since, until, containing))
                } catch (e: SecurityException) {
                    result.error("no_permission", e.message, null)
                }
                "openConversation" -> result.success(
                    BankMessages.openConversation(
                        this,
                        call.argument<Number>("thread")?.toLong(),
                        call.argument<String>("sender")!!
                    )
                )
                "openSplitwise" -> {
                    // The website is opened instead if the app isn't installed
                    val intent =
                        packageManager.getLaunchIntentForPackage("com.Splitwise.SplitwiseMobile")
                    if (intent != null) startActivity(intent)
                    result.success(intent != null)
                }
                "isReadingNotifications" ->
                    result.success(PaymentNotificationListener.isEnabled(this))
                "setReadNotifications" -> {
                    PaymentNotificationListener.setEnabled(this, call.arguments as Boolean)
                    result.success(null)
                }
                "hasNotificationAccess" ->
                    result.success(PaymentNotificationListener.hasAccess(this))
                "openNotificationAccess" -> {
                    PaymentNotificationListener.openAccessSettings(this)
                    result.success(null)
                }
                "findPlace" -> BankMessages.findPlace(this, result)
                "requestLocation" -> requestLocation(result)
                "locationAccess" -> result.success(locationAccess())
                "setUseLocation" -> {
                    PlaceFinder.setEnabled(this, call.arguments as Boolean)
                    result.success(null)
                }
                "isBatteryUnrestricted" -> result.success(isBatteryUnrestricted())
                "requestBatteryUnrestricted" -> {
                    startActivity(Intent(
                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:$packageName")
                    ))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        BankMessages.appChannel = channel
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        BankMessages.appChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun hasSmsPermission() = smsPermissions.all {
        ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestSmsPermission(result: MethodChannel.Result) {
        if (hasSmsPermission()) {
            result.success(true)
            return
        }
        permissionResult?.success(false)
        permissionResult = result
        ActivityCompat.requestPermissions(this, smsPermissions, smsRequestCode)
    }

    private fun isBatteryUnrestricted() =
        (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .isIgnoringBatteryOptimizations(packageName)

    private fun locationAccess() = when {
        PlaceFinder.hasBackgroundLocation(this) -> "always"
        PlaceFinder.hasPreciseLocation(this) -> "whileOpen"
        else -> "none"
    }

    /** Android wants "while using the app" to be allowed before "all the time" */
    private fun requestLocation(result: MethodChannel.Result) {
        locationResult?.success(locationAccess())
        locationResult = result
        if (PlaceFinder.hasPreciseLocation(this)) requestBackgroundLocation()
        else ActivityCompat.requestPermissions(
            this,
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION
            ),
            locationRequestCode
        )
    }

    private fun requestBackgroundLocation() {
        if (Build.VERSION.SDK_INT >= 29 && locationAccess() == "whileOpen")
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                backgroundLocationRequestCode
            )
        else finishLocationRequest()
    }

    private fun finishLocationRequest() {
        locationResult?.success(locationAccess())
        locationResult = null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == smsRequestCode) {
            permissionResult?.success(hasSmsPermission())
            permissionResult = null
        }
        if (requestCode == locationRequestCode) requestBackgroundLocation()
        if (requestCode == backgroundLocationRequestCode) finishLocationRequest()
    }
}
