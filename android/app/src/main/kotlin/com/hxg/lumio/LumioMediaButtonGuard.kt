package com.hxg.lumio

import android.content.Intent
import android.media.Rating
import android.media.session.MediaSession
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.util.Log

/**
 * Media3 1.10.x 在 Android 11/12 收到发送方包名为空的媒体键时，会在读取
 * 控制器信息时抛 IllegalArgumentException，尚未进入应用回调。这里仅包装
 * 平台层的回调：正常事件仍交给 Media3，空包名的媒体键由服务按播放器状态处理。
 */
internal object LumioMediaButtonGuard {
    private const val TAG = "LumioPlayback"

    fun install(
        session: androidx.media3.session.MediaSession,
        fallback: (Intent) -> Boolean,
    ) {
        try {
            val impl = field(session, "impl")
            val legacyStub = field(impl, "sessionLegacyStub")
            val compat = legacyStub.javaClass
                .getMethod("getSessionCompat")
                .invoke(legacyStub)
                ?: error("MediaSessionCompat unavailable")
            val platform = compat.javaClass
                .getMethod("getMediaSession")
                .invoke(compat) as? MediaSession
                ?: error("Platform MediaSession unavailable")
            val oldHandler = field(platform, "mCallback") as? Handler
                ?: error("Platform media callback handler unavailable")
            val original = field(oldHandler, "mCallback") as? MediaSession.Callback
                ?: error("Platform media callback unavailable")
            platform.setCallback(
                GuardedCallback(original, fallback),
                Handler(oldHandler.looper ?: Looper.getMainLooper()),
            )
        } catch (error: Throwable) {
            // 保留 Media3 原路径。若平台结构不符，不能影响正常播放和通知。
            Log.e(TAG, "Media button compatibility guard not installed", error)
        }
    }

    private fun field(owner: Any, name: String): Any {
        val value = owner.javaClass.getDeclaredField(name)
        value.isAccessible = true
        return value.get(owner) ?: error("$name is null")
    }

    private class GuardedCallback(
        private val delegate: MediaSession.Callback,
        private val fallback: (Intent) -> Boolean,
    ) : MediaSession.Callback() {
        override fun onMediaButtonEvent(intent: Intent): Boolean {
            return try {
                delegate.onMediaButtonEvent(intent)
            } catch (error: IllegalArgumentException) {
                if (error.message?.contains("packageName should be nonempty") != true) {
                    throw error
                }
                Log.w(
                    TAG,
                    "Media button has no sender package; handling with local player state.",
                )
                fallback(intent)
            }
        }

        override fun onCommand(
            command: String,
            extras: Bundle?,
            cb: ResultReceiver?,
        ) = delegate.onCommand(command, extras, cb)

        override fun onPrepare() = delegate.onPrepare()
        override fun onPrepareFromMediaId(mediaId: String?, extras: Bundle?) =
            delegate.onPrepareFromMediaId(mediaId, extras)
        override fun onPrepareFromSearch(query: String?, extras: Bundle?) =
            delegate.onPrepareFromSearch(query, extras)
        override fun onPrepareFromUri(uri: Uri?, extras: Bundle?) =
            delegate.onPrepareFromUri(uri, extras)
        override fun onPlay() = delegate.onPlay()
        override fun onPlayFromMediaId(mediaId: String?, extras: Bundle?) =
            delegate.onPlayFromMediaId(mediaId, extras)
        override fun onPlayFromSearch(query: String?, extras: Bundle?) =
            delegate.onPlayFromSearch(query, extras)
        override fun onPlayFromUri(uri: Uri?, extras: Bundle?) =
            delegate.onPlayFromUri(uri, extras)
        override fun onSkipToQueueItem(id: Long) = delegate.onSkipToQueueItem(id)
        override fun onPause() = delegate.onPause()
        override fun onSkipToNext() = delegate.onSkipToNext()
        override fun onSkipToPrevious() = delegate.onSkipToPrevious()
        override fun onFastForward() = delegate.onFastForward()
        override fun onRewind() = delegate.onRewind()
        override fun onStop() = delegate.onStop()
        override fun onSeekTo(pos: Long) = delegate.onSeekTo(pos)
        override fun onSetRating(rating: Rating) = delegate.onSetRating(rating)
        override fun onSetPlaybackSpeed(speed: Float) = delegate.onSetPlaybackSpeed(speed)
        override fun onCustomAction(action: String, extras: Bundle?) =
            delegate.onCustomAction(action, extras)
    }
}
