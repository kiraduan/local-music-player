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
            MediaStore.Audio.Media.DURATION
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
}
