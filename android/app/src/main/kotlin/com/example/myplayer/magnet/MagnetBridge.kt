package com.example.myplayer.magnet

import android.app.Activity
import android.app.DownloadManager
import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class MagnetBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "lumiplayer/magnet")
    private val downloads = activity.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
    private val records = activity.getSharedPreferences("magnet_downloads", Context.MODE_PRIVATE)
    private var pendingLink: String? = null

    fun register() {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "takeLink" -> {
                        result.success(pendingLink)
                        pendingLink = null
                    }
                    "enqueue" -> {
                        val key = requireNotNull(call.argument<String>("key"))
                        val uri = Uri.parse(requireNotNull(call.argument<String>("url")))
                        val token = requireNotNull(call.argument<String>("token"))
                        val name = requireNotNull(call.argument<String>("name"))
                        result.success(enqueue(key, uri, token, name))
                    }
                    "status" -> result.success(status(requireNotNull(call.argument<String>("key"))))
                    "trackJob" -> {
                        val id = requireNotNull(call.argument<String>("id"))
                        require(Regex("[a-f0-9]{32}").matches(id))
                        records.edit().putBoolean("job:$id", true).apply()
                        result.success(null)
                    }
                    "hasJob" -> result.success(records.getBoolean("job:${call.argument<String>("id")}", false))
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("magnet_download", error.message, null)
            }
        }
    }

    fun receive(intent: Intent?) {
        val text = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.dataString
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
            else -> null
        } ?: return
        val link = Regex("magnet:\\?[^\\s<>\"\\u3000]+", RegexOption.IGNORE_CASE)
            .find(text)?.value ?: return
        pendingLink = link
        channel.invokeMethod("linkAvailable", null)
    }

    private fun status(key: String): Map<String, Any>? {
        val id = records.getLong(key, -1)
        if (id < 0) return null
        downloads.query(DownloadManager.Query().setFilterById(id)).use { cursor ->
            if (cursor == null || !cursor.moveToFirst()) return mapOf("state" to "failed")
            val state = when (cursor.getInt(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))) {
                DownloadManager.STATUS_SUCCESSFUL -> "saved"
                DownloadManager.STATUS_FAILED -> "failed"
                else -> "saving"
            }
            return mapOf(
                "state" to state,
                "bytes" to cursor.getLong(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)),
                // 已保存的文件把本地 URI 交给 Flutter，播放器可直接零流量起播。
                "local_uri" to if (state == "saved") {
                    cursor.getString(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_LOCAL_URI)) ?: ""
                } else {
                    ""
                },
            )
        }
    }

    private fun enqueue(key: String, uri: Uri, token: String, name: String): Map<String, Any>? {
        require(Regex("[a-f0-9]{32}:[0-9]{1,8}").matches(key))
        require(uri.scheme == "https" && !uri.host.isNullOrEmpty() && uri.userInfo == null &&
            uri.path == "/magnet/jobs/${key.substringBefore(':')}/files/${key.substringAfter(':')}")
        val prior = status(key)
        if (prior != null && prior["state"] != "failed") return prior
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
            activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 7461)
            error("请允许保存权限，再点一次保存到手机")
        }
        if (prior?.get("state") == "failed") downloads.remove(records.getLong(key, -1))
        val fileName = name.substringAfterLast('/').replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
            .take(140).ifBlank { "download" }
        val subPath = "LumiPlayer/${key.substringBefore(':').take(8)}-${key.substringAfter(':')}-$fileName"
        val request = DownloadManager.Request(uri)
            .addRequestHeader("Authorization", "Bearer $token")
            .setTitle(fileName)
            .setDescription("LumiPlayer 磁力任务")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, subPath)
        val id = downloads.enqueue(request)
        records.edit().putLong(key, id).apply()
        return mapOf("state" to "saving", "bytes" to 0)
    }
}
