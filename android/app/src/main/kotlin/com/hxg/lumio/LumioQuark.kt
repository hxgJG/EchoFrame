package com.hxg.lumio

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.URLUtil
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import kotlin.concurrent.thread

internal object LumioQuark {
    private const val maxBytes = 256L * 1024 * 1024
    private val audioExtensions = setOf("mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac")
    private val pageHosts = setOf("pan.quark.cn", "uop.quark.cn", "account.quark.cn")
    private val sharePath = Regex("/s/[A-Za-z0-9_-]+/?")

    fun register(activity: Activity, messenger: BinaryMessenger) {
        var showing = false
        MethodChannel(messenger, "lumio/quark").setMethodCallHandler { call, result ->
            val url = Uri.parse(call.argument<String>("url").orEmpty())
            if (url.scheme != "https" || url.host != "pan.quark.cn" || url.userInfo != null ||
                url.port != -1 || (url.path != "/" && !sharePath.matches(url.path.orEmpty()))) {
                result.error("invalidUrl", "夸克链接无效。", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "openShare" -> result.success(openApp(activity, url))
                "openWeb" -> {
                    if (showing) {
                        result.error("busy", "夸克窗口已打开。", null)
                        return@setMethodCallHandler
                    }
                    showing = true
                    openWeb(activity, url) {
                        showing = false
                        result.success(it)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openApp(activity: Activity, url: Uri): Boolean {
        for (packageName in listOf("com.quark.scanking", "com.quark.browser")) {
            try {
                activity.startActivity(Intent(Intent.ACTION_VIEW, url).setPackage(packageName))
                return true
            } catch (_: ActivityNotFoundException) {
                // Try the next installed Quark package.
            } catch (_: SecurityException) {
                // Try the next installed Quark package.
            }
        }
        return false
    }

    private fun trustedPage(uri: Uri): Boolean = uri.scheme == "https" && uri.host in pageHosts &&
        uri.userInfo == null && uri.port == -1

    private fun openWeb(activity: Activity, url: Uri, complete: (Map<String, Any>?) -> Unit) {
        val webView = WebView(activity)
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
        }
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                request.isForMainFrame && !trustedPage(request.url)
        }
        val dialog = AlertDialog.Builder(activity)
            .setTitle("夸克网盘")
            .setView(webView)
            .setNegativeButton("关闭", null)
            .create()
        val cancelled = java.util.concurrent.atomic.AtomicBoolean(false)
        var downloading = false
        var downloaded: Map<String, Any>? = null
        dialog.setOnDismissListener {
            cancelled.set(true)
            webView.stopLoading()
            (webView.parent as? ViewGroup)?.removeView(webView)
            webView.destroy()
            complete(downloaded)
        }
        webView.setDownloadListener { source, agent, disposition, mime, length ->
            if (downloading || url.path == "/") return@setDownloadListener
            val extension = URLUtil.guessFileName(source, disposition, mime)
                .substringAfterLast('.', "").lowercase()
            if (extension !in audioExtensions || length > maxBytes || !trustedDownload(source)) {
                dialog.setTitle("请选择可下载的音频文件")
                return@setDownloadListener
            }
            downloading = true
            dialog.setTitle("正在下载音频…")
            thread(name = "lumio-quark-download") {
                var file: File? = null
                try {
                    val target = File.createTempFile("lumio-quark-", ".$extension", activity.cacheDir)
                    file = target
                    download(source, agent, target, cancelled)
                    val duration = duration(target)
                    activity.runOnUiThread {
                        if (cancelled.get()) {
                            target.delete()
                        } else {
                            downloaded = mapOf("path" to target.path, "extension" to extension, "durationMs" to duration)
                            dialog.dismiss()
                        }
                    }
                } catch (_: Exception) {
                    file?.delete()
                    activity.runOnUiThread {
                        if (!cancelled.get()) {
                            downloading = false
                            dialog.setTitle("下载失败，请重试")
                        }
                    }
                }
            }
        }
        dialog.show()
        dialog.window?.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        webView.loadUrl(url.toString())
    }

    private fun trustedDownload(source: String): Boolean {
        val uri = Uri.parse(source)
        val host = uri.host.orEmpty()
        return uri.scheme == "https" && uri.userInfo == null && uri.port == -1 &&
            (host == "quark.cn" || host.endsWith(".quark.cn") || host.endsWith(".uc.cn") ||
                host.endsWith(".alicdn.com") || host.endsWith(".aliyuncs.com"))
    }

    private fun download(source: String, agent: String, file: File, cancelled: java.util.concurrent.atomic.AtomicBoolean) {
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
