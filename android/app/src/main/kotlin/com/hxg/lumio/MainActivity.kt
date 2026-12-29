package com.hxg.lumio

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.RecoverableSecurityException
import android.content.ContentResolver
import android.content.ContentValues
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.MediaMetadata
import android.media.MediaMetadataRetriever
import android.media.audiofx.Equalizer
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Rational
import android.util.Log
import android.view.Surface
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem as Media3MediaItem
import androidx.media3.common.MediaMetadata as Media3MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.mpatric.mp3agic.ID3v24Tag
import com.mpatric.mp3agic.Mp3File
import com.google.common.util.concurrent.ListenableFuture
import com.tencent.mmkv.MMKV
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.roundToInt

private data class PendingMediaFileOperation(
    val type: String,
    val mediaIds: List<String>,
    val displayName: String,
    val relativePath: String,
    val title: String,
    val artist: String,
    val album: String,
    val expectedPath: String,
    val result: MethodChannel.Result,
)

class MainActivity : FlutterActivity() {
    private var portableBackup: LumioPortableBackupPlugin? = null
    private var appUpdate: LumioAppUpdatePlugin? = null
    private var deviceTransfer: LumioDeviceTransferPlugin? = null
    private data class PendingLyricsExport(
        val result: MethodChannel.Result,
        val bytes: ByteArray,
    )

    private val notificationChannelId = "lumio_playback"
    private val playbackNotificationId = 2408
    private val actionPlayPause = "com.hxg.lumio.PLAY_PAUSE"
    private val actionNext = "com.hxg.lumio.NEXT"
    private val actionPrevious = "com.hxg.lumio.PREVIOUS"
    private val mediaLibraryChannelName = "lumio/media_library"
    private val appStorageChannelName = "lumio/app_storage"
    private val playbackChannelName = "lumio/playback"
    private val appStatePartitions = listOf("session", "library", "playlists")
    private val permissionRequestCode = 2407
    private val playbackPermissionRequestCode = 2420
    private var pendingPlaybackResult: MethodChannel.Result? = null
    private var pendingPlaybackArguments: Any? = null
    private val fileOperationRequestCode = 2410
    private val legacyDeletePermissionRequestCode = 2411
    private val lyricsPickerRequestCode = 2411
    private val lyricsExportRequestCode = 2412
    private val attachmentsRequestCode = 2413
    private var pendingAttachments: MethodChannel.Result? = null
    private var pendingLyricsExport: PendingLyricsExport? = null
    private var pendingScanResult: MethodChannel.Result? = null
    private var pendingScanArguments: Any? = null
    private val scanCancelled = AtomicBoolean(false)
    private var pendingFileOperation: PendingMediaFileOperation? = null
    private var pendingLyricsImportResult: MethodChannel.Result? = null
    private var pendingLyricsPlainText = false
    private var pendingLyricsPackage = false
    private var playbackChannel: MethodChannel? = null
    private var mediaControllerFuture: ListenableFuture<MediaController>? = null
    private var mediaController: MediaController? = null
    private var completionEventSent = false
    private var flutterTextureRegistry: TextureRegistry? = null
    private var mediaPlayer: MediaPlayer? = null
    private var videoTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var videoSurface: Surface? = null
    private var currentPlaybackMediaId: String? = null
    private var currentPlaybackTitle: String = "忆光"
    private var currentPlaybackArtist: String = "本地媒体"
    private var currentPlaybackAlbum: String = ""
    private var currentPlaybackKind: String = ""
    private var playbackShuffleEnabled = false
    private var playbackPrioritizeQueue = false
    private var playbackRepeatMode = Player.REPEAT_MODE_OFF
    private var playbackCatalog: List<Media3MediaItem> = emptyList()
    private var isInPipMode = false
    private var playbackSpeed: Float = 1.0f
    private var volumeScale: Float = 1.0f
    private var equalizerPreset: String = "off"
    private var customEqualizerGains: List<Int> = listOf(0, 0, 0, 0, 0)
    private var equalizer: Equalizer? = null
    private var audioManager: AudioManager? = null
    private var fullscreenBrightness: Float? = null
    private var gestureVolume: Double? = null
    private var lastGestureVolume: Int? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var mediaSession: MediaSession? = null
    private var noisyReceiverRegistered = false
    private val mediaScanExecutor = Executors.newSingleThreadExecutor()
    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                pauseForSystem("pause")
            }
        }
    }
    private val audioFocusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                playbackChannel?.invokeMethod("interruptionEnded", null)
            }

            AudioManager.AUDIOFOCUS_LOSS -> {
                pauseForSystem("interruptionBegan", mayResume = false)
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK,
            -> pauseForSystem("interruptionBegan", mayResume = true)
        }
    }
    private val mediaControllerListener = object : Player.Listener {
        override fun onMediaItemTransition(mediaItem: Media3MediaItem?, reason: Int) {
            val mediaId = mediaItem?.mediaId.orEmpty()
            if (mediaId.isBlank()) {
                return
            }
            val restarted = mediaId == currentPlaybackMediaId &&
                (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                    reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK) &&
                (playbackPrioritizeQueue || (playbackShuffleEnabled &&
                    playbackCatalog.any { (it.mediaMetadata.extras?.getInt("shuffleWeight", 1) ?: 1) > 1 }))
            val natural = reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                reason == Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT
            completionEventSent = false
            currentPlaybackMediaId = mediaId
            currentPlaybackKind = mediaItem?.mediaMetadata?.extras
                ?.getString("kind")
                .orEmpty()
            playbackChannel?.invokeMethod(
                "mediaItemChanged",
                mapOf(
                    "mediaId" to mediaId,
                    "restarted" to restarted,
                    "natural" to natural,
                ),
            )
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            updatePictureInPictureParams(isPlaying)
            playbackChannel?.invokeMethod(
                "nativePlaybackStateChanged",
                mapOf("isPlaying" to isPlaying),
            )
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            if (playbackState != Player.STATE_ENDED || completionEventSent) {
                return
            }
            completionEventSent = true
            playbackChannel?.invokeMethod(
                "completed",
                mapOf("mediaId" to currentPlaybackMediaId),
            )
        }

        override fun onPlayerError(error: PlaybackException) {
            Log.e("LumioPlayback", "${error.errorCodeName}: ${error.message}", error)
            playbackChannel?.invokeMethod(
                "error",
                mapOf(
                    "mediaId" to currentPlaybackMediaId,
                    "message" to (LumioPlaybackService.playbackFailureDetails
                        ?: "${error.errorCodeName}: ${error.message ?: "视频或音频加载失败。"}"),
                ),
            )
        }

        override fun onAudioSessionIdChanged(audioSessionId: Int) {
            applyEqualizer(audioSessionId)
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            if (videoSize.width <= 0 || videoSize.height <= 0) return
            // 解码器负责 Surface 缓冲尺寸；此回调只报告展示比例，不重配正在解码的纹理。
            playbackChannel?.invokeMethod(
                "videoSizeChanged",
                mapOf(
                    "mediaId" to currentPlaybackMediaId,
                    "aspectRatio" to videoSize.width.toDouble() * videoSize.pixelWidthHeightRatio /
                        videoSize.height.toDouble(),
                ),
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        portableBackup = LumioPortableBackupPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        appUpdate = LumioAppUpdatePlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        deviceTransfer = LumioDeviceTransferPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        MMKV.initialize(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lumio/audio_spectrum")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "configure" -> {
                        LumioPlaybackService.configureSpectrum(call.argument<Boolean>("enabled") == true)
                        result.success(null)
                    }
                    "read" -> result.success(LumioPlaybackService.readSpectrum())
                    else -> result.notImplemented()
                }
            }
        flutterTextureRegistry = flutterEngine.renderer
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, mediaLibraryChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "scan" -> scanMediaLibrary(call.arguments, result)
                    "cancelScan" -> {
                        scanCancelled.set(true)
                        result.success(null)
                    }
                    "restoreLastScan" -> restoreLastScan(result)
                    "searchDeviceFiles" -> searchDeviceFiles(call.arguments, result)
                    "loadArtwork" -> loadArtwork(call.arguments, result)
                    "performFileOperation" -> performMediaFileOperation(call.arguments, result)
                    "importLyrics" -> importLyrics(result)
                    "importLyricsText" -> importLyrics(result, true)
                    "importLyricsPackage" -> importLyrics(result, packageFile = true)
                    "lyricAudioFingerprints" -> lyricAudioFingerprints(call.arguments, result)
                    "backupMediaFingerprints" -> lyricAudioFingerprints(call.arguments, result, true)
                    "exportLyrics" -> exportLyrics(call.arguments, result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appStorageChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "loadPartition" -> loadAppStatePartition(call.arguments, result)
                    "savePartition" -> saveAppStatePartition(call.arguments, result)
                    "createBackup" -> createAppBackup(call.arguments, result)
                    "restoreLatestBackup" -> restoreLatestBackup(result)
                    "commitRestore" -> commitAppBackup(call.arguments, result)
                    "latestBackup" -> latestBackup(result)
                    "transferStorage" -> transferStorage(result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lumio/text_convert")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "convert" -> convertText(call.arguments, result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lumio/attachments")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> pickAttachments(call.arguments, result)
                    else -> result.notImplemented()
                }
            }
        playbackChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, playbackChannelName)
        playbackChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> playMedia(call.arguments, result)
                "updateQueue" -> updatePlaybackQueue(call.arguments, result)
                "openMediaPermissions" -> {
                    try {
                        startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")))
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("settingsUnavailable", "无法打开权限设置，请在系统设置中查看 Lumio 的媒体权限。", null)
                    }
                }
                "pause" -> pauseMedia(result)
                "resume" -> resumeMedia(result)
                "seek" -> seekMedia(call.arguments, result)
                "setSpeed" -> setPlaybackSpeed(call.arguments, result)
                "setEqualizerPreset" -> setEqualizerPreset(call.arguments, result)
                "setVolumeScale" -> setVolumeScale(call.arguments, result)
                "setCrossfadeDuration" -> setCrossfadeDuration(call.arguments, result)
                "setShuffleEnabled" -> setShuffleEnabled(call.arguments, result)
                "setShuffleWeights" -> setShuffleWeights(call.arguments, result)
                "setRepeatMode" -> setRepeatMode(call.arguments, result)
                "stop" -> stopMedia(result)
                "position" -> playbackPosition(result)
                "enterPictureInPicture" -> enterPip(result)
                "adjustBrightness" -> adjustBrightness(call.arguments, result)
                "adjustVolume" -> adjustVolume(call.arguments, result)
                "setVideoFullscreen" -> {
                    val enabled = (call.arguments as? Map<*, *>)?.get("enabled") == true
                    if (enabled && fullscreenBrightness == null) {
                        fullscreenBrightness = window.attributes.screenBrightness
                        gestureVolume = null
                        lastGestureVolume = null
                    } else if (!enabled) {
                        fullscreenBrightness?.let { original ->
                            val attributes = window.attributes
                            attributes.screenBrightness = original
                            window.attributes = attributes
                        }
                        fullscreenBrightness = null
                        gestureVolume = null
                        lastGestureVolume = null
                    }
                    result.success(null)
                }
                "share" -> shareMedia(call.arguments, result)
                "shareMany" -> shareManyMedia(call.arguments, result)
                else -> result.notImplemented()
            }
        }
        initializeMediaController()
    }

    private fun initializeMediaController() {
        val token = SessionToken(
            this,
            ComponentName(this, LumioPlaybackService::class.java),
        )
        val future = MediaController.Builder(this, token).buildAsync()
        mediaControllerFuture = future
        future.addListener(
            {
                try {
                    attachMediaController(future.get())
                } catch (_: Exception) {
                    // Method channel calls surface initialization failures to Flutter.
                }
            },
            ContextCompat.getMainExecutor(this),
        )
    }

    private fun transferStorage(result: MethodChannel.Result) {
        try {
            val root = TransferStoragePaths.root(noBackupFilesDir)
            result.success(mapOf(
                "path" to root.canonicalPath,
                "availableBytes" to android.os.StatFs(root.path).availableBytes,
            ))
        } catch (error: Exception) {
            result.error("transferStorageFailed", error.message, null)
        }
    }

    private fun attachMediaController(controller: MediaController) {
        if (mediaController === controller) {
            return
        }
        mediaController?.removeListener(mediaControllerListener)
        mediaController = controller
        playbackShuffleEnabled = controller.shuffleModeEnabled
        playbackRepeatMode = controller.repeatMode
        playbackCatalog = (0 until controller.mediaItemCount)
            .map(controller::getMediaItemAt).distinctBy { it.mediaId }
        controller.addListener(mediaControllerListener)
        controller.currentMediaItem?.let {
            mediaControllerListener.onMediaItemTransition(
                it,
                Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED,
            )
        }
        mediaControllerListener.onIsPlayingChanged(controller.isPlaying)
    }

    private fun withMediaController(
        result: MethodChannel.Result,
        errorCode: String,
        action: (MediaController) -> Any?,
    ) {
        val current = mediaController
        if (current != null) {
            completeControllerAction(result, errorCode, current, action)
            return
        }
        val future = mediaControllerFuture
        if (future == null) {
            result.error(errorCode, "Media3 controller is unavailable.", null)
            return
        }
        future.addListener(
            {
                try {
                    val controller = future.get()
                    attachMediaController(controller)
                    completeControllerAction(result, errorCode, controller, action)
                } catch (error: Exception) {
                    result.error(
                        errorCode,
                        error.cause?.message ?: error.message ?: "Media3 controller failed.",
                        null,
                    )
                }
            },
            ContextCompat.getMainExecutor(this),
        )
    }

    private fun completeControllerAction(
        result: MethodChannel.Result,
        errorCode: String,
        controller: MediaController,
        action: (MediaController) -> Any?,
    ) {
        try {
            result.success(action(controller))
        } catch (error: Exception) {
            Log.e("LumioPlayback", errorCode, error)
            result.error(errorCode, error.message ?: "Media3 operation failed.", null)
        }
    }

    private fun mediaUri(path: String): Uri {
        val parsed = Uri.parse(path)
        return if (parsed.scheme.isNullOrBlank()) Uri.fromFile(File(path)) else parsed
    }

    private fun shareMedia(arguments: Any?, result: MethodChannel.Result) {
        try {
            val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
            val mediaId = values["mediaId"]?.toString().orEmpty()
            val kind = values["kind"]?.toString().orEmpty()
            val title = values["title"]?.toString().orEmpty().ifBlank { "忆光媒体" }
            val uri = shareableMediaUri(mediaId, kind, values["path"]?.toString().orEmpty())
            if (uri == null) {
                result.error("shareUnsupported", "只能分享 Android 媒体库扫描到的本地媒体。", null)
                return
            }
            val mimeType = contentResolver.getType(uri) ?: if (kind == "video") "video/*" else "audio/*"
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_TITLE, title)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(intent, "分享媒体"))
            result.success(null)
        } catch (error: Exception) {
            result.error("shareFailed", error.message ?: "Share media failed.", null)
        }
    }

    private fun shareManyMedia(arguments: Any?, result: MethodChannel.Result) {
        try {
            val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
            val items = values["items"] as? List<*> ?: emptyList<Any?>()
            val uris = ArrayList<Uri>()
            items.forEach { rawItem ->
                val item = rawItem as? Map<*, *> ?: return@forEach
                val mediaId = item["mediaId"]?.toString().orEmpty()
                val kind = item["kind"]?.toString().orEmpty()
                shareableMediaUri(mediaId, kind, item["path"]?.toString().orEmpty())?.let { uris.add(it) }
            }
            if (uris.isEmpty()) {
                result.error("shareUnsupported", "没有可分享的 Android 媒体库文件。", null)
                return
            }
            val intent = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "*/*"
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(intent, "分享媒体"))
            result.success(null)
        } catch (error: Exception) {
            result.error("shareFailed", error.message ?: "Share media failed.", null)
        }
    }

    private fun shareableMediaUri(mediaId: String, kind: String, path: String): Uri? {
        if (!mediaId.startsWith("transfer-")) return mediaStoreUri(mediaId, kind)
        val file = File(path)
        val root = File(noBackupFilesDir, "lumio_transfer/received").canonicalFile
        require(file.canonicalPath == file.absolutePath && file.canonicalFile.parentFile == root &&
            file.isFile && file.nameWithoutExtension == mediaId.removePrefix("transfer-")) {
            "接收文件不存在或不在允许的目录中。"
        }
        return androidx.core.content.FileProvider.getUriForFile(this, "$packageName.received", file)
    }

    private fun mediaStoreUri(mediaId: String, kind: String): Uri? {
        val numericId = mediaId.substringAfterLast('-', missingDelimiterValue = "")
            .toLongOrNull() ?: return null
        val baseUri = when (kind) {
            "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            else -> return null
        }
        return Uri.withAppendedPath(baseUri, numericId.toString())
    }

    private fun mediaStoreUri(mediaId: String): Uri? {
        val kind = when {
            mediaId.contains("-audio-") -> "audio"
            mediaId.contains("-video-") -> "video"
            else -> return null
        }
        return mediaStoreUri(mediaId, kind)
    }

    private fun performMediaFileOperation(arguments: Any?, result: MethodChannel.Result) {
        if (pendingFileOperation != null) {
            result.error("operationInProgress", "已有文件操作正在等待系统授权。", null)
            return
        }
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val type = values["type"]?.toString().orEmpty()
        val mediaIds = (values["mediaIds"] as? List<*>)
            ?.mapNotNull { it?.toString()?.takeIf(String::isNotBlank) }
            ?.distinct()
            .orEmpty()
        val displayName = values["displayName"]?.toString()?.trim().orEmpty()
        val relativePath = values["relativePath"]?.toString()?.trim().orEmpty()
        val title = values["title"]?.toString()?.trim().orEmpty()
        val artist = values["artist"]?.toString()?.trim().orEmpty()
        val album = values["album"]?.toString()?.trim().orEmpty()
        val expectedPath = values["expectedPath"] as? String ?: ""
        if (
            mediaIds.isEmpty() ||
            type !in setOf("rename", "move", "writeTags", "delete") ||
            (type == "delete" && (mediaIds.size != 1 ||
                !mediaIds.first().matches(Regex("android-audio-[0-9]+")) ||
                !expectedPath.startsWith("/"))) ||
            (type == "rename" && (mediaIds.size != 1 || !isSafeDisplayName(displayName))) ||
            (type == "move" && !isSafeRelativePath(relativePath)) ||
            (type == "writeTags" && (
                mediaIds.size != 1 ||
                    listOf(title, artist, album).all(String::isBlank)
                ))
        ) {
            result.success(fileOperationResult("failed", "文件操作参数无效。"))
            return
        }
        val uris = mediaIds.mapNotNull(::mediaStoreUri)
        if (uris.size != mediaIds.size) {
            result.success(fileOperationResult("failed", "只能操作 Android MediaStore 中的媒体。"))
            return
        }
        val pending = PendingMediaFileOperation(
            type = type,
            mediaIds = mediaIds,
            displayName = displayName,
            relativePath = relativePath,
            title = title,
            artist = artist,
            album = album,
            expectedPath = expectedPath,
            result = result,
        )
        if (type == "delete" && !matchesMediaStorePath(uris.single(), expectedPath)) {
            result.success(fileOperationResult("failed", "歌曲文件不存在或位置已变化。"))
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            requestMediaStoreApproval(pending, uris)
            return
        }
        if (type == "delete" && Build.VERSION.SDK_INT <= Build.VERSION_CODES.P &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
            pendingFileOperation = pending
            requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), legacyDeletePermissionRequestCode)
            return
        }
        completeFileOperationOrRequestAccess(pending, uris)
    }

    private fun completeFileOperationOrRequestAccess(pending: PendingMediaFileOperation, uris: List<Uri>) {
        val result = pending.result
        try {
            completeMediaFileOperation(pending, uris)
        } catch (error: RecoverableSecurityException) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                try {
                    pendingFileOperation = pending
                    startIntentSenderForResult(
                        error.userAction.actionIntent.intentSender,
                        fileOperationRequestCode,
                        null,
                        0,
                        0,
                        0,
                    )
                } catch (launchError: Exception) {
                    pendingFileOperation = null
                    result.success(fileOperationResult("failed", launchError.message ?: "无法启动系统文件授权。"))
                }
            } else {
                result.success(
                    fileOperationResult(
                        "failed",
                        error.message ?: "系统拒绝了文件操作。",
                    ),
                )
            }
        } catch (error: Exception) {
            result.success(
                fileOperationResult(
                    "failed",
                    error.message ?: "文件操作失败。",
                ),
            )
        }
    }

    private fun requestMediaStoreApproval(
        operation: PendingMediaFileOperation,
        uris: List<Uri>,
    ) {
        try {
            val pendingIntent = if (operation.type == "delete") {
                MediaStore.createDeleteRequest(contentResolver, uris)
            } else {
                MediaStore.createWriteRequest(contentResolver, uris)
            }
            pendingFileOperation = operation
            startIntentSenderForResult(
                pendingIntent.intentSender,
                fileOperationRequestCode,
                null,
                0,
                0,
                0,
            )
        } catch (error: Exception) {
            pendingFileOperation = null
            operation.result.success(
                fileOperationResult(
                    "failed",
                    error.message ?: "无法启动系统文件授权。",
                ),
            )
        }
    }

    private fun completeMediaFileOperation(
        operation: PendingMediaFileOperation,
        uris: List<Uri> = operation.mediaIds.mapNotNull(::mediaStoreUri),
    ) {
        if (operation.type == "delete") {
            val uri = uris.single()
            if (matchesMediaStorePath(uri, operation.expectedPath) &&
                contentResolver.delete(uri, null, null) > 0) {
                finishDeletedSong(operation)
            } else {
                operation.result.success(fileOperationResult("failed", "没有删除歌曲文件。"))
            }
            return
        }
        val affectedIds = mutableListOf<String>()
        operation.mediaIds.zip(uris).forEach { (mediaId, uri) ->
            val changed = when (operation.type) {
                "rename" -> contentResolver.update(
                    uri,
                    ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, operation.displayName)
                    },
                    null,
                    null,
                )
                "move" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        0
                    } else {
                        contentResolver.update(
                            uri,
                            ContentValues().apply {
                                put(MediaStore.MediaColumns.RELATIVE_PATH, operation.relativePath)
                            },
                            null,
                            null,
                        )
                    }
                }
                "writeTags" -> writeMp3Tags(
                    uri,
                    title = operation.title,
                    artist = operation.artist,
                    album = operation.album,
                )
                else -> 0
            }
            if (changed > 0) {
                affectedIds.add(mediaId)
            }
        }
        val status = if (affectedIds.isNotEmpty()) "completed" else "failed"
        val message = when {
            affectedIds.isEmpty() -> "没有媒体文件被修改。"
            operation.type == "rename" -> "文件已重命名。"
            operation.type == "writeTags" -> "MP3 标签已写入源文件。"
            else -> "已移动 ${affectedIds.size} 个媒体文件。"
        }
        operation.result.success(fileOperationResult(status, message, affectedIds))
    }

    private fun matchesMediaStorePath(uri: Uri, path: String): Boolean = try {
        contentResolver.query(uri, arrayOf(MediaStore.Audio.Media.DATA), null, null, null)?.use {
            it.moveToFirst() && it.getString(0) == path
        } ?: false
    } catch (_: SecurityException) {
        false
    }

    private fun finishDeletedSong(operation: PendingMediaFileOperation) {
        // The file is already deleted. Snapshot cleanup must not turn success into failure.
        runCatching {
            val file = snapshotFile()
            if (file.exists()) {
                val root = JSONObject(file.readText())
                val audio = root.optJSONArray("audioItems")
                if (audio != null) {
                    for (index in audio.length() - 1 downTo 0) {
                        if (audio.optJSONObject(index)?.optString("id") == operation.mediaIds.single()) {
                            audio.remove(index)
                        }
                    }
                    file.writeText(root.toString())
                }
            }
        }
        operation.result.success(fileOperationResult("completed", "已永久删除歌曲文件。", operation.mediaIds))
    }

    private fun fileOperationResult(
        status: String,
        message: String,
        affectedMediaIds: List<String> = emptyList(),
    ): Map<String, Any?> {
        return mapOf(
            "status" to status,
            "message" to message,
            "affectedMediaIds" to affectedMediaIds,
        )
    }

    private fun isSafeDisplayName(value: String): Boolean {
        return value.isNotBlank() &&
            value !in setOf(".", "..") &&
            !value.contains('/') &&
            !value.contains('\\')
    }

    private fun isSafeRelativePath(value: String): Boolean {
        if (value.isBlank() || value.startsWith('/') || value.contains('\\')) {
            return false
        }
        return value.split('/')
            .filter(String::isNotBlank)
            .all { it !in setOf(".", "..") }
    }

    private fun writeMp3Tags(
        uri: Uri,
        title: String,
        artist: String,
        album: String,
    ): Int {
        val displayName = mediaDisplayName(uri)
        if (!displayName.endsWith(".mp3", ignoreCase = true)) {
            throw IllegalArgumentException("当前仅支持写入 MP3 标签。")
        }
        val token = System.nanoTime().toString()
        val inputFile = File(cacheDir, "lumio-tag-$token-input.mp3")
        val outputFile = File(cacheDir, "lumio-tag-$token-output.mp3")
        try {
            contentResolver.openInputStream(uri)?.use { input ->
                inputFile.outputStream().use(input::copyTo)
            } ?: throw IllegalStateException("无法读取 MP3 文件。")
            val mp3File = Mp3File(inputFile.absolutePath)
            val tag = if (mp3File.hasId3v2Tag()) {
                mp3File.id3v2Tag
            } else {
                ID3v24Tag().also { mp3File.id3v2Tag = it }
            }
            if (title.isNotBlank()) {
                tag.title = title
            }
            if (artist.isNotBlank()) {
                tag.artist = artist
            }
            if (album.isNotBlank()) {
                tag.album = album
            }
            mp3File.save(outputFile.absolutePath)
            try {
                contentResolver.openOutputStream(uri, "rwt")?.use { output ->
                    outputFile.inputStream().use { it.copyTo(output) }
                } ?: throw IllegalStateException("无法写入 MP3 文件。")
            } catch (error: Exception) {
                contentResolver.openOutputStream(uri, "rwt")?.use { output ->
                    inputFile.inputStream().use { it.copyTo(output) }
                }
                throw error
            }
            contentResolver.update(
                uri,
                ContentValues().apply {
                    if (title.isNotBlank()) {
                        put(MediaStore.Audio.Media.TITLE, title)
                    }
                    if (artist.isNotBlank()) {
                        put(MediaStore.Audio.Media.ARTIST, artist)
                    }
                    if (album.isNotBlank()) {
                        put(MediaStore.Audio.Media.ALBUM, album)
                    }
                },
                null,
                null,
            )
            return 1
        } finally {
            inputFile.delete()
            outputFile.delete()
        }
    }

    private fun mediaDisplayName(uri: Uri): String {
        return contentResolver.query(
            uri,
            arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0).orEmpty() else ""
        }.orEmpty()
    }

    private fun createAppBackup(arguments: Any?, result: MethodChannel.Result) {
        try {
            val value = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
            val text = JSONObject(value).toString()
            val file = File(backupDirectory(), "lumio-backup-${System.currentTimeMillis()}.json")
            file.writeText(text)
            result.success(backupInfo(file))
        } catch (error: Exception) {
            result.error("backupFailed", error.message ?: "Create backup failed.", null)
        }
    }

    private fun restoreLatestBackup(result: MethodChannel.Result) {
        try {
            val file = latestBackupFile()
            if (file == null) {
                result.success(null)
                return
            }
            val text = file.readText()
            val value = LumioMetadataRepair.library(JSONObject(text).toMap())
            result.success(value)
        } catch (error: Exception) {
            result.error("restoreFailed", error.message ?: "Restore backup failed.", null)
        }
    }

    private fun latestBackup(result: MethodChannel.Result) {
        result.success(latestBackupFile()?.let { backupInfo(it) })
    }

    private fun commitAppBackup(arguments: Any?, result: MethodChannel.Result) {
        try {
            val partitions = (arguments as Map<*, *>)["partitions"] as Map<*, *>
            LumioPortableBackupPlugin.commitPartitions(appStateStorage(), appStatePartitions.associateWith { name ->
                JSONObject(partitions[name] as Map<*, *>).toString()
            })
            result.success(null)
        } catch (error: Exception) {
            val code = if (error is LumioPortableBackupPlugin.Companion.RollbackFailed) "rollbackFailed" else "backupCommit"
            result.error(code, error.message, null)
        }
    }

    override fun onDestroy() {
        portableBackup?.close()
        appUpdate?.close()
        LumioPlaybackService.configureSpectrum(false)
        deviceTransfer?.dispose()
        pendingLyricsExport?.result?.success(mapOf("status" to "cancelled", "message" to "应用已关闭，导出中断。"))
        pendingLyricsExport = null
        pendingPlaybackResult?.error("playCancelled", "授权过程中播放已取消，请重新播放。", null)
        pendingPlaybackResult = null
        pendingPlaybackArguments = null
        pendingFileOperation?.result?.success(
            fileOperationResult("cancelled", "Activity 已关闭，文件操作未完成。"),
        )
        pendingFileOperation = null
        pendingLyricsImportResult?.success(
            lyricsImportResult("cancelled", "Activity 已关闭，歌词导入未完成。"),
        )
        pendingLyricsImportResult = null
        equalizer?.release()
        equalizer = null
        releaseVideoSurface()
        mediaController?.removeListener(mediaControllerListener)
        mediaController = null
        mediaControllerFuture?.let(MediaController::releaseFuture)
        mediaControllerFuture = null
        flutterTextureRegistry = null
        playbackChannel = null
        mediaScanExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onStop() {
        LumioPlaybackService.configureSpectrum(false)
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handlePlaybackIntent(intent)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == attachmentsRequestCode) {
            completeAttachments(resultCode, data)
            return
        }
        if (portableBackup?.onActivityResult(requestCode, resultCode, data) == true) return
        if (deviceTransfer?.onActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode == lyricsExportRequestCode) {
            completeLyricsExport(resultCode, data)
            return
        }
        if (requestCode == lyricsPickerRequestCode) {
            completeLyricsImport(resultCode, data)
            return
        }
        if (requestCode != fileOperationRequestCode) {
            return
        }
        val operation = pendingFileOperation ?: return
        pendingFileOperation = null
        if (resultCode != Activity.RESULT_OK) {
            operation.result.success(
                fileOperationResult("cancelled", "已取消系统文件授权。"),
            )
            return
        }
        if (operation.type == "delete" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // createDeleteRequest performs the deletion before delivering RESULT_OK.
            finishDeletedSong(operation)
            return
        }
        try {
            completeMediaFileOperation(operation)
        } catch (error: Exception) {
            operation.result.success(
                fileOperationResult(
                    "failed",
                    error.message ?: "文件操作失败。",
                ),
            )
        }
    }

    private fun importLyrics(result: MethodChannel.Result, plainText: Boolean = false, packageFile: Boolean = false) {
        if (pendingLyricsImportResult != null) {
            result.success(lyricsImportResult("failed", "已有歌词文件正在选择中。"))
            return
        }
        pendingLyricsImportResult = result
        pendingLyricsPlainText = plainText
        pendingLyricsPackage = packageFile
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        try {
            startActivityForResult(
                Intent.createChooser(intent, if (packageFile) "选择 ZIP 歌词包" else if (plainText) "选择 TXT 歌词文本" else "选择 LRC 歌词文件"),
                lyricsPickerRequestCode,
            )
        } catch (error: Exception) {
            pendingLyricsImportResult = null
            result.success(
                lyricsImportResult(
                    "failed",
                    error.message ?: "无法打开歌词文件选择器。",
                ),
            )
        }
    }

    private fun lyricAudioFingerprints(arguments: Any?, result: MethodChannel.Result, includeVideo: Boolean = false) {
        val items = (arguments as? Map<*, *>)?.get("items") as? List<*> ?: emptyList<Any>()
        if (items.size > 5000) { result.error("invalidArguments", "单次最多检查 5000 首音频。", null); return }
        mediaScanExecutor.execute {
            val hashes = mutableMapOf<String, String>()
            for (raw in items) {
                val item = raw as? Map<*, *> ?: continue
                val id = item["id"] as? String ?: continue
                val path = item["path"] as? String ?: continue
                val uri = mediaStoreUri(id, if (includeVideo && item["kind"] == "video") "video" else "audio") ?: continue
                try {
                    fun identity(): Pair<Long, Long>? = contentResolver.query(uri,
                        arrayOf(MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED),
                        null, null, null)?.use { cursor ->
                        if (cursor.moveToFirst()) Pair(cursor.getLong(0), cursor.getLong(1)) else null
                    }
                    val before = identity() ?: continue
                    if (before.first <= 0 || before.first > 512L * 1024 * 1024) continue
                    val digest = MessageDigest.getInstance("SHA-256")
                    var count = 0L
                    contentResolver.openInputStream(uri)?.use { input ->
                        val buffer = ByteArray(256 * 1024)
                        while (true) {
                            val n = input.read(buffer)
                            if (n < 0) break
                            count += n
                            if (count > 512L * 1024 * 1024) break
                            digest.update(buffer, 0, n)
                        }
                    }
                    if (count == before.first && before == identity()) {
                        hashes[path] = "sha256:" + digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                    }
                } catch (_: Exception) { /* 无授权或文件变化时退回名称/别名匹配。 */ }
            }
            runOnUiThread { result.success(hashes) }
        }
    }

    private fun exportLyrics(arguments: Any?, result: MethodChannel.Result) {
        if (pendingLyricsExport != null) {
            result.success(mapOf("status" to "failed", "message" to "已有歌词正在导出。"))
            return
        }
        val args = arguments as? Map<*, *>
        val name = args?.get("fileName") as? String
        val bytes = args?.get("bytes") as? ByteArray
        if (name == null || name.contains('/') || name.contains('\\') ||
            (!name.endsWith(".lrc") && !name.endsWith(".zip")) ||
            bytes == null || bytes.isEmpty() || bytes.size > 32 * 1024 * 1024) {
            result.success(mapOf("status" to "failed", "message" to "歌词导出内容无效或超过 32 MB。"))
            return
        }
        pendingLyricsExport = PendingLyricsExport(result, bytes)
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = if (name.endsWith(".zip")) "application/zip" else "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, name)
        }
        try {
            startActivityForResult(intent, lyricsExportRequestCode)
        } catch (error: Exception) {
            pendingLyricsExport = null
            result.success(mapOf("status" to "failed", "message" to (error.message ?: "无法打开系统保存界面。")))
        }
    }

    private fun completeLyricsExport(resultCode: Int, data: Intent?) {
        val pending = pendingLyricsExport ?: return
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pendingLyricsExport = null
            pending.result.success(mapOf("status" to "cancelled", "message" to "已取消导出。"))
            return
        }
        mediaScanExecutor.execute {
            val response = try {
                val stream = contentResolver.openOutputStream(uri, "wt")
                    ?: throw java.io.IOException("无法打开目标文件。")
                stream.use { it.write(pending.bytes) }
                mapOf("status" to "completed", "message" to "歌词已保存。")
            } catch (error: Exception) {
                mapOf("status" to "failed", "message" to (error.message ?: "歌词保存失败，请重试。"))
            }
            runOnUiThread {
                if (pendingLyricsExport === pending) {
                    pendingLyricsExport = null
                    pending.result.success(response)
                }
            }
        }
    }

    private fun completeLyricsImport(resultCode: Int, data: Intent?) {
        val result = pendingLyricsImportResult ?: return
        val packageFile = pendingLyricsPackage
        val extension = if (packageFile) ".zip" else if (pendingLyricsPlainText) ".txt" else ".lrc"
        pendingLyricsImportResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(lyricsImportResult("cancelled", "已取消选择歌词文件。"))
            return
        }
        val uri = data.data!!
        mediaScanExecutor.execute {
            val response = try {
                val fileName = queryDisplayName(uri)
                if (!fileName.endsWith(extension, ignoreCase = true)) {
                    lyricsImportResult("failed", "请选择 $extension 格式的歌词文件。")
                } else if (packageFile) {
                    val bytes = contentResolver.openInputStream(uri)?.use { input ->
                        val output = ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            require(output.size() + count <= 32 * 1024 * 1024) { "歌词包不能超过 32 MiB。" }
                            output.write(buffer, 0, count)
                        }
                        output.toByteArray()
                    } ?: throw IllegalStateException("无法打开歌词包。")
                    mapOf("status" to "completed", "fileName" to fileName, "bytes" to bytes)
                } else {
                    val text = readLyricsText(uri)
                    lyricsImportResult(
                        status = "completed",
                        message = "歌词文件已读取。",
                        fileName = fileName,
                        lyricsText = text,
                    )
                }
            } catch (error: Exception) {
                lyricsImportResult(
                    "failed",
                    error.message ?: "歌词文件读取失败。",
                )
            }
            runOnUiThread { result.success(response) }
        }
    }

    /** 简体/繁体互转，使用系统 ICU；Android 10 以下不支持时明确报错。 */
    private fun convertText(arguments: Any?, result: MethodChannel.Result) {
        val args = arguments as? Map<*, *>
        val text = args?.get("text") as? String
        if (text == null) {
            result.error("invalidArguments", "缺少要转换的文本。", null)
            return
        }
        val toTraditional = (args["to"] as? String ?: "traditional") == "traditional"
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.Q) {
            result.error("unsupported", "当前系统版本不支持繁简转换。", null)
            return
        }
        try {
            val id = if (toTraditional) "Simplified-Traditional" else "Traditional-Simplified"
            val converter = android.icu.text.Transliterator.getInstance(id)
            result.success(converter.transliterate(text))
        } catch (error: Exception) {
            result.error("convertFailed", error.message ?: "繁简转换失败。", null)
        }
    }

    private fun pickAttachments(arguments: Any?, result: MethodChannel.Result) {
        if (pendingAttachments != null) {
            result.success(
                listOf(mapOf("name" to "", "kind" to "rejected", "message" to "请先完成当前的文件选择。")),
            )
            return
        }
        val imagesOnly = (arguments as? Map<*, *>)?.get("mode") == "image"
        pendingAttachments = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = if (imagesOnly) "image/*" else "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            if (!imagesOnly) {
                putExtra(
                    Intent.EXTRA_MIME_TYPES,
                    arrayOf("image/*", "audio/*", "video/*", "text/*"),
                )
            }
        }
        try {
            startActivityForResult(intent, attachmentsRequestCode)
        } catch (error: Exception) {
            pendingAttachments = null
            result.success(
                listOf(mapOf("name" to "", "kind" to "rejected", "message" to "无法打开系统文件选择器。")),
            )
        }
    }

    private fun completeAttachments(resultCode: Int, data: Intent?) {
        val result = pendingAttachments ?: return
        pendingAttachments = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) clip.getItemAt(index)?.uri?.let(uris::add)
        }
        data.data?.let(uris::add)
        if (uris.isEmpty()) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        mediaScanExecutor.execute {
            val items = uris.map { describeAttachment(it) }
            runOnUiThread { result.success(items) }
        }
    }

    private fun describeAttachment(uri: Uri): Map<String, Any?> {
        val name = queryDisplayName(uri)
        val mime = contentResolver.getType(uri).orEmpty()
        val extension = name.substringAfterLast('.', "").lowercase()
        val isImage = mime.startsWith("image/")
        val isLyrics = !isImage && (mime.startsWith("text/") || extension == "lrc" || extension == "txt")
        val isMedia = !isImage && !isLyrics &&
            (mime.startsWith("audio/") || mime.startsWith("video/"))
        return try {
            when {
                isImage -> mapOf(
                    "name" to name,
                    "kind" to "image",
                    "extension" to extension,
                    "bytes" to readAttachmentBytes(uri, 20L * 1024 * 1024, "图片"),
                )
                isLyrics -> mapOf(
                    "name" to name,
                    "kind" to "lyrics",
                    "extension" to extension,
                    "bytes" to readAttachmentBytes(uri, 8L * 1024 * 1024, "歌词"),
                )
                isMedia -> {
                    val target = File(cacheDir, "lumio-attachments-${System.nanoTime()}.${extension.ifEmpty { "bin" }}")
                    contentResolver.openInputStream(uri)?.use { input ->
                        target.outputStream().use { output -> input.copyTo(output) }
                    } ?: throw IllegalStateException("无法读取媒体文件。")
                    val retriever = MediaMetadataRetriever()
                    val durationMs = try {
                        retriever.setDataSource(target.absolutePath)
                        retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                            ?.toLongOrNull() ?: 0L
                    } catch (_: Exception) {
                        0L
                    } finally {
                        retriever.release()
                    }
                    mapOf(
                        "name" to name,
                        "kind" to "media",
                        "extension" to extension,
                        "path" to target.absolutePath,
                        "durationMs" to durationMs,
                    )
                }
                else -> mapOf("name" to name, "kind" to "rejected", "message" to "不支持这种文件类型。")
            }
        } catch (error: Exception) {
            mapOf("name" to name, "kind" to "rejected", "message" to (error.message ?: "读取失败。"))
        }
    }

    private fun readAttachmentBytes(uri: Uri, limit: Long, label: String): ByteArray {
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("无法打开${label}文件。")
        return input.use { stream ->
            ByteArrayOutputStream().use { output ->
                val buffer = ByteArray(8192)
                var total = 0L
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > limit) throw IllegalArgumentException("${label}不能超过 ${limit / (1024 * 1024)} MB。")
                    output.write(buffer, 0, read)
                }
                output.toByteArray()
            }
        }
    }

    private fun queryDisplayName(uri: Uri): String {
        contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (index >= 0 && cursor.moveToFirst()) {
                cursor.getString(index)?.takeIf(String::isNotBlank)?.let { return it }
            }
        }
        return uri.lastPathSegment.orEmpty()
    }

    private fun readLyricsText(uri: Uri): String {
        val maximumBytes = 2 * 1024 * 1024
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("无法打开歌词文件。")
        return input.use { stream ->
            ByteArrayOutputStream().use { output ->
                val buffer = ByteArray(8192)
                var totalBytes = 0
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    totalBytes += read
                    if (totalBytes > maximumBytes) {
                        throw IllegalArgumentException("歌词文件不能超过 2 MB。")
                    }
                    output.write(buffer, 0, read)
                }
                val bytes = output.toByteArray()
                when {
                    bytes.size >= 2 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xFE.toByte() ->
                        String(bytes, 2, bytes.size - 2, Charsets.UTF_16LE)
                    bytes.size >= 2 && bytes[0] == 0xFE.toByte() && bytes[1] == 0xFF.toByte() ->
                        String(bytes, 2, bytes.size - 2, Charsets.UTF_16BE)
                    else -> String(bytes, Charsets.UTF_8).removePrefix("\uFEFF")
                }
            }
        }
    }

    private fun lyricsImportResult(
        status: String,
        message: String,
        fileName: String = "",
        lyricsText: String = "",
    ): Map<String, Any> = mapOf(
        "status" to status,
        "message" to message,
        "fileName" to fileName,
        "lyricsText" to lyricsText,
    )

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (
            Build.VERSION.SDK_INT in Build.VERSION_CODES.O until Build.VERSION_CODES.S &&
            currentPlaybackKind == "video" &&
            mediaController?.isPlaying == true &&
            !isInPipMode
        ) {
            enterPipInternal()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        isInPipMode = isInPictureInPictureMode
        playbackChannel?.invokeMethod(
            "pipModeChanged",
            mapOf("isInPictureInPicture" to isInPictureInPictureMode),
        )
    }

    private fun scanMediaLibrary(arguments: Any?, result: MethodChannel.Result) {
        val grantedKinds = grantedMediaKinds()
        if (grantedKinds.isEmpty()) {
            pendingScanResult = result
            pendingScanArguments = arguments
            scanCancelled.set(false)
            requestPermissions(requiredMediaPermissions(), permissionRequestCode)
            return
        }

        scanCancelled.set(false)
        val filter = ScanFilter.from(arguments)
        mediaScanExecutor.execute {
            val response = try {
                val audioItems = if ("audio" in grantedKinds) queryAudio(filter) else emptyList()
                val videoItems = if (!scanCancelled.get() && "video" in grantedKinds) {
                    queryVideo(filter)
                } else {
                    emptyList()
                }
                if (scanCancelled.get()) {
                    mapOf(
                        "status" to "cancelled",
                        "message" to "已取消扫描，媒体库保持不变。",
                        "audioItems" to emptyList<Map<String, Any?>>(),
                        "videoItems" to emptyList<Map<String, Any?>>(),
                    )
                } else {
                    if (grantedKinds.size == 2) saveScanSnapshot(audioItems, videoItems)
                    mapOf(
                        "status" to "completed",
                        "audioItems" to audioItems,
                        "videoItems" to videoItems,
                        "authoritativeKinds" to grantedKinds,
                    )
                }
            } catch (error: Exception) {
                mapOf(
                    "status" to "failed",
                    "message" to (error.message ?: "MediaStore scan failed."),
                    "audioItems" to emptyList<Map<String, Any?>>(),
                    "videoItems" to emptyList<Map<String, Any?>>(),
                )
            }
            runOnUiThread {
                result.success(response)
            }
        }
    }

    /** 在当前设备的 MediaStore 里按文件名找音频/视频，供智能体回答「设备上有没有」。 */
    private fun searchDeviceFiles(arguments: Any?, result: MethodChannel.Result) {
        val args = arguments as? Map<*, *>
        val keyword = (args?.get("keyword") as? String)?.trim().orEmpty()
        val limit = ((args?.get("limit") as? Int) ?: 20).coerceIn(1, 50)
        if (keyword.isEmpty()) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        mediaScanExecutor.execute {
            val hits = mutableListOf<Map<String, Any?>>()
            val like = "%$keyword%"
            val collections = listOf(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI to "audio",
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI to "video",
            )
            val projection = arrayOf(
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.DATA,
                MediaStore.MediaColumns.SIZE,
            )
            for ((collection, kind) in collections) {
                if (hits.size >= limit) break
                try {
                    contentResolver.query(
                        collection,
                        projection,
                        "${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ?",
                        arrayOf(like),
                        null,
                    )?.use { cursor ->
                        while (cursor.moveToNext() && hits.size < limit) {
                            val name = cursor.getString(0) ?: continue
                            val path = cursor.getString(1) ?: continue
                            val size = cursor.getLong(2)
                            hits.add(
                                mapOf(
                                    "name" to name,
                                    "path" to path,
                                    "folder" to path.substringBeforeLast('/', ""),
                                    "kind" to kind,
                                    "sizeBytes" to size,
                                ),
                            )
                        }
                    }
                } catch (_: Exception) {
                    // 个别设备不返回 DATA 列，忽略这一类型即可。
                }
            }
            runOnUiThread { result.success(hits) }
        }
    }

    private fun loadArtwork(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val mediaId = values["mediaId"]?.toString().orEmpty()
        val kind = values["kind"]?.toString().orEmpty()
        val uri = mediaStoreUri(mediaId, kind)
        if (uri == null) {
            result.success(null)
            return
        }
        mediaScanExecutor.execute {
            val bytes = extractArtworkBytes(uri, kind)
            runOnUiThread {
                result.success(bytes)
            }
        }
    }

    private fun extractArtworkBytes(uri: Uri, kind: String): ByteArray? {
        val retriever = MediaMetadataRetriever()
        var bitmap: Bitmap? = null
        return try {
            retriever.setDataSource(this, uri)
            bitmap = if (kind == "audio") {
                retriever.embeddedPicture?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
            } else {
                retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            }
            val source = bitmap ?: return null
            val scaled = scaleArtworkBitmap(source, 512)
            ByteArrayOutputStream().use { output ->
                scaled.compress(Bitmap.CompressFormat.JPEG, 84, output)
                output.toByteArray()
            }.also {
                if (scaled !== source) {
                    scaled.recycle()
                }
            }
        } catch (_: Exception) {
            null
        } finally {
            bitmap?.recycle()
            retriever.release()
        }
    }

    private fun scaleArtworkBitmap(source: Bitmap, maxEdge: Int): Bitmap {
        val largestEdge = maxOf(source.width, source.height)
        if (largestEdge <= maxEdge) {
            return source
        }
        val scale = maxEdge.toFloat() / largestEdge.toFloat()
        return Bitmap.createScaledBitmap(
            source,
            (source.width * scale).toInt().coerceAtLeast(1),
            (source.height * scale).toInt().coerceAtLeast(1),
            true,
        )
    }

    private fun restoreLastScan(result: MethodChannel.Result) {
        val file = snapshotFile()
        if (!file.exists()) {
            result.success(
                mapOf(
                    "status" to "empty",
                    "message" to "No media library snapshot.",
                    "audioItems" to emptyList<Map<String, Any?>>(),
                    "videoItems" to emptyList<Map<String, Any?>>(),
                ),
            )
            return
        }

        try {
            val root = JSONObject(file.readText())
            result.success(
                mapOf(
                    "status" to "completed",
                    "message" to "Restored media library snapshot.",
                    "audioItems" to root.optJSONArray("audioItems").toMapList().map(LumioMetadataRepair::record),
                    "videoItems" to root.optJSONArray("videoItems").toMapList().map(LumioMetadataRepair::record),
                ),
            )
        } catch (error: Exception) {
            result.success(
                mapOf(
                    "status" to "failed",
                    "message" to (error.message ?: "Restore media library snapshot failed."),
                    "audioItems" to emptyList<Map<String, Any?>>(),
                    "videoItems" to emptyList<Map<String, Any?>>(),
                ),
            )
        }
    }

    private fun loadAppStatePartition(arguments: Any?, result: MethodChannel.Result) {
        try {
            val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
            val partition = values["partition"]?.toString().orEmpty()
            if (partition !in appStatePartitions) {
                result.error("invalidPartition", "Unknown app storage partition.", null)
                return
            }
            val value = synchronized(LumioPortableBackupPlugin.Companion) {
                val storage = appStateStorage()
                LumioPortableBackupPlugin.recover(storage)
                val key = partitionKey(partition)
                if (!storage.containsKey(key)) null else {
                    val text = checkNotNull(storage.decodeString(key)) { "应用分区存在但无法读取。" }
                    LumioMetadataRepair.library(JSONObject(text).toMap())
                }
            }
            result.success(value)
        } catch (error: org.json.JSONException) {
            result.error("malformed", "应用分区不是有效的 JSON 对象。", null)
        } catch (error: Exception) {
            result.error("loadFailed", error.message ?: "读取本地应用分区失败。", null)
        }
    }

    private fun saveAppStatePartition(arguments: Any?, result: MethodChannel.Result) {
        try {
            val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
            val partition = values["partition"]?.toString().orEmpty()
            if (partition !in appStatePartitions) {
                result.error("invalidPartition", "Unknown app storage partition.", null)
                return
            }
            val value = values["value"] as? Map<*, *> ?: emptyMap<String, Any?>()
            synchronized(LumioPortableBackupPlugin.Companion) {
                val storage = appStateStorage()
                LumioPortableBackupPlugin.recover(storage)
                check(storage.encode(partitionKey(partition), JSONObject(value).toString())) {
                    "本地存储写入失败。"
                }
            }
            result.success(null)
        } catch (error: Exception) {
            result.error("saveFailed", error.message ?: "Save app state failed.", null)
        }
    }

    private fun media3Items(arguments: Any?): List<Media3MediaItem> {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val rawItems = values["items"] as? List<*> ?: emptyList<Any?>()
        return rawItems.mapNotNull { raw ->
            val item = raw as? Map<*, *> ?: return@mapNotNull null
            val path = item["path"]?.toString().orEmpty()
            val mediaId = item["mediaId"]?.toString().orEmpty()
            if (path.isBlank() || mediaId.isBlank()) return@mapNotNull null
            val kind = item["kind"]?.toString().orEmpty()
            val extras = Bundle().apply {
                putString("kind", kind)
                putInt(
                    "shuffleWeight",
                    if (kind == "audio") {
                        ((item["shuffleWeight"] as? Number)?.toInt() ?: 1).coerceIn(1, 10)
                    } else {
                        1
                    },
                )
            }
            Media3MediaItem.Builder()
                .setMediaId(mediaId)
                .setUri(
                    if (Uri.parse(path).scheme == "content") Uri.parse(path)
                    else scannedMediaId(mediaId, kind)?.let { id ->
                        val base = if (kind == "video") {
                            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                        } else {
                            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                        }
                        Uri.withAppendedPath(base, id.toString())
                    } ?: mediaUri(path),
                )
                .setMediaMetadata(
                    Media3MediaMetadata.Builder()
                        .setTitle(item["title"]?.toString().orEmpty().ifBlank { "忆光" })
                        .setArtist(item["artist"]?.toString().orEmpty().ifBlank { "本地媒体" })
                        .setAlbumTitle(item["album"]?.toString().orEmpty())
                        .setExtras(extras)
                        .build(),
                )
                .build()
        }
    }

    private fun updatePlaybackQueue(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val mediaItems = media3Items(values)
        if (mediaItems.isEmpty()) {
            result.error("invalidQueue", "Media3 queue is empty.", null)
            return
        }
        val currentIndex = ((values["currentIndex"] as? Number)?.toInt()
            ?: values["currentIndex"]?.toString()?.toIntOrNull()
            ?: 0).coerceIn(0, mediaItems.lastIndex)
        withMediaController(result, "queueUpdateFailed") { controller ->
            if (controller.currentMediaItem?.mediaId == mediaItems[currentIndex].mediaId) {
                playbackCatalog = mediaItems
                playbackPrioritizeQueue = values["prioritizeQueue"] == true
                val items = weightedPlaybackItems()
                val targetIndex = items.indexOfFirst { it.mediaId == mediaItems[currentIndex].mediaId }
                val playingIndex = controller.currentMediaItemIndex
                // Edit around the active MediaSource so its decoder and position are retained.
                val upcoming = items.drop(targetIndex + 1)
                val existing = (playingIndex + 1 until controller.mediaItemCount)
                    .map(controller::getMediaItemAt)
                if (existing.map { it.mediaId } != upcoming.map { it.mediaId }) {
                    controller.replaceMediaItems(playingIndex + 1, controller.mediaItemCount, upcoming)
                }
                if (!playbackPrioritizeQueue) {
                    controller.replaceMediaItems(0, playingIndex, items.take(targetIndex))
                }
                applyPlaybackOrder(controller)
            }
            null
        }
    }

    private fun playMedia(arguments: Any?, result: MethodChannel.Result, requestAccess: Boolean = true) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val rawItems = values["items"] as? List<*> ?: emptyList<Any?>()
        val selectedIndex = ((values["currentIndex"] as? Number)?.toInt() ?: 0)
            .coerceIn(0, (rawItems.size - 1).coerceAtLeast(0))
        val selected = rawItems.getOrNull(selectedIndex) as? Map<*, *>
        val selectedKind = selected?.get("kind")?.toString().orEmpty()
        if (requestAccess && selected != null &&
            scannedMediaId(selected["mediaId"]?.toString().orEmpty(), selectedKind) != null) {
            val permission = if (Build.VERSION.SDK_INT >= 33) {
                if (selectedKind == "video") Manifest.permission.READ_MEDIA_VIDEO else Manifest.permission.READ_MEDIA_AUDIO
            } else Manifest.permission.READ_EXTERNAL_STORAGE
            val partialVideoAccess = selectedKind == "video" && Build.VERSION.SDK_INT >= 34 &&
                checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED
            if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED && !partialVideoAccess) {
                if (pendingPlaybackResult != null) {
                    result.error("permissionPending", "正在等待媒体访问授权，请先完成系统确认。", null)
                    return
                }
                pendingPlaybackResult = result
                pendingPlaybackArguments = arguments
                val permissions = if (selectedKind == "video" && Build.VERSION.SDK_INT >= 34)
                    arrayOf(permission, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) else arrayOf(permission)
                requestPermissions(permissions, playbackPermissionRequestCode)
                return
            }
        }
        val mediaItems = media3Items(values)
        val currentIndex = ((values["currentIndex"] as? Number)?.toInt()
            ?: values["currentIndex"]?.toString()?.toIntOrNull()
            ?: 0).coerceIn(0, (mediaItems.size - 1).coerceAtLeast(0))
        val startPositionMs = (values["positionMs"] as? Number)?.toLong()
            ?: values["positionMs"]?.toString()?.toLongOrNull()
            ?: 0L
        if (mediaItems.isEmpty()) {
            result.error("invalidQueue", "Media3 queue is empty.", null)
            return
        }

        val current = mediaItems[currentIndex]
        val kind = current.mediaMetadata.extras?.getString("kind").orEmpty()
        withMediaController(result, "playFailed") { controller ->
            // 连接控制器会回放旧会话状态；连接完成后再设置本次媒体，避免被旧状态覆盖。
            currentPlaybackMediaId = current.mediaId
            currentPlaybackTitle = current.mediaMetadata.title?.toString().orEmpty()
            currentPlaybackArtist = current.mediaMetadata.artist?.toString().orEmpty()
            currentPlaybackAlbum = current.mediaMetadata.albumTitle?.toString().orEmpty()
            currentPlaybackKind = kind
            completionEventSent = false
            val textureId = if (kind == "video") {
                prepareVideoSurface()
            } else {
                releaseVideoSurface()
                null
            }
            playbackCatalog = mediaItems
            playbackPrioritizeQueue = values["prioritizeQueue"] == true
            applyPlaybackOrder(controller)
            val weightedItems = weightedPlaybackItems()
            val weightedCurrentIndex = weightedItems.indexOfFirst { it.mediaId == current.mediaId }
            check(weightedCurrentIndex >= 0) { "播放队列中没有当前媒体。" }
            if (kind == "video") {
                videoSurface?.let(controller::setVideoSurface)
            } else {
                controller.clearVideoSurface()
            }
            controller.setMediaItems(weightedItems, weightedCurrentIndex, startPositionMs.coerceAtLeast(0L))
            controller.setPlaybackSpeed(playbackSpeed)
            controller.volume = volumeScale
            LumioPlaybackService.clearPlaybackFailure()
            controller.prepare()
            controller.play()
            applyEqualizer(controller.audioSessionId)
            updatePictureInPictureParams(true)
            ensureNotificationPermission()
            mapOf("textureId" to textureId)
        }
    }

    private fun setPlaybackSpeed(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val speed = (values["speed"] as? Number)?.toFloat()
            ?: values["speed"]?.toString()?.toFloatOrNull()
            ?: 1.0f
        playbackSpeed = speed.coerceIn(0.5f, 2.0f)
        withMediaController(result, "speedFailed") { controller ->
            controller.setPlaybackSpeed(playbackSpeed)
            null
        }
    }

    private fun setEqualizerPreset(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        equalizerPreset = values["preset"]?.toString().orEmpty().ifBlank { "off" }
        customEqualizerGains = intListArgument(values["customGains"])
        withMediaController(result, "equalizerFailed") { controller ->
            applyEqualizer(controller.audioSessionId)
            null
        }
    }

    private fun setVolumeScale(arguments: Any?, result: MethodChannel.Result) {
        volumeScale = doubleArgument(arguments, "scale").toFloat().coerceIn(0f, 1f)
        withMediaController(result, "volumeScaleFailed") { controller ->
            controller.volume = volumeScale
            null
        }
    }

    private fun setCrossfadeDuration(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val durationMs = (values["durationMs"] as? Number)?.toLong()
            ?: values["durationMs"]?.toString()?.toLongOrNull()
            ?: 0L
        withMediaController(result, "crossfadeFailed") {
            LumioPlaybackService.updateCrossfadeDuration(durationMs)
            null
        }
    }

    private fun pauseMedia(result: MethodChannel.Result) {
        withMediaController(result, "pauseFailed") { controller ->
            controller.pause()
            updatePictureInPictureParams(false)
            null
        }
    }

    private fun resumeMedia(result: MethodChannel.Result) {
        withMediaController(result, "resumeFailed") { controller ->
            if (controller.playbackState == Player.STATE_IDLE && controller.mediaItemCount > 0) {
                controller.prepare()
            }
            controller.play()
            updatePictureInPictureParams(true)
            null
        }
    }

    private fun seekMedia(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val positionMs = (values["positionMs"] as? Number)?.toInt()
            ?: values["positionMs"]?.toString()?.toIntOrNull()
            ?: 0
        withMediaController(result, "seekFailed") { controller ->
            controller.seekTo(positionMs.coerceAtLeast(0).toLong())
            null
        }
    }

    private fun setShuffleEnabled(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        withMediaController(result, "shuffleFailed") { controller ->
            playbackShuffleEnabled = values["enabled"] == true
            applyPlaybackOrder(controller)
            rebuildWeightedQueue(controller)
            null
        }
    }

    private fun applyPlaybackOrder(controller: MediaController) {
        controller.shuffleModeEnabled = playbackShuffleEnabled && !playbackPrioritizeQueue
        // Dart consumes the remaining explicit queue (including other media kinds) at timeline end.
        controller.repeatMode = if (playbackPrioritizeQueue && playbackRepeatMode == Player.REPEAT_MODE_ALL) {
            Player.REPEAT_MODE_OFF
        } else {
            playbackRepeatMode
        }
    }

    private fun weightedPlaybackItems(): List<Media3MediaItem> {
        // 普通播放、视频以及默认权重直接沿用原队列，权重只作用于自定义随机音乐。
        if (playbackPrioritizeQueue || !playbackShuffleEnabled || playbackCatalog.none {
                it.mediaMetadata.extras?.getString("kind") == "audio" &&
                    (it.mediaMetadata.extras?.getInt("shuffleWeight", 1) ?: 1) > 1
            }) return playbackCatalog
        val weights = playbackCatalog.map {
            if (it.mediaMetadata.extras?.getString("kind") == "audio")
                it.mediaMetadata.extras?.getInt("shuffleWeight", 1) ?: 1 else 1
        }
        return weightedQueueIndices(weights, playbackShuffleEnabled).map { playbackCatalog[it] }
    }

    private fun rebuildWeightedQueue(controller: MediaController) {
        if (playbackPrioritizeQueue || controller.mediaItemCount == 0 || playbackCatalog.isEmpty()) return
        val items = weightedPlaybackItems()
        val oldIds = (0 until controller.mediaItemCount).map { controller.getMediaItemAt(it).mediaId }
        if (oldIds == items.map { it.mediaId }) return
        val currentId = controller.currentMediaItem?.mediaId
        val index = items.indexOfFirst { it.mediaId == currentId }.coerceAtLeast(0)
        val position = controller.currentPosition.coerceAtLeast(0L)
        val prepared = controller.playbackState != Player.STATE_IDLE
        controller.setMediaItems(items, index, position)
        if (prepared) controller.prepare()
    }

    private fun setShuffleWeights(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val weights = values["weights"] as? Map<*, *> ?: emptyMap<String, Any?>()
        withMediaController(result, "shuffleWeightFailed") { controller ->
            playbackCatalog = playbackCatalog.map { item ->
                val weight = (weights[item.mediaId] as? Number)?.toInt()
                if (weight == null || item.mediaMetadata.extras?.getString("kind") != "audio") item
                else {
                    val extras = Bundle(item.mediaMetadata.extras ?: Bundle())
                    extras.putInt("shuffleWeight", weight.coerceIn(1, 10))
                    item.buildUpon().setMediaMetadata(item.mediaMetadata.buildUpon()
                        .setExtras(extras).build()).build()
                }
            }
            rebuildWeightedQueue(controller)
            null
        }
    }

    private fun setRepeatMode(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val repeatMode = when (values["mode"]?.toString()) {
            "one" -> Player.REPEAT_MODE_ONE
            "all" -> Player.REPEAT_MODE_ALL
            else -> Player.REPEAT_MODE_OFF
        }
        withMediaController(result, "repeatFailed") { controller ->
            playbackRepeatMode = repeatMode
            applyPlaybackOrder(controller)
            null
        }
    }

    private fun stopMedia(result: MethodChannel.Result) {
        volumeScale = 1.0f
        updatePictureInPictureParams(false)
        currentPlaybackKind = ""
        releaseVideoSurface()
        withMediaController(result, "stopFailed") { controller ->
            playbackCatalog = emptyList()
            controller.stop()
            controller.clearMediaItems()
            null
        }
    }

    private fun playbackPosition(result: MethodChannel.Result) {
        withMediaController(result, "positionFailed") { controller ->
            controller.currentPosition
        }
    }

    private fun enterPip(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(false)
            return
        }
        if (currentPlaybackKind != "video") {
            result.success(false)
            return
        }
        try {
            result.success(enterPipInternal())
        } catch (error: Exception) {
            result.error("pipFailed", error.message ?: "Enter PiP failed.", null)
        }
    }

    private fun enterPipInternal(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || isInPipMode) {
            return false
        }
        return enterPictureInPictureMode(
            buildPictureInPictureParams(mediaController?.isPlaying == true),
        )
    }

    private fun updatePictureInPictureParams(isPlaying: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || currentPlaybackKind != "video") {
            return
        }
        setPictureInPictureParams(buildPictureInPictureParams(isPlaying))
    }

    private fun buildPictureInPictureParams(isPlaying: Boolean): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(16, 9))
            .setActions(pictureInPictureActions(isPlaying))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(currentPlaybackKind == "video" && isPlaying)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun pictureInPictureActions(isPlaying: Boolean): List<RemoteAction> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return emptyList()
        }
        val playPauseTitle = if (isPlaying) "暂停" else "播放"
        val playPauseIcon = if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        return listOf(
            RemoteAction(
                Icon.createWithResource(this, android.R.drawable.ic_media_previous),
                "上一首",
                "上一首",
                playbackActionIntent(actionPrevious, 11),
            ),
            RemoteAction(
                Icon.createWithResource(this, playPauseIcon),
                playPauseTitle,
                playPauseTitle,
                playbackActionIntent(actionPlayPause, 12),
            ),
            RemoteAction(
                Icon.createWithResource(this, android.R.drawable.ic_media_next),
                "下一首",
                "下一首",
                playbackActionIntent(actionNext, 13),
            ),
        )
    }

    private fun adjustBrightness(arguments: Any?, result: MethodChannel.Result) {
        val delta = doubleArgument(arguments, "delta").toFloat()
        try {
            val attributes = window.attributes
            val current = if (attributes.screenBrightness >= 0f) attributes.screenBrightness else
                Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, 128) / 255f
            attributes.screenBrightness = (current + delta).coerceIn(0.05f, 1.0f)
            window.attributes = attributes
            result.success(attributes.screenBrightness.toDouble())
        } catch (error: Exception) {
            result.error("brightnessFailed", error.message ?: "Adjust brightness failed.", null)
        }
    }

    private fun adjustVolume(arguments: Any?, result: MethodChannel.Result) {
        val delta = doubleArgument(arguments, "delta")
        val manager = audioManager
        if (manager == null) {
            result.success(null)
            return
        }
        try {
            val maxVolume = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val current = manager.getStreamVolume(AudioManager.STREAM_MUSIC)
            // 保留不足一个系统音量档位的变化；物理音量键改变档位后重新同步。
            val base = if (lastGestureVolume == current) gestureVolume ?: current.toDouble()
                else current.toDouble()
            val target = (base + delta * maxVolume).coerceIn(0.0, maxVolume.toDouble())
            val next = target.roundToInt().coerceIn(0, maxVolume)
            manager.setStreamVolume(AudioManager.STREAM_MUSIC, next, 0)
            gestureVolume = target
            lastGestureVolume = manager.getStreamVolume(AudioManager.STREAM_MUSIC)
            result.success(lastGestureVolume!!.toDouble() / maxVolume.toDouble())
        } catch (error: Exception) {
            result.error("volumeFailed", error.message ?: "Adjust volume failed.", null)
        }
    }

    private fun doubleArgument(arguments: Any?, key: String): Double {
        val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        return (values[key] as? Number)?.toDouble()
            ?: values[key]?.toString()?.toDoubleOrNull()
            ?: 0.0
    }

    private fun intListArgument(value: Any?): List<Int> {
        val raw = value as? List<*> ?: return listOf(0, 0, 0, 0, 0)
        val gains = raw
            .map {
                val decibels = (it as? Number)?.toDouble()
                    ?: it?.toString()?.toDoubleOrNull()
                    ?: 0.0
                (decibels.coerceIn(-10.0, 10.0) * 100).toInt()
            }
            .take(5)
        if (gains.size >= 5) {
            return gains
        }
        return gains + List(5 - gains.size) { 0 }
    }

    private fun requestAudioFocus(): Boolean {
        val manager = audioManager ?: return true
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = audioFocusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build(),
                )
                .setOnAudioFocusChangeListener(audioFocusChangeListener)
                .build()
                .also { audioFocusRequest = it }
            manager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } else {
            @Suppress("DEPRECATION")
            manager.requestAudioFocus(
                audioFocusChangeListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
    }

    private fun abandonAudioFocus() {
        val manager = audioManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { manager.abandonAudioFocusRequest(it) }
        } else {
            @Suppress("DEPRECATION")
            manager.abandonAudioFocus(audioFocusChangeListener)
        }
    }

    private fun pauseForSystem(method: String, mayResume: Boolean? = null) {
        try {
            mediaPlayer?.takeIf { it.isPlaying }?.pause()
            updatePlaybackState(false)
            updatePictureInPictureParams(false)
            showPlaybackNotification(false)
            playbackChannel?.invokeMethod(
                method,
                mayResume?.let { mapOf("mayResume" to it) },
            )
        } catch (_: Exception) {
            playbackChannel?.invokeMethod(
                method,
                mayResume?.let { mapOf("mayResume" to it) },
            )
        }
    }

    private fun setupMediaSession() {
        mediaSession = MediaSession(this, "Lumio").apply {
            setCallback(
                object : MediaSession.Callback() {
                    override fun onPlay() {
                        playbackChannel?.invokeMethod("play", null)
                    }

                    override fun onPause() {
                        pauseForSystem("pause")
                    }

                    override fun onSkipToNext() {
                        playbackChannel?.invokeMethod("next", null)
                    }

                    override fun onSkipToPrevious() {
                        playbackChannel?.invokeMethod("previous", null)
                    }

                    override fun onMediaButtonEvent(mediaButtonIntent: Intent): Boolean {
                        playbackChannel?.invokeMethod("toggle", null)
                        return true
                    }
                },
            )
            isActive = true
        }
        updatePlaybackState(false)
    }

    private fun updatePlaybackState(isPlaying: Boolean) {
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS
        mediaSession?.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(
                    if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    mediaPlayer?.currentPosition?.toLong() ?: 0L,
                    playbackSpeed,
                )
                .build(),
        )
    }

    private fun updateMediaSessionMetadata() {
        mediaSession?.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, currentPlaybackTitle)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, currentPlaybackArtist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, currentPlaybackAlbum)
                .putLong(
                    MediaMetadata.METADATA_KEY_DURATION,
                    mediaPlayer?.duration?.toLong() ?: 0L,
                )
                .build(),
        )
    }

    private fun ensureNotificationPermission() {
        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2409)
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            notificationChannelId,
            "忆光播放",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "本地媒体播放控制"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun showPlaybackNotification(isPlaying: Boolean) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(playbackNotificationId, buildPlaybackNotification(isPlaying))
    }

    private fun cancelPlaybackNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(playbackNotificationId)
    }

    private fun buildPlaybackNotification(isPlaying: Boolean): Notification {
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            pendingIntentFlags(),
        )
        val playPauseTitle = if (isPlaying) "暂停" else "播放"
        val playPauseIcon = if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, notificationChannelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(currentPlaybackTitle)
            .setContentText(
                listOf(currentPlaybackArtist, currentPlaybackAlbum)
                    .filter { it.isNotBlank() }
                    .joinToString(" • ")
                    .ifBlank { "忆光" },
            )
            .setContentIntent(contentIntent)
            .setOngoing(isPlaying)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(mediaSession?.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2),
            )
            .addAction(
                android.R.drawable.ic_media_previous,
                "上一首",
                playbackActionIntent(actionPrevious, 1),
            )
            .addAction(
                playPauseIcon,
                playPauseTitle,
                playbackActionIntent(actionPlayPause, 2),
            )
            .addAction(
                android.R.drawable.ic_media_next,
                "下一首",
                playbackActionIntent(actionNext, 3),
            )
            .build()
    }

    private fun playbackActionIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).setAction(action)
        return PendingIntent.getActivity(this, requestCode, intent, pendingIntentFlags())
    }

    private fun pendingIntentFlags(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
    }

    private fun handlePlaybackIntent(intent: Intent?) {
        when (intent?.action) {
            actionPlayPause -> {
                val controller = mediaController
                if (controller?.isPlaying == true) {
                    controller.pause()
                } else {
                    controller?.play()
                }
            }
            actionNext -> mediaController?.seekToNextMediaItem()
            actionPrevious -> mediaController?.seekToPreviousMediaItem()
        }
    }

    private fun registerNoisyReceiver() {
        if (noisyReceiverRegistered) {
            return
        }
        registerReceiver(noisyReceiver, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        noisyReceiverRegistered = true
    }

    private fun unregisterNoisyReceiver() {
        if (!noisyReceiverRegistered) {
            return
        }
        unregisterReceiver(noisyReceiver)
        noisyReceiverRegistered = false
    }

    private fun prepareVideoSurface(): Long? {
        releaseVideoSurface()
        val textureRegistry = flutterTextureRegistry ?: return null
        videoTextureEntry = textureRegistry.createSurfaceTexture()
        val texture = videoTextureEntry?.surfaceTexture() ?: return null
        videoSurface = Surface(texture)
        val textureId = videoTextureEntry?.id()
        playbackChannel?.invokeMethod(
            "videoTextureChanged",
            mapOf("textureId" to textureId),
        )
        return textureId
    }

    private fun releaseVideoSurface() {
        mediaController?.clearVideoSurface()
        videoSurface?.release()
        videoSurface = null
        videoTextureEntry?.release()
        videoTextureEntry = null
        playbackChannel?.invokeMethod(
            "videoTextureChanged",
            mapOf("textureId" to null),
        )
    }

    private fun applyPlaybackSpeed(player: MediaPlayer) {
        player.playbackParams = player.playbackParams.setSpeed(playbackSpeed)
    }

    private fun applyVolumeScale(player: MediaPlayer) {
        player.setVolume(volumeScale, volumeScale)
    }

    private fun applyEqualizer(player: MediaPlayer) {
        applyEqualizer(player.audioSessionId)
    }

    private fun applyEqualizer(audioSessionId: Int) {
        equalizer?.release()
        equalizer = null
        if (equalizerPreset == "off" || audioSessionId <= 0) {
            return
        }
        equalizer = Equalizer(0, audioSessionId).apply {
            enabled = true
            val bandCount = numberOfBands.toInt()
            val range = bandLevelRange
            val minLevel = range[0].toInt()
            val maxLevel = range[1].toInt()
            val gains = equalizerGains(equalizerPreset, bandCount)
            for (band in 0 until bandCount) {
                setBandLevel(
                    band.toShort(),
                    gains[band].coerceIn(minLevel, maxLevel).toShort(),
                )
            }
        }
    }

    private fun equalizerGains(preset: String, bandCount: Int): List<Int> {
        val points = when (preset) {
            "bassBoost" -> listOf(700, 450, 120, 0, -120)
            "vocal" -> listOf(-180, 0, 420, 360, 80)
            "rock" -> listOf(520, 220, -120, 260, 520)
            "classical" -> listOf(260, 160, 0, 240, 360)
            "custom" -> customEqualizerGains
            else -> listOf(0, 0, 0, 0, 0)
        }
        if (bandCount <= 0) {
            return emptyList()
        }
        if (bandCount == 1) {
            return listOf(points[points.size / 2])
        }
        return List(bandCount) { index ->
            val sourceIndex = (index * (points.size - 1)) / (bandCount - 1)
            points[sourceIndex]
        }
    }

    private fun releaseMediaPlayer() {
        equalizer?.release()
        equalizer = null
        mediaPlayer?.setOnCompletionListener(null)
        mediaPlayer?.setOnErrorListener(null)
        mediaPlayer?.setSurface(null)
        mediaPlayer?.release()
        mediaPlayer = null
        releaseVideoSurface()
        currentPlaybackMediaId = null
        updatePlaybackState(false)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == legacyDeletePermissionRequestCode) {
            val pending = pendingFileOperation ?: return
            pendingFileOperation = null
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
                completeFileOperationOrRequestAccess(pending, pending.mediaIds.mapNotNull(::mediaStoreUri))
            } else {
                pending.result.success(fileOperationResult("cancelled", "未授权删除文件。"))
            }
            return
        }
        if (requestCode == playbackPermissionRequestCode) {
            val result = pendingPlaybackResult ?: return
            val arguments = pendingPlaybackArguments
            pendingPlaybackResult = null
            pendingPlaybackArguments = null
            if (grantResults.any { it == PackageManager.PERMISSION_GRANTED }) {
                playMedia(arguments, result, requestAccess = false)
            } else {
                result.error("mediaPermissionDenied",
                    "媒体访问未获授权。请点击“检查权限”，在系统设置中允许访问所需的音乐或视频后重新播放。", null)
            }
            return
        }
        if (requestCode != permissionRequestCode) {
            return
        }

        val result = pendingScanResult ?: return
        val arguments = pendingScanArguments
        pendingScanResult = null
        pendingScanArguments = null
        if (scanCancelled.getAndSet(false)) {
            result.success(
                mapOf(
                    "status" to "cancelled",
                    "message" to "已取消扫描，媒体库保持不变。",
                    "audioItems" to emptyList<Map<String, Any?>>(),
                    "videoItems" to emptyList<Map<String, Any?>>(),
                ),
            )
        } else if (grantedMediaKinds().isNotEmpty()) {
            scanMediaLibrary(arguments, result)
        } else {
            result.success(
                mapOf(
                    "status" to "permissionDenied",
                    "message" to "需要授权读取本机音频/视频后才能扫描媒体库。",
                    "audioItems" to emptyList<Map<String, Any?>>(),
                    "videoItems" to emptyList<Map<String, Any?>>(),
                ),
            )
        }
    }

    private fun grantedMediaKinds(): List<String> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return listOf("audio", "video")
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return buildList {
                if (checkSelfPermission(Manifest.permission.READ_MEDIA_AUDIO) ==
                    PackageManager.PERMISSION_GRANTED) add("audio")
                if (checkSelfPermission(Manifest.permission.READ_MEDIA_VIDEO) ==
                    PackageManager.PERMISSION_GRANTED) add("video")
            }
        }
        return if (checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED) listOf("audio", "video") else emptyList()
    }

    private fun requiredMediaPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                Manifest.permission.READ_MEDIA_AUDIO,
                Manifest.permission.READ_MEDIA_VIDEO,
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    private fun queryAudio(filter: ScanFilter): List<Map<String, Any?>> {
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATE_ADDED,
            MediaStore.Audio.Media.DATA,
            MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.MIME_TYPE,
        )
        val selection =
            "${MediaStore.Audio.Media.IS_MUSIC}=1 AND ${MediaStore.Audio.Media.DURATION}>=${filter.minimumAudioDurationMs}"
        return queryMedia(
            uri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            projection = projection,
            selection = selection,
            sortOrder = "${MediaStore.Audio.Media.DATE_ADDED} DESC",
            kind = "audio",
            filter = filter,
        )
    }

    private fun queryVideo(filter: ScanFilter): List<Map<String, Any?>> {
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.TITLE,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.DATE_ADDED,
            MediaStore.Video.Media.DATA,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.MIME_TYPE,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
        )
        return queryMedia(
            uri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            projection = projection,
            selection = null,
            sortOrder = "${MediaStore.Video.Media.DATE_ADDED} DESC",
            kind = "video",
            filter = filter,
        )
    }

    private fun queryMedia(
        uri: Uri,
        projection: Array<String>,
        selection: String?,
        sortOrder: String,
        kind: String,
        filter: ScanFilter,
    ): List<Map<String, Any?>> {
        val resolver: ContentResolver = contentResolver
        val items = mutableListOf<Map<String, Any?>>()
        resolver.query(uri, projection, selection, null, sortOrder)?.use { cursor ->
            while (cursor.moveToNext() && !scanCancelled.get()) {
                val row = if (kind == "video") videoRow(cursor) else audioRow(cursor)
                val path = row["path"]?.toString().orEmpty()
                if (filter.isIncluded(path) && !filter.isExcluded(path)) {
                    items.add(row)
                }
            }
        }
        return items
    }

    private fun audioRow(cursor: Cursor): Map<String, Any?> {
        val id = cursor.long(MediaStore.Audio.Media._ID)
        val path = cursor.string(MediaStore.Audio.Media.DATA)
        val mimeType = cursor.string(MediaStore.Audio.Media.MIME_TYPE)
        val row = mutableMapOf<String, Any?>(
            "id" to "android-audio-$id",
            "kind" to "audio",
            "title" to cursor.string(MediaStore.Audio.Media.TITLE).ifBlank { File(path).nameWithoutExtension },
            "artist" to cursor.string(MediaStore.Audio.Media.ARTIST).ifBlank { "未知艺术家" },
            "album" to cursor.string(MediaStore.Audio.Media.ALBUM).ifBlank { "未知专辑" },
            "durationMs" to cursor.long(MediaStore.Audio.Media.DURATION),
            "addedAtMs" to cursor.long(MediaStore.Audio.Media.DATE_ADDED) * 1000,
            "path" to path,
            "folder" to File(path).parent.orEmpty(),
            "sizeBytes" to cursor.long(MediaStore.Audio.Media.SIZE),
            "format" to formatLabel(mimeType, path),
        )
        readSameNameText(path, "lrc")?.let { row["lyricsText"] = it }
        return LumioMetadataRepair.record(row)
    }

    private fun videoRow(cursor: Cursor): Map<String, Any?> {
        val id = cursor.long(MediaStore.Video.Media._ID)
        val path = cursor.string(MediaStore.Video.Media.DATA)
        val mimeType = cursor.string(MediaStore.Video.Media.MIME_TYPE)
        val width = cursor.long(MediaStore.Video.Media.WIDTH)
        val height = cursor.long(MediaStore.Video.Media.HEIGHT)
        val row = mutableMapOf<String, Any?>(
            "id" to "android-video-$id",
            "kind" to "video",
            "title" to cursor.string(MediaStore.Video.Media.TITLE).ifBlank { File(path).nameWithoutExtension },
            "artist" to "相机胶卷",
            "album" to File(path).parentFile?.name.orEmpty().ifBlank { "视频" },
            "durationMs" to cursor.long(MediaStore.Video.Media.DURATION),
            "addedAtMs" to cursor.long(MediaStore.Video.Media.DATE_ADDED) * 1000,
            "path" to path,
            "folder" to File(path).parent.orEmpty(),
            "sizeBytes" to cursor.long(MediaStore.Video.Media.SIZE),
            "format" to formatLabel(mimeType, path),
            "resolution" to resolutionLabel(width, height),
        )
        readSameNameText(path, "srt")?.let {
            row["subtitleText"] = it
        } ?: readSameNameText(path, "ass")?.let {
            row["assSubtitleText"] = it
        } ?: readSameNameText(path, "ssa")?.let {
            row["assSubtitleText"] = it
        }
        return LumioMetadataRepair.record(row)
    }

    private fun Cursor.long(column: String): Long {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getLong(index) else 0L
    }

    private fun Cursor.string(column: String): String {
        val index = getColumnIndex(column)
        return if (index >= 0 && !isNull(index)) getString(index).orEmpty() else ""
    }

    private fun formatLabel(mimeType: String, path: String): String {
        val extension = path.substringAfterLast('.', missingDelimiterValue = "")
        return extension.ifBlank { mimeType.substringAfterLast('/', missingDelimiterValue = "media") }
            .uppercase()
    }

    private fun resolutionLabel(width: Long, height: Long): String {
        if (width <= 0 || height <= 0) {
            return ""
        }
        return "${width}x${height}"
    }

    private fun readSameNameText(path: String, extension: String): String? {
        if (path.isBlank()) {
            return null
        }
        return try {
            val mediaFile = File(path)
            val textFile = File(mediaFile.parentFile, "${mediaFile.nameWithoutExtension}.$extension")
            if (!textFile.isFile || textFile.length() <= 0L || textFile.length() > 256 * 1024) {
                null
            } else {
                textFile.readText(Charsets.UTF_8).ifBlank { null }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun saveScanSnapshot(
        audioItems: List<Map<String, Any?>>,
        videoItems: List<Map<String, Any?>>,
    ) {
        val root = JSONObject()
            .put("audioItems", audioItems.toJsonArray())
            .put("videoItems", videoItems.toJsonArray())
            .put("updatedAtMs", System.currentTimeMillis())
        snapshotFile().writeText(root.toString())
    }

    private fun snapshotFile(): File {
        return File(filesDir, "media_library_snapshot.json")
    }

    private fun appStateStorage(): MMKV {
        return MMKV.defaultMMKV()
    }

    private fun partitionKey(partition: String): String {
        return "state_$partition"
    }

    private fun backupDirectory(): File {
        val documents = getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS) ?: filesDir
        return File(documents, "忆光/backups").apply { mkdirs() }
    }

    private fun latestBackupFile(): File? {
        return backupDirectory()
            .listFiles { file -> file.isFile && file.extension.equals("json", ignoreCase = true) }
            ?.maxByOrNull { it.lastModified() }
    }

    private fun backupInfo(file: File): Map<String, Any?> {
        return mapOf(
            "path" to file.absolutePath,
            "updatedAtMs" to file.lastModified(),
        )
    }

    private fun List<Map<String, Any?>>.toJsonArray(): JSONArray {
        val array = JSONArray()
        forEach { row ->
            val item = JSONObject()
            row.forEach { (key, value) -> item.put(key, value) }
            array.put(item)
        }
        return array
    }

    private fun JSONArray?.toMapList(): List<Map<String, Any?>> {
        if (this == null) {
            return emptyList()
        }
        val items = mutableListOf<Map<String, Any?>>()
        for (index in 0 until length()) {
            val item = optJSONObject(index) ?: continue
            val map = mutableMapOf<String, Any?>()
            item.keys().forEach { key ->
                map[key] = item.opt(key)
            }
            items.add(map)
        }
        return items
    }

    private fun JSONObject.toMap(): Map<String, Any?> {
        val map = mutableMapOf<String, Any?>()
        keys().forEach { key ->
            map[key] = jsonValueToKotlin(opt(key))
        }
        return map
    }

    private fun JSONArray.toList(): List<Any?> {
        val values = mutableListOf<Any?>()
        for (index in 0 until length()) {
            values.add(jsonValueToKotlin(opt(index)))
        }
        return values
    }

    private fun jsonValueToKotlin(value: Any?): Any? {
        return when (value) {
            JSONObject.NULL -> null
            is JSONObject -> value.toMap()
            is JSONArray -> value.toList()
            else -> value
        }
    }

    private data class ScanFilter(
        val minimumAudioDurationMs: Long,
        val includedFolders: List<String>,
        val excludedFolders: List<String>,
    ) {
        fun isIncluded(path: String): Boolean {
            if (includedFolders.isEmpty()) {
                return true
            }
            if (path.isBlank()) {
                return false
            }
            val normalizedPath = path.trim().lowercase()
            return includedFolders.any { folder ->
                val normalizedFolder = folder.trim().lowercase().trimEnd('/')
                normalizedFolder.isNotEmpty() &&
                    (normalizedPath.startsWith("$normalizedFolder/") ||
                        normalizedPath == normalizedFolder)
            }
        }

        fun isExcluded(path: String): Boolean {
            if (path.isBlank() || excludedFolders.isEmpty()) {
                return false
            }
            val normalizedPath = path.trim().lowercase()
            return excludedFolders.any { folder ->
                val normalizedFolder = folder.trim().lowercase()
                normalizedFolder.isNotEmpty() && normalizedPath.contains(normalizedFolder)
            }
        }

        companion object {
            fun from(arguments: Any?): ScanFilter {
                val values = arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                val duration = when (val raw = values["minimumAudioDurationMs"]) {
                    is Number -> raw.toLong()
                    else -> raw?.toString()?.toLongOrNull() ?: 45000L
                }
                val includedFolders = (values["includedFolders"] as? List<*>)
                    ?.mapNotNull { it?.toString() }
                    ?.filter { it.isNotBlank() }
                    ?: emptyList()
                val excludedFolders = (values["excludedFolders"] as? List<*>)
                    ?.mapNotNull { it?.toString() }
                    ?.filter { it.isNotBlank() }
                    ?: emptyList()
                return ScanFilter(
                    minimumAudioDurationMs = duration.coerceAtLeast(0L),
                    includedFolders = includedFolders,
                    excludedFolders = excludedFolders,
                )
            }
        }
    }
}
