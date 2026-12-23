package com.goal.finance

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.View
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.goal.finance/intent_handler"
    private var methodChannel: MethodChannel? = null
    private var pendingSharedFile: Map<String, String>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialIntent" -> {
                    result.success(pendingSharedFile)
                    pendingSharedFile = null
                }
                "openNotificationSettings" -> {
                    val channelId = call.argument<String>("channelId")
                    result.success(openNotificationSettings(channelId))
                }
                "openAppSettings" -> {
                    result.success(openApplicationDetailsSettings())
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openNotificationSettings(channelId: String?): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return openApplicationDetailsSettings()
        }

        val settingsIntent = Intent(
            if (channelId.isNullOrBlank()) {
                Settings.ACTION_APP_NOTIFICATION_SETTINGS
            } else {
                Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS
            }
        ).apply {
            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            if (!channelId.isNullOrBlank()) {
                putExtra(Settings.EXTRA_CHANNEL_ID, channelId)
            }
        }

        return try {
            startActivity(settingsIntent)
            true
        } catch (_: ActivityNotFoundException) {
            openApplicationDetailsSettings()
        } catch (_: SecurityException) {
            openApplicationDetailsSettings()
        }
    }

    private fun openApplicationDetailsSettings(): Boolean {
        val settingsIntent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:$packageName")
        )
        return try {
            startActivity(settingsIntent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        applyDeviceOrientationPolicy(resources.configuration)
        super.onCreate(savedInstanceState)
        disableFlutterRootFocusHighlight()
        handleIntent(intent)
    }

    private fun disableFlutterRootFocusHighlight() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            findViewById<View>(FLUTTER_VIEW_ID)?.defaultFocusHighlightEnabled = false
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        applyDeviceOrientationPolicy(newConfig)
    }

    private fun applyDeviceOrientationPolicy(configuration: Configuration) {
        val orientation = DeviceOrientationPolicy.requestedOrientation(
            configuration.smallestScreenWidthDp
        )
        if (requestedOrientation != orientation) {
            requestedOrientation = orientation
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        when (intent?.action) {
            Intent.ACTION_SEND -> {
                if (intent.type == "application/json" || intent.type == "text/json" || intent.type == "*/*") {
                    handleSharedFile(intent)
                }
            }
        }
    }

    private fun handleSharedFile(intent: Intent) {
        val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        if (uri != null) {
            try {
                val fileInfo = getFileInfo(uri)
                if (fileInfo != null) {
                    if (methodChannel != null) {
                        // Flutter is ready, send immediately
                        methodChannel?.invokeMethod("handleSharedFile", fileInfo)
                    } else {
                        // Flutter not ready yet, store for later
                        pendingSharedFile = fileInfo
                    }
                }
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
    }

    private fun getFileInfo(uri: Uri): Map<String, String>? {
        return try {
            val contentResolver = contentResolver
            var fileName: String? = null
            var filePath: String? = null

            // Get file name
            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex != -1) {
                        fileName = cursor.getString(nameIndex)
                    }
                }
            }

            // For content URIs, we need to copy to a temporary file
            if (uri.scheme == "content") {
                fileName = fileName ?: "shared_backup.json"
                
                // Create temporary file
                val tempFile = File.createTempFile("shared_backup", ".json", cacheDir)
                
                contentResolver.openInputStream(uri)?.use { inputStream ->
                    tempFile.outputStream().use { outputStream ->
                        inputStream.copyTo(outputStream)
                    }
                }
                
                filePath = tempFile.absolutePath
            } else {
                // For file URIs, use the path directly
                filePath = uri.path
            }

            if (filePath != null && fileName != null) {
                mapOf(
                    "filePath" to filePath,
                    "fileName" to fileName
                )
            } else {
                null
            }
        } catch (e: Exception) {
            e.printStackTrace()
            null
        }
    }
}
