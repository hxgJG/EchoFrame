package com.hxg.music_downloader

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.URLUtil
import android.webkit.WebResourceRequest
import android.webkit.WebResourceError
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection
import kotlin.concurrent.thread
import org.json.JSONObject

class MusicDownloaderPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private val maxBytes = 256L * 1024 * 1024
    private val audioExtensions = setOf("mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac")
    private val pageHosts = setOf("pan.quark.cn", "uop.quark.cn", "account.quark.cn")
    private val sharePath = Regex("/s/[A-Za-z0-9]+/?")
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var activity: Activity? = null
    private var session: DownloadSession? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "music_downloader/quark").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        onDetachedFromActivity()
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onDetachedFromActivity() {
        activity = null
        session?.finish()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "download") {
            result.notImplemented()
            return
        }
        val current = activity
        if (current == null) {
            result.error("unavailable", "无法启动夸克下载。", null)
            return
        }
        val url = Uri.parse(call.argument<String>("url").orEmpty())
        val script = call.argument<String>("script").orEmpty()
        if (!trustedPage(url) || url.host != "pan.quark.cn" || !sharePath.matches(url.path.orEmpty()) || script.isBlank()) {
            result.error("invalidRequest", "夸克下载请求无效。", null)
        } else if (session != null) {
            result.error("busy", "已有歌曲正在下载。", null)
        } else {
            DownloadSession(current, url, script, result).also {
                session = it
                it.start()
            }
        }
    }

    private fun trustedPage(uri: Uri): Boolean = uri.scheme == "https" && uri.host in pageHosts &&
        uri.userInfo == null && uri.port == -1

    private inner class DownloadSession(
        private val activity: Activity,
        private val url: Uri,
        private val script: String,
        private val result: MethodChannel.Result,
    ) {
        private val web = WebView(activity)
        private val quotedPath = JSONObject.quote(url.path.orEmpty().trimEnd('/'))
        private val cancelled = AtomicBoolean(false)
        private val probe = Runnable { inspectPage() }
        private var dialog: AlertDialog? = null
        private var evaluating = false
        private var clicked = false
        private var attemptedLogin = false
        private var returnedToShare = false
        private var downloading = false
        private var deadline = 0L

        fun start() {
            web.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                userAgentString = userAgentString
                    .replace(Regex("\\(Linux; Android[^)]*\\)"), "(X11; Linux x86_64)")
                    .replace(" Version/4.0", "").replace(" Mobile", "")
            }
            web.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                    request.isForMainFrame && !trustedPage(request.url)

                override fun onPageStarted(view: WebView, page: String, favicon: Bitmap?) {
                    if (!trustedPage(Uri.parse(page))) {
                        web.stopLoading()
                        if (!downloading) fail("navigation", "夸克页面打开了无法处理的链接。")
                    }
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame && error.errorCode != ERROR_UNSUPPORTED_SCHEME && !downloading) {
                        fail("network", "夸克页面加载失败，请检查网络后重试。")
                    }
                }
            }
            web.setDownloadListener { source, agent, disposition, mime, length ->
                if (clicked || evaluating) beginDownload(source, agent, disposition, mime, length)
            }
            layoutOffscreen()
            waitFor(20_000)
            web.loadUrl(url.toString())
            main.post(probe)
        }

        private fun layoutOffscreen() {
            // Give the detached page a viewport for its responsive layout and visibility checks.
            val screen = activity.resources.displayMetrics
            val width = View.MeasureSpec.makeMeasureSpec(screen.widthPixels, View.MeasureSpec.EXACTLY)
            val height = View.MeasureSpec.makeMeasureSpec(screen.heightPixels, View.MeasureSpec.EXACTLY)
            web.measure(width, height)
            web.layout(0, 0, web.measuredWidth, web.measuredHeight)
        }

        private fun waitFor(ms: Long) { deadline = SystemClock.elapsedRealtime() + ms }

        private fun inspectPage() {
            if (cancelled.get()) return
            if (SystemClock.elapsedRealtime() >= deadline) {
                when {
                    downloading -> fail("timeout", "下载音频超时，请重试。")
                    dialog != null -> fail("timeout", "夸克登录超时，请重试。")
                    clicked -> fail("timeout", "夸克未返回音频下载，请重试。")
                    else -> fail("timeout", "未找到夸克分享的下载入口，请重试。")
                }
                return
            }
            main.postDelayed(probe, 500)
            if (downloading || evaluating || web.url?.let { trustedPage(Uri.parse(it)) } != true) return
            evaluating = true
            web.evaluateJavascript("$script($quotedPath, ${!clicked})") { status ->
                evaluating = false
                if (cancelled.get() || downloading) return@evaluateJavascript
                when (status) {
                    "\"login\"" -> showLogin()
                    "\"clicked\"" -> {
                        clicked = true
                        hideLogin()
                        waitFor(25_000)
                    }
                    "\"home\"" -> if (dialog != null && !returnedToShare) {
                        returnedToShare = true
                        web.loadUrl(url.toString())
                    }
                    "\"expired\"" -> fail("expired", "夸克分享已失效或文件已移除。")
                    "\"ambiguous\"" -> fail("ambiguous", "夸克分享中没有唯一的 MP3 文件。")
                    "\"client\"" -> fail("clientRequired", "该分享需要在夸克客户端处理。")
                }
            }
        }

        private fun showLogin() {
            if (dialog != null) return
            if (attemptedLogin) {
                fail("loginRequired", "夸克登录未生效，请重试。")
                return
            }
            attemptedLogin = true
            clicked = false
            waitFor(300_000)
            dialog = AlertDialog.Builder(activity)
                .setTitle("登录夸克网盘")
                .setView(web)
                .setNegativeButton("关闭", null)
                .create().also {
                    it.setOnDismissListener { finish() }
                    it.show()
                    it.window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                }
        }

        private fun hideLogin() {
            val panel = dialog ?: return
            dialog = null
            panel.setOnDismissListener(null)
            (web.parent as? ViewGroup)?.removeView(web)
            panel.dismiss()
            layoutOffscreen()
        }

        private fun beginDownload(source: String, agent: String, disposition: String?, mime: String?, length: Long) {
            if (downloading || cancelled.get()) return
            val extension = URLUtil.guessFileName(source, disposition, mime)
                .substringAfterLast('.', "").lowercase()
            if (extension !in audioExtensions || length > maxBytes || !trustedDownload(source)) {
                fail("invalidAudio", "夸克返回的文件无法作为音频下载。")
                return
            }
            downloading = true
            hideLogin()
            waitFor(300_000)
            thread(name = "lumio-quark-download") {
                var file: File? = null
                try {
                    val target = File.createTempFile("lumio-quark-", ".$extension", activity.cacheDir)
                    file = target
                    download(source, agent, target, cancelled)
                    val duration = duration(target)
                    main.post {
                        if (cancelled.get()) {
                            target.delete()
                        } else {
                            finish(mapOf("path" to target.path, "extension" to extension, "durationMs" to duration))
                        }
                    }
                } catch (_: Exception) {
                    file?.delete()
                    main.post { fail("downloadFailed", "下载或校验音频失败，请重试。") }
                }
            }
        }

        private fun fail(code: String, message: String) = finish(error = code to message)

        fun finish(file: Map<String, Any>? = null, error: Pair<String, String>? = null) {
            if (cancelled.getAndSet(true)) return
            main.removeCallbacks(probe)
            hideLogin()
            web.stopLoading()
            web.destroy()
            session = null
            if (error == null) result.success(file) else result.error(error.first, error.second, null)
        }
    }

    private fun trustedDownload(source: String): Boolean {
        val uri = Uri.parse(source)
        val host = uri.host.orEmpty()
        return uri.scheme == "https" && uri.userInfo == null && uri.port == -1 &&
            (host == "quark.cn" || host.endsWith(".quark.cn") || host.endsWith(".uc.cn") ||
                host.endsWith(".alicdn.com") || host.endsWith(".aliyuncs.com"))
    }

    private fun download(source: String, agent: String, file: File, cancelled: AtomicBoolean) {
        var url = URL(source)
        repeat(6) {
            check(!cancelled.get() && trustedDownload(url.toString()))
            val connection = url.openConnection() as HttpsURLConnection
            try {
                connection.instanceFollowRedirects = false
                connection.connectTimeout = 15_000
                connection.readTimeout = 20_000
                connection.setRequestProperty("User-Agent", agent)
                CookieManager.getInstance().getCookie(url.toString())?.let {
                    connection.setRequestProperty("Cookie", it)
                }
                val code = connection.responseCode
                if (code in setOf(301, 302, 303, 307, 308)) {
                    url = URL(url, checkNotNull(connection.getHeaderField("Location")))
                    return@repeat
                }
                check(code == 200 && connection.contentLengthLong <= maxBytes)
                var received = 0L
                connection.inputStream.use { input ->
                    file.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (!cancelled.get()) {
                            val count = input.read(buffer)
                            if (count == -1) break
                            received += count
                            check(received <= maxBytes)
                            output.write(buffer, 0, count)
                        }
                    }
                }
                check(!cancelled.get() && received > 0 &&
                    (connection.contentLengthLong < 0 || received == connection.contentLengthLong))
                return
            } finally {
                connection.disconnect()
            }
        }
        error("Too many redirects")
    }

    private fun duration(file: File): Long {
        val reader = MediaMetadataRetriever()
        try {
            reader.setDataSource(file.path)
            check(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes")
            check(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) != "yes")
            return checkNotNull(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull())
        } finally {
            reader.release()
        }
    }
}
