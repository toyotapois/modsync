package com.modsync.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "modsync/tunnel_service"
        private const val REQUEST_NOTIFICATION_PERMISSION = 4201
    }

    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingStartAddress: String? = null
    private var permissionRequestInFlight = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startService" -> {
                        val address = call.argument<String>("address") ?: "bore.pub"
                        startTunnelServiceWithPermission(address, result)
                    }
                    "stopService" -> {
                        stopTunnelService()
                        result.success(null)
                    }
                    "isNotificationPermissionGranted" -> {
                        result.success(hasNotificationPermission())
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun startTunnelServiceWithPermission(address: String, result: MethodChannel.Result) {
        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !hasNotificationPermission()
        ) {
            if (permissionRequestInFlight) {
                // Never stack permission dialogs: start the service anyway and
                // report notification visibility based on current permission.
                val visible = startTunnelService(address)
                result.success(visible && hasNotificationPermission())
                return
            }
            // Complete any stale pending request defensively.
            pendingStartResult?.success(false)
            pendingStartResult = result
            pendingStartAddress = address
            permissionRequestInFlight = true
            try {
                requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_NOTIFICATION_PERMISSION
                )
            } catch (error: Exception) {
                permissionRequestInFlight = false
                pendingStartResult = null
                pendingStartAddress = null
                val visible = startTunnelService(address)
                result.success(visible && hasNotificationPermission())
            }
            return
        }
        val visible = startTunnelService(address)
        result.success(visible)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_NOTIFICATION_PERMISSION) return
        permissionRequestInFlight = false
        val address = pendingStartAddress
        val result = pendingStartResult
        pendingStartAddress = null
        pendingStartResult = null
        if (address != null) {
            val visible = startTunnelService(address)
            result?.success(visible && hasNotificationPermission())
        } else {
            result?.success(false)
        }
    }

    private fun startTunnelService(address: String): Boolean {
        return try {
            val intent = Intent(this, TunnelForegroundService::class.java).apply {
                action = TunnelForegroundService.ACTION_START
                putExtra(TunnelForegroundService.EXTRA_ADDRESS, address)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            // Permission denied still runs the service; the notification just
            // stays hidden on Android 13+, so report false for the UI note.
            hasNotificationPermission()
        } catch (error: Exception) {
            false
        }
    }

    private fun stopTunnelService() {
        try {
            stopService(Intent(this, TunnelForegroundService::class.java))
        } catch (_: Exception) {
            // Best effort only.
        }
    }

    override fun onDestroy() {
        pendingStartResult?.success(false)
        pendingStartResult = null
        pendingStartAddress = null
        permissionRequestInFlight = false
        super.onDestroy()
    }
}
