package com.badggit.telemux

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var activityVisible = false
    private var notificationPermissionResult: MethodChannel.Result? = null
    private val biometricKeyStore = BiometricKeyStore()
    private val biometricGate = BiometricGate()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Draw into the display cutout (notch) area for maximum usable screen.
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
    }

    override fun onResume() {
        super.onResume()
        activityVisible = true
    }

    override fun onPause() {
        activityVisible = false
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            terminalForegroundServiceChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "permissionStatus" -> result.success(notificationPermissionStatus())
                "requestNotificationPermission" -> requestNotificationPermission(result)
                "start" -> startTerminalForegroundService(result)
                "stop" -> stopTerminalForegroundService(result)
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            biometricKeyChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(biometricKeyStore.status(this@MainActivity))
                "probeCredentialKey" -> result.success(
                    biometricKeyStore.probeCredentialKey(),
                )
                "wrap" -> {
                    val data = call.arguments as? ByteArray
                    if (data == null) {
                        result.error("unavailable", "Missing byte payload", null)
                    } else {
                        biometricKeyStore.wrap(this@MainActivity, activityVisible, data, result)
                    }
                }
                "unwrap" -> {
                    val blob = call.arguments as? ByteArray
                    if (blob == null) {
                        result.error("unavailable", "Missing byte payload", null)
                    } else {
                        biometricKeyStore.unwrap(this@MainActivity, activityVisible, blob, result)
                    }
                }
                "deleteKey" -> biometricKeyStore.deleteKey(result)
                "gateEnrollment" -> result.success(
                    biometricGate.enrollmentStatus(this@MainActivity),
                )
                "authenticateGate" -> biometricGate.authenticate(
                    this@MainActivity,
                    activityVisible,
                    call.arguments as? String,
                    result,
                )
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            screenWakeChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val enabled = call.arguments as? Boolean ?: false
                    setKeepScreenOn(enabled)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            terminalForegroundServiceEventsChannelName,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                TerminalForegroundServiceEvents.attach(events)
            }

            override fun onCancel(arguments: Any?) {
                TerminalForegroundServiceEvents.detachCurrent()
            }
        })
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != notificationPermissionRequestCode) {
            return
        }
        val result = notificationPermissionResult ?: return
        notificationPermissionResult = null
        result.success(notificationPermissionStatus())
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        val status = notificationPermissionStatus()
        if (status != "denied") {
            result.success(status)
            return
        }
        if (!activityVisible || notificationPermissionResult != null) {
            result.success("unavailable")
            return
        }
        notificationPermissionResult = result
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            notificationPermissionRequestCode,
        )
    }

    private fun startTerminalForegroundService(result: MethodChannel.Result) {
        val notificationStatus = notificationPermissionStatus()
        if (!activityVisible || notificationStatus != "granted") {
            if (activityVisible) {
                stopService(Intent(this, TerminalForegroundService::class.java))
            }
            result.success("unavailable")
            return
        }
        try {
            val serviceIntent = Intent(this, TerminalForegroundService::class.java)
            startForegroundService(serviceIntent)
            result.success("succeeded")
        } catch (_: IllegalStateException) {
            result.success("unavailable")
        } catch (_: SecurityException) {
            result.success("unavailable")
        }
    }

    private fun stopTerminalForegroundService(result: MethodChannel.Result) {
        stopService(Intent(this, TerminalForegroundService::class.java))
        result.success("succeeded")
    }

    private fun setKeepScreenOn(enabled: Boolean) {
        runOnUiThread {
            if (enabled) {
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    private fun notificationPermissionStatus(): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            return "denied"
        }
        return if (TerminalForegroundService.canDisplayForegroundNotification(this)) {
            "granted"
        } else {
            "unavailable"
        }
    }

    companion object {
        private const val notificationPermissionRequestCode = 1401
        private const val terminalForegroundServiceChannelName =
            "com.badggit.telemux/terminal_foreground_service"
        private const val terminalForegroundServiceEventsChannelName =
            "com.badggit.telemux/terminal_foreground_service_events"
        private const val biometricKeyChannelName =
            "com.badggit.telemux/biometric_key"
        private const val screenWakeChannelName =
            "com.badggit.telemux/screen_wake"
    }
}
