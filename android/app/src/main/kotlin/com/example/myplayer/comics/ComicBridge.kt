package com.example.myplayer.comics

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * 漫画来源桥：选择图片目录、列出直属图片、把文档复制到应用私有目录。
 *
 * 与文件传输选择器分开使用请求码和通道，避免结果串线。
 */
class ComicBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val launchDirectory: () -> Unit,
) {
    private val channel = MethodChannel(messenger, "lumiplayer/comics")
    private val main = Handler(Looper.getMainLooper())
    private var pendingDirectory: MethodChannel.Result? = null

    fun register() {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickDirectory" -> pickDirectory(result)
                "copyDocument" -> copyDocument(call, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingDirectory != null) {
            result.error("busy", "上一次选择还没结束", null)
            return
        }
        pendingDirectory = result
        launchDirectory()
    }

    fun onDirectoryPicked(uri: Uri?) {
        val result = pendingDirectory ?: return
        pendingDirectory = null
        if (uri == null) {
            result.success(null)
            return
        }
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // 个别提供方不支持持久授权，本次读取仍然可用。
        }
        Thread {
            try {
                val data = queryDirectory(uri)
                main.post { result.success(data) }
            } catch (error: Exception) {
                main.post {
                    result.error("query_failed", error.message ?: "无法读取文件夹", null)
                }
            }
        }.start()
    }

    private fun queryDirectory(treeUri: Uri): Map<String, Any?> {
        val resolver = activity.contentResolver
        val treeDocumentId = DocumentsContract.getTreeDocumentId(treeUri)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocumentId)
        var folderName = "所选文件夹"
        resolver.query(rootUri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    folderName = cursor.getString(0) ?: folderName
                }
            }

        val childrenUri =
            DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, treeDocumentId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        val images = ArrayList<Map<String, Any?>>()
        resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val documentId = cursor.getString(0) ?: continue
                val name = cursor.getString(1) ?: continue
                val mime = cursor.getString(2) ?: ""
                if (!mime.startsWith("image/")) continue
                val size = if (cursor.isNull(3)) 0L else cursor.getLong(3)
                val documentUri =
                    DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)
                images.add(
                    mapOf(
                        "uri" to documentUri.toString(),
                        "name" to name,
                        "size" to size,
                    ),
                )
            }
        }
        images.sortBy { (it["name"] as? String ?: "").lowercase() }
        return mapOf(
            "name" to folderName,
            "images" to images,
        )
    }

    private fun copyDocument(call: MethodCall, result: MethodChannel.Result) {
        val uriValue = call.argument<String>("uri")
        val destValue = call.argument<String>("destPath")
        if (uriValue.isNullOrEmpty() || destValue.isNullOrEmpty()) {
            result.error("bad_args", "缺少来源或目标路径", null)
            return
        }
        Thread {
            try {
                val file = File(destValue)
                file.parentFile?.mkdirs()
                val input = activity.contentResolver.openInputStream(Uri.parse(uriValue))
                    ?: throw IOException("无法打开来源文件")
                input.use { source ->
                    FileOutputStream(file).use { output -> source.copyTo(output) }
                }
                main.post { result.success(file.length()) }
            } catch (error: Exception) {
                main.post {
                    result.error("copy_failed", error.message ?: "复制失败", null)
                }
            }
        }.start()
    }
}
