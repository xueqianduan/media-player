package com.example.myplayer.music

import android.content.Context
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/**
 * 音乐标签桥：读取内嵌标题/歌手/专辑/时长与封面。
 *
 * MediaMetadataRetriever 是阻塞调用，放到后台线程执行，结果回到主线程。
 */
class MusicBridge(
    private val context: Context,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "lumiplayer/music")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val coverDirectory = File(context.cacheDir, "music_covers")

    fun register() {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "readTags" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        val payload = try {
                            readTags(path)
                        } catch (error: Throwable) {
                            null
                        }
                        mainHandler.post { result.success(payload) }
                    }.start()
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun readTags(path: String): Map<String, Any?>? {
        if (!File(path).exists()) return null
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val coverPath = saveEmbeddedCover(retriever.embeddedPicture, path)
            mapOf(
                "title" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE),
                "artist" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST),
                "album" to retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM),
                "durationMs" to (
                    retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                        ?.toLongOrNull() ?: 0L
                    ),
                "coverPath" to coverPath,
            )
        } finally {
            try {
                retriever.release()
            } catch (error: Throwable) {
                // 忽略释放异常。
            }
        }
    }

    private fun saveEmbeddedCover(bytes: ByteArray?, path: String): String? {
        if (bytes == null || bytes.isEmpty()) return null
        if (!coverDirectory.exists() && !coverDirectory.mkdirs()) return null
        val target = File(coverDirectory, md5(path) + ".jpg")
        if (target.exists() && target.length() > 0) return target.absolutePath
        return try {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
            var sample = 1
            while (options.outWidth / sample > 720 || options.outHeight / sample > 720) {
                sample *= 2
            }
            val bitmap = BitmapFactory.decodeByteArray(
                bytes,
                0,
                bytes.size,
                BitmapFactory.Options().apply { inSampleSize = sample },
            ) ?: return null
            target.outputStream().use { stream ->
                bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 86, stream)
            }
            bitmap.recycle()
            target.absolutePath
        } catch (error: Throwable) {
            null
        }
    }

    private fun md5(value: String): String {
        val digest = MessageDigest.getInstance("MD5").digest(value.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }
}
