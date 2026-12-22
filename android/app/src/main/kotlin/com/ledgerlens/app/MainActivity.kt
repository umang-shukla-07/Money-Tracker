package com.ledgerlens.app

import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import android.provider.Telephony
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val SMS_CHANNEL = "com.ledgerlens.app/sms"
        private const val REQ_READ_SMS = 4102
    }

    private var pendingSmsPermissionResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.ledgerlens.app/share")
            .setMethodCallHandler { call, result ->
                if (call.method == "shareFile") {
                    val path = call.argument<String>("path")
                    val mimeType = call.argument<String>("mimeType") ?: "*/*"
                    val fileName = call.argument<String>("name")
                    val subject = call.argument<String>("subject")
                    val text = call.argument<String>("text")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "Missing file path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val source = java.io.File(path)
                        if (!source.exists()) {
                            result.error("FILE_NOT_FOUND", "File does not exist: $path", null)
                            return@setMethodCallHandler
                        }
                        val shareDir = java.io.File(cacheDir, "share_plus")
                        if (!shareDir.exists()) {
                            shareDir.mkdirs()
                        }
                        val targetName = fileName?.takeIf { it.isNotBlank() } ?: source.name
                        val dest = java.io.File(shareDir, targetName)
                        source.copyTo(dest, overwrite = true)

                        val uri = androidx.core.content.FileProvider.getUriForFile(
                            this,
                            "$packageName.flutter.share_provider",
                            dest
                        )
                        val sendIntent = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
                            type = mimeType
                            putExtra(android.content.Intent.EXTRA_STREAM, uri)
                            if (!subject.isNullOrBlank()) {
                                putExtra(android.content.Intent.EXTRA_SUBJECT, subject)
                            }
                            if (!text.isNullOrBlank()) {
                                putExtra(android.content.Intent.EXTRA_TEXT, text)
                            }
                            clipData = android.content.ClipData.newRawUri(targetName, uri)
                            addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        val chooser = android.content.Intent.createChooser(sendIntent, subject ?: "Share")
                        chooser.addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        startActivity(chooser)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SHARE_FAILED", e.message ?: "Failed to share file", null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SMS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasSmsPermission" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.READ_SMS
                        ) == PackageManager.PERMISSION_GRANTED
                        result.success(granted)
                    }

                    "requestSmsPermission" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.READ_SMS
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            result.success(true)
                        } else if (pendingSmsPermissionResult != null) {
                            result.error("PENDING", "Permission request already in progress", null)
                        } else {
                            pendingSmsPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.READ_SMS),
                                REQ_READ_SMS
                            )
                        }
                    }

                    "readInboxSms" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.READ_SMS
                        ) == PackageManager.PERMISSION_GRANTED
                        if (!granted) {
                            result.error("PERMISSION_DENIED", "READ_SMS permission not granted", null)
                            return@setMethodCallHandler
                        }
                        val daysBack = call.argument<Int>("daysBack") ?: 30
                        try {
                            result.success(queryRecentInboxSms(daysBack))
                        } catch (e: SecurityException) {
                            result.error("SECURITY_ERROR", e.message, null)
                        } catch (e: Exception) {
                            result.error("SMS_READ_ERROR", e.message, null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_READ_SMS) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingSmsPermissionResult?.success(granted)
            pendingSmsPermissionResult = null
        }
    }

    private fun queryRecentInboxSms(daysBack: Int): List<Map<String, Any>> {
        val messages = mutableListOf<Map<String, Any>>()
        val cutoffMillis = System.currentTimeMillis() - (daysBack.toLong() * 86_400_000L)
        val projection = arrayOf(
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE
        )
        val selection = "${Telephony.Sms.DATE} >= ?"
        val selectionArgs = arrayOf(cutoffMillis.toString())
        val sortOrder = "${Telephony.Sms.DATE} DESC"

        contentResolver.query(
            Telephony.Sms.Inbox.CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            sortOrder
        )?.use { cursor ->
            val addrIdx = cursor.getColumnIndex(Telephony.Sms.ADDRESS)
            val bodyIdx = cursor.getColumnIndex(Telephony.Sms.BODY)
            val dateIdx = cursor.getColumnIndex(Telephony.Sms.DATE)
            var count = 0
            while (cursor.moveToNext() && count < 500) {
                val address = if (addrIdx >= 0) cursor.getString(addrIdx) ?: "" else ""
                val body = if (bodyIdx >= 0) cursor.getString(bodyIdx) ?: "" else ""
                val date = if (dateIdx >= 0) cursor.getLong(dateIdx) else 0L
                messages.add(
                    mapOf(
                        "address" to address,
                        "body" to body,
                        "date" to date
                    )
                )
                count++
            }
        }
        return messages
    }
}
