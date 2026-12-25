package com.budget.tracker_app

import android.Manifest
import android.content.pm.PackageManager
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
                "readInbox" -> try {
                    val since = call.argument<Number>("since")!!.toLong()
                    result.success(BankMessages.readInbox(this, since))
                } catch (e: SecurityException) {
                    result.error("no_permission", e.message, null)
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
    }
}
