package kiraduan.musicplayer

import android.Manifest
import android.content.ContentUris
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : AudioServiceActivity() {
    private val channelName = "kiraduan.musicplayer/media"
    private val requestCode = 20240
    private var pendingResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private fun audioPermission(): String =
        if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO
        else Manifest.permission.READ_EXTERNAL_STORAGE

    private fun hasAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, audioPermission()) ==
            PackageManager.PERMISSION_GRANTED

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasAudioPermission())
                    "requestPermission" -> {
                        if (hasAudioPermission()) {
                            result.success(true)
                        } else {
                            pendingResult = result
                            val perms = mutableListOf(audioPermission())
                            if (Build.VERSION.SDK_INT >= 33) {
                                perms.add(Manifest.permission.POST_NOTIFICATIONS)
                            }
                            ActivityCompat.requestPermissions(
                                this, perms.toTypedArray(), requestCode
                            )
                        }
                    }
                    "querySongs" -> {
                        Thread {
                            try {
                                val songs = querySongs()
                                mainHandler.post { result.success(songs) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error("QUERY_FAILED", e.message, null)
                                }
                            }
                        }.start()
                    }
                    "getArtwork" -> {
                        val id = (call.argument<Number>("id"))?.toLong() ?: -1L
                        val albumId = (call.argument<Number>("albumId"))?.toLong() ?: -1L
                        Thread {
                            val bytes = loadArtwork(id, albumId)
                            mainHandler.post { result.success(bytes) }
                        }.start()
                    }
                    "getLyrics" -> {
                        val uri = call.argument<String>("uri") ?: ""
                        Thread {
                            val lyrics = loadEmbeddedLyrics(uri)
                            mainHandler.post { result.success(lyrics) }
                        }.start()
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
        if (requestCode == this.requestCode) {
            pendingResult?.success(hasAudioPermission())
            pendingResult = null
        }
    }

    private fun querySongs(): List<Map<String, Any?>> {
        val songs = mutableListOf<Map<String, Any?>>()
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.GENRE,
            MediaStore.Audio.Media.DATA
        )
        val selection =
            "${MediaStore.Audio.Media.IS_MUSIC} != 0 AND " +
                "${MediaStore.Audio.Media.DURATION} >= 20000"
        val sortOrder = "${MediaStore.Audio.Media.TITLE} ASC"
        contentResolver.query(collection, projection, selection, null, sortOrder)?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val albumIdCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            val durCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val mimeCol = cursor.getColumnIndex(MediaStore.Audio.Media.MIME_TYPE)
            val genreCol = cursor.getColumnIndex(MediaStore.Audio.Media.GENRE)
            val dataCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
            while (cursor.moveToNext()) {
                val id = cursor.getLong(idCol)
                songs.add(
                    mapOf(
                        "id" to id,
                        "title" to (cursor.getString(titleCol) ?: ""),
                        "artist" to (cursor.getString(artistCol) ?: ""),
                        "album" to (cursor.getString(albumCol) ?: ""),
                        "albumId" to cursor.getLong(albumIdCol),
                        "duration" to cursor.getLong(durCol),
                        "mime" to (if (mimeCol >= 0) cursor.getString(mimeCol) else null),
                        "genre" to (if (genreCol >= 0) cursor.getString(genreCol) else null),
                        "path" to (if (dataCol >= 0) cursor.getString(dataCol) else null),
                        "uri" to ContentUris.withAppendedId(collection, id).toString()
                    )
                )
            }
        }
        return songs
    }

    private fun loadArtwork(songId: Long, albumId: Long): ByteArray? {
        if (Build.VERSION.SDK_INT >= 29 && songId >= 0) {
            try {
                val uri = ContentUris.withAppendedId(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, songId
                )
                val bmp = contentResolver.loadThumbnail(uri, Size(192, 192), null)
                val out = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, 85, out)
                bmp.recycle()
                return out.toByteArray()
            } catch (e: Exception) {
                // fall through to album art
            }
        }
        if (albumId >= 0) {
            try {
                val artUri = ContentUris.withAppendedId(
                    Uri.parse("content://media/external/audio/albumart"), albumId
                )
                contentResolver.openInputStream(artUri)?.use { return it.readBytes() }
            } catch (e: Exception) {
                // no artwork available
            }
        }
        return null
    }

    // ------------------------------------------------------------------
    // Embedded lyrics: ID3v2 USLT (mp3) and Vorbis LYRICS comments
    // (flac / ogg). Reads at most the first 1 MB of the file — the tags
    // live at the front in all three formats. Returns null when absent.
    // ------------------------------------------------------------------

    private fun loadEmbeddedLyrics(uriString: String): String? {
        return try {
            val uri = Uri.parse(uriString)
            contentResolver.openInputStream(uri)?.use { input ->
                val cap = 1024 * 1024
                val buf = ByteArray(cap)
                var total = 0
                while (total < cap) {
                    val n = input.read(buf, total, cap - total)
                    if (n < 0) break
                    total += n
                }
                val bytes = buf.copyOf(total)
                when {
                    startsWithAscii(bytes, "ID3") -> parseId3Lyrics(bytes)
                    startsWithAscii(bytes, "fLaC") ->
                        flacCommentBlock(bytes)?.let { parseVorbisComment(it) }
                    startsWithAscii(bytes, "OggS") ->
                        oggCommentPacket(bytes)?.let { parseVorbisComment(it) }
                    else -> null
                }
            }
        } catch (e: Exception) {
            null
        }
    }

    private fun startsWithAscii(bytes: ByteArray, magic: String): Boolean {
        if (bytes.size < magic.length) return false
        for (i in magic.indices) {
            if (bytes[i] != magic[i].code.toByte()) return false
        }
        return true
    }

    private fun syncsafeInt(b: ByteArray, off: Int): Int =
        ((b[off].toInt() and 0x7F) shl 21) or
            ((b[off + 1].toInt() and 0x7F) shl 14) or
            ((b[off + 2].toInt() and 0x7F) shl 7) or
            (b[off + 3].toInt() and 0x7F)

    private fun parseId3Lyrics(b: ByteArray): String? {
        if (b.size < 10) return null
        val major = b[3].toInt()
        if (major != 3 && major != 4) return null
        val tagEnd = minOf(10 + syncsafeInt(b, 6), b.size)
        var pos = 10
        while (pos + 10 <= tagEnd) {
            val id = String(b, pos, 4, Charsets.US_ASCII)
            if (id[0].code == 0) break
            if (!id.all { it.isLetterOrDigit() }) break
            val size = if (major == 4) syncsafeInt(b, pos + 4) else
                ((b[pos + 4].toInt() and 0xFF) shl 24) or
                    ((b[pos + 5].toInt() and 0xFF) shl 16) or
                    ((b[pos + 6].toInt() and 0xFF) shl 8) or
                    (b[pos + 7].toInt() and 0xFF)
            val frameStart = pos + 10
            if (size <= 0 || frameStart + size > tagEnd + 1024) break
            val frameEnd = minOf(frameStart + size, tagEnd)
            if (id == "USLT") {
                return decodeUslt(b, frameStart, frameEnd)
            }
            pos = frameStart + size
        }
        return null
    }

    private fun decodeUslt(b: ByteArray, start: Int, end: Int): String? {
        if (end - start < 4) return null
        val encoding = b[start].toInt() and 0xFF
        val charset = when (encoding) {
            0 -> Charsets.ISO_8859_1
            1 -> Charsets.UTF_16
            2 -> Charsets.UTF_16BE
            else -> Charsets.UTF_8
        }
        var p = start + 4 // skip encoding byte + 3-byte language
        // Skip the description string (terminated per encoding).
        if (encoding == 1 || encoding == 2) {
            while (p + 1 < end && !(b[p].toInt() == 0 && b[p + 1].toInt() == 0)) {
                p += 2
            }
            p += 2
        } else {
            while (p < end && b[p].toInt() != 0) p++
            p += 1
        }
        if (p >= end) return null
        val text = String(b, p, end - p, charset).replace("\u0000", "").trim()
        return text.ifEmpty { null }
    }

    private fun flacCommentBlock(b: ByteArray): ByteArray? {
        var pos = 4
        while (pos + 4 <= b.size) {
            val head = b[pos].toInt()
            val blockType = head and 0x7F
            val last = head and 0x80 != 0
            val len = ((b[pos + 1].toInt() and 0xFF) shl 16) or
                ((b[pos + 2].toInt() and 0xFF) shl 8) or
                (b[pos + 3].toInt() and 0xFF)
            val dataStart = pos + 4
            if (blockType == 4) {
                val end = minOf(dataStart + len, b.size)
                return b.copyOfRange(dataStart, end)
            }
            if (last) break
            pos = dataStart + len
        }
        return null
    }

    private fun oggCommentPacket(b: ByteArray): ByteArray? {
        val magic = byteArrayOf(0x03) + "vorbis".toByteArray(Charsets.US_ASCII)
        outer@ for (i in 0..b.size - magic.size) {
            for (j in magic.indices) {
                if (b[i + j] != magic[j]) continue@outer
            }
            val start = i + magic.size
            return b.copyOfRange(start, b.size)
        }
        return null
    }

    private fun parseVorbisComment(data: ByteArray): String? {
        fun u32le(off: Int): Int =
            (data[off].toInt() and 0xFF) or
                ((data[off + 1].toInt() and 0xFF) shl 8) or
                ((data[off + 2].toInt() and 0xFF) shl 16) or
                ((data[off + 3].toInt() and 0xFF) shl 24)
        if (data.size < 8) return null
        var pos = 0
        val vendorLen = u32le(pos)
        if (vendorLen < 0) return null
        pos += 4 + vendorLen
        if (pos + 4 > data.size) return null
        val count = u32le(pos)
        if (count < 0) return null
        pos += 4
        for (n in 0 until count) {
            if (pos + 4 > data.size) return null
            val len = u32le(pos)
            pos += 4
            if (len < 0 || pos + len > data.size) return null
            val entry = String(data, pos, len, Charsets.UTF_8)
            pos += len
            val eq = entry.indexOf('=')
            if (eq > 0) {
                val key = entry.substring(0, eq).uppercase()
                if (key == "LYRICS" || key == "UNSYNCEDLYRICS") {
                    val value = entry.substring(eq + 1).trim()
                    if (value.isNotEmpty()) return value
                }
            }
        }
        return null
    }
}
