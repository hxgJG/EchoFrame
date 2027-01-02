package com.hxg.music_downloader

import android.app.Activity
import android.app.Dialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.Gravity
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.URLUtil
import android.webkit.WebResourceRequest
import android.webkit.WebResourceError
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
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
import org.json.JSONTokener

class MusicDownloaderPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private val maxBytes = 256L * 1024 * 1024
    private val audioExtensions = setOf("mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "aiff", "alac")
    private val pageHosts = setOf("pan.quark.cn", "uop.quark.cn", "account.quark.cn")
    private val sharePath = Regex("/s/[A-Za-z0-9]+/?")
    private val directFileHosts = setOf("kw-lv.kuwo.cn", "kw-er.kuwo.cn")
    private val songPath = Regex("/music/[0-9]+/?")
    private val songHosts = setOf("www.gequbao.com", "gequbao.com")
    private val quarkAppPackages = listOf(
        "com.quark.browser",
        "com.quark.browser.cn",
        "com.quark.pan",
        "com.quark.netdisk",
        "com.alibaba.quark",
        "com.UCMobile",
        "com.ucmobile",
        "com.uc.browser",
        "com.uc.mobile",
    )
    private val loginTapHookScript = """
        (function () {
          if (window.__lumioLoginTapHooked) return;
          window.__lumioLoginTapHooked = true;
          function text(el) {
            return ((el.innerText || el.textContent || '') + ' ' +
              (el.getAttribute('aria-label') || '')).replace(/\s+/g, ' ').trim();
          }
          function isAppButton(el) {
            var value = text(el);
            if (!value || value.length > 60) return false;
            return /打开|客户端/.test(value) && /夸克|APP|客户端/i.test(value);
          }
          function findControl(target) {
            var el = target && target.nodeType === 1 ? target : target && target.parentElement;
            for (var depth = 0; depth < 4 && el; depth++) {
              if (el.matches && el.matches('a,button,[role="button"]') && isAppButton(el)) return el;
              if (el.matches && el.matches('div,span') &&
                  text(el).length <= 30 && isAppButton(el)) return el;
              el = el.parentElement;
            }
            return null;
          }
          document.addEventListener('click', function (event) {
            var control = findControl(event.target);
            if (!control) return;
            event.preventDefault();
            event.stopPropagation();
            var href = control.getAttribute('href') || control.getAttribute('data-url') ||
              control.getAttribute('data-href') || control.getAttribute('data-scheme') || '';
            if (window.webkit && window.webkit.messageHandlers &&
                window.webkit.messageHandlers.lumioLogin) {
              window.webkit.messageHandlers.lumioLogin.postMessage(href);
            } else if (window.LumioLogin && window.LumioLogin.openApp) {
              window.LumioLogin.openApp(href);
            }
          }, true);
        })();
    """.trimIndent()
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
        if (call.method == "probe") {
            val file = File(call.argument<String>("path").orEmpty())
            if (!file.isFile || file.length() <= 0 || file.length() > maxBytes ||
                file.extension.lowercase() !in audioExtensions) {
                result.error("invalidMedia", "无法读取本地音频文件。", null)
                return
            }
            try {
                result.success(audioMetadata(file))
            } catch (_: Exception) {
                result.error("invalidMedia", "音频文件无法识别。", null)
            }
            return
        }
        if (call.method != "download") {
            result.notImplemented()
            return
        }
        val current = activity
        if (current == null) {
            result.error("unavailable", "无法开始下载。", null)
            return
        }
        val url = Uri.parse(call.argument<String>("url").orEmpty())
        val script = call.argument<String>("script").orEmpty()
        val direct = url.scheme == "https" && url.encodedAuthority in songHosts &&
            songPath.matches(url.path.orEmpty()) && url.encodedQuery == null && url.encodedFragment == null
        val share = trustedPage(url) && url.host == "pan.quark.cn" && sharePath.matches(url.path.orEmpty())
        if ((!direct && !share) || script.isBlank()) {
            result.error("invalidRequest", "下载请求无效。", null)
        } else if (session != null) {
            result.error("busy", "已有歌曲正在下载。", null)
        } else {
            DownloadSession(current, url, script, direct, result).also {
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
        private val direct: Boolean,
        private val result: MethodChannel.Result,
    ) {
        private val web = WebView(activity)
        private val quotedPath = JSONObject.quote(url.path.orEmpty().trimEnd('/'))
        private val cancelled = AtomicBoolean(false)
        private val probe = Runnable { inspectPage() }
        private var dialog: Dialog? = null
        private var evaluating = false
        private var clicked = false
        private var signedDownloadStarted = false
        private var preparingSong = false
        private var attemptedLogin = false
        private var mobileLoginMode = false
        private var mobileUserAgent = ""
        private var desktopUserAgent = ""
        private var returnedToShare = false
        private var downloading = false
        private var deadline = 0L

        private fun trustedLoginPage(page: Uri): Boolean {
            if (page.scheme != "https" || page.userInfo != null || page.port != -1) return false
            val host = page.host.orEmpty()
            return host == "quark.cn" || host.endsWith(".quark.cn") ||
                host == "uc.cn" || host.endsWith(".uc.cn")
        }

        private fun trustedSessionPage(page: Uri): Boolean =
            if (direct) {
                page == url
            } else {
                trustedPage(page) || (mobileLoginMode && trustedLoginPage(page))
            }

        fun start() {
            if (direct) {
                val host = activity.findViewById<FrameLayout>(android.R.id.content)
                if (host == null) {
                    fail("unavailable", "无法开始下载。")
                    return
                }
                // Attach the view for media preloading without rendering it on screen.
                web.translationX = -activity.resources.displayMetrics.widthPixels.toFloat()
                web.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                web.isFocusable = false
                host.addView(web, 0, FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT,
                ))
                web.settings.mediaPlaybackRequiresUserGesture = false
            }
            web.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                mobileUserAgent = userAgentString
                desktopUserAgent = mobileUserAgent
                    .replace(Regex("\\(Linux; Android[^)]*\\)"), "(X11; Linux x86_64)")
                    .replace(" Version/4.0", "").replace(" Mobile", "")
                userAgentString = desktopUserAgent
            }
            web.addJavascriptInterface(LoginBridge(), "LumioLogin")
            web.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    if (launchExternalLogin(request.url)) return true
                    return request.isForMainFrame && !trustedSessionPage(request.url)
                }

                override fun onPageStarted(view: WebView, page: String, favicon: Bitmap?) {
                    if (mobileLoginMode && Uri.parse(page).scheme?.lowercase() !in setOf("http", "https")) return
                    if (!trustedSessionPage(Uri.parse(page))) {
                        web.stopLoading()
                        if (!downloading) fail("navigation", "下载页面打开了无法处理的链接。")
                    }
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame && error.errorCode != ERROR_UNSUPPORTED_SCHEME && !downloading) {
                        fail("network", "下载页面加载失败，请检查网络后重试。")
                    }
                }

                override fun onPageFinished(view: WebView, page: String?) {
                    if (mobileLoginMode) installLoginTapHook()
                }
            }
            web.setDownloadListener { source, agent, disposition, mime, length ->
                if (!direct && (clicked || evaluating)) beginDownload(source, agent, disposition, mime, length)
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
                    dialog != null -> fail("timeout", "登录超时，请重试。")
                    clicked || preparingSong -> fail("timeout", "未能获取音频文件，请重试。")
                    else -> fail("timeout", "未找到下载入口，请重试。")
                }
                return
            }
            main.postDelayed(probe, 500)
            if (downloading || evaluating || web.url?.let { trustedSessionPage(Uri.parse(it)) } != true) return
            if (mobileLoginMode && dialog != null) return
            val mayClick = if (direct) !preparingSong else !clicked
            evaluating = true
            web.evaluateJavascript("$script($quotedPath, $mayClick)") { status ->
                evaluating = false
                if (cancelled.get() || downloading) return@evaluateJavascript
                if (direct) {
                    if (web.url == url.toString()) inspectSong(status)
                    return@evaluateJavascript
                }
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
                    "\"expired\"" -> fail("expired", "下载链接已失效或文件已移除。")
                    "\"ambiguous\"" -> fail("ambiguous", "未能确定要下载的音频文件。")
                    "\"client\"" -> fail("clientRequired", "该歌曲暂时无法在应用内下载。")
                    else -> startSignedDownload(status)
                }
            }
        }

        private fun startSignedDownload(status: String?) {
            // The site opens its download with a script-driven navigation. The page script
            // reads the signed address instead, so the app fetches the file itself.
            if (signedDownloadStarted) return
            val text = status?.let { JSONTokener(it).nextValue() as? String } ?: return
            if (!text.startsWith("download:")) return
            val source = text.removePrefix("download:")
            if (!trustedDownload(source, direct = false)) return
            signedDownloadStarted = true
            clicked = true
            waitFor(25_000)
            beginDownload(source, web.settings.userAgentString, null, "audio/mpeg", -1)
        }

        private fun inspectSong(status: String?) {
            when (status) {
                "\"preparing\"" -> {
                    preparingSong = true
                    waitFor(60_000)
                }
                "\"mediaTimeout\"" -> fail("timeout", "音频加载超时，请重试。")
                "\"unavailable\"" -> fail("unavailable", "这首歌暂时没有可用的下载链接。")
                else -> {
                    val source = status?.let { JSONTokener(it).nextValue() as? String } ?: return
                    if (trustedDownload(source, direct = true)) {
                        beginDownload(source, web.settings.userAgentString, null, "audio/mpeg", -1)
                    }
                }
            }
        }

        private fun showLogin() {
            if (dialog != null) return
            if (attemptedLogin) {
                fail("loginRequired", "登录未完成，请重试。")
                return
            }
            attemptedLogin = true
            clicked = false
            waitFor(900_000)
            mobileLoginMode = true
            web.settings.userAgentString = mobileUserAgent
            web.loadUrl(url.toString())
            val density = activity.resources.displayMetrics.density
            val root = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setBackgroundColor(android.graphics.Color.WHITE)
            }
            val bar = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(
                    (12 * density).toInt(),
                    (6 * density).toInt(),
                    (4 * density).toInt(),
                    (6 * density).toInt(),
                )
            }
            val title = TextView(activity).apply {
                text = "登录夸克网盘"
                textSize = 16f
                isSingleLine = true
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            val continueButton = Button(activity).apply {
                text = "已登录，继续"
                setOnClickListener { exitMobileLoginAndReload() }
            }
            val closeButton = Button(activity).apply {
                text = "关闭"
                setOnClickListener { finish() }
            }
            bar.addView(title)
            bar.addView(continueButton)
            bar.addView(closeButton)
            root.addView(bar, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ))
            web.isFocusable = true
            web.isFocusableInTouchMode = true
            (web.parent as? ViewGroup)?.removeView(web)
            root.addView(web, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            ))
            val panel = Dialog(activity, android.R.style.Theme_DeviceDefault_Light_NoActionBar)
            panel.setContentView(root, ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ))
            panel.setCanceledOnTouchOutside(false)
            panel.setOnDismissListener { finish() }
            panel.show()
            panel.window?.apply {
                setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                setGravity(Gravity.FILL)
                setBackgroundDrawableResource(android.R.color.white)
                setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
            }
            dialog = panel
        }

        private fun isQuarkOrUcPackage(value: String): Boolean {
            val name = value.lowercase()
            return name.contains("quark") || name.contains("ucmobile") ||
                name.contains("ucbrowser") || name == "com.uc.mobile" || name == "com.uc.browser"
        }

        private fun launchExternalLogin(uri: Uri): Boolean {
            if (!mobileLoginMode) return false
            val scheme = uri.scheme?.lowercase() ?: return false
            if (scheme == "http" || scheme == "https") return false
            if (scheme in setOf("javascript", "data", "blob", "file", "content", "about")) return false
            val supportedScheme = scheme.startsWith("quark") || scheme.startsWith("uc") ||
                scheme in setOf("alipays", "alipay")
            val intent = if (scheme == "intent") {
                val parsed = try {
                    Intent.parseUri(uri.toString(), Intent.URI_INTENT_SCHEME)
                } catch (_: Exception) {
                    return false
                }
                val targetScheme = parsed.data?.scheme?.lowercase().orEmpty()
                val targetPackage = parsed.`package`.orEmpty()
                if (!isQuarkOrUcPackage(targetPackage) &&
                    !targetScheme.startsWith("quark") && !targetScheme.startsWith("uc") &&
                    targetScheme !in setOf("alipays", "alipay")) return false
                parsed.addCategory(Intent.CATEGORY_BROWSABLE)
                parsed.component = null
                parsed.flags = parsed.flags and (
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                    ).inv()
                parsed
            } else {
                val external = Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)
                if (!supportedScheme) {
                    val resolved = activity.packageManager
                        .resolveActivity(external, 0)?.activityInfo?.packageName.orEmpty()
                    if (!isQuarkOrUcPackage(resolved)) return false
                }
                external
            }
            return try {
                activity.startActivity(intent)
                true
            } catch (_: ActivityNotFoundException) {
                Toast.makeText(
                    activity,
                    "未检测到对应的 App，请使用页面上的手机号或短信登录。",
                    Toast.LENGTH_LONG,
                ).show()
                false
            } catch (_: SecurityException) {
                false
            }
        }

        private fun installLoginTapHook() {
            web.evaluateJavascript(loginTapHookScript, null)
        }

        private fun startExternalLoginIntent(intent: Intent): Boolean {
            return try {
                activity.startActivity(intent)
                true
            } catch (_: ActivityNotFoundException) {
                false
            } catch (_: SecurityException) {
                false
            }
        }

        private fun launchLoginAppFromBridge(raw: String?) {
            val text = raw?.trim().orEmpty()
            val uri = if (text.isEmpty()) null else runCatching { Uri.parse(text) }.getOrNull()
            val scheme = uri?.scheme?.lowercase().orEmpty()
            if (uri != null && scheme.isNotEmpty() && scheme != "http" && scheme != "https") {
                if (scheme !in setOf("javascript", "data", "blob", "file", "content", "about")) {
                    val intent = if (scheme == "intent") {
                        val parsed = try {
                            Intent.parseUri(uri.toString(), Intent.URI_INTENT_SCHEME)
                        } catch (_: Exception) {
                            null
                        }
                        if (parsed != null &&
                            parsed.data?.scheme?.lowercase() !in setOf("javascript", "data", "blob", "file", "content", "about")) {
                            parsed.addCategory(Intent.CATEGORY_BROWSABLE)
                            parsed.component = null
                            parsed.flags = parsed.flags and (
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                                ).inv()
                            parsed
                        } else {
                            null
                        }
                    } else {
                        Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)
                    }
                    if (intent != null && startExternalLoginIntent(intent)) return
                }
            } else if (uri != null && (scheme == "http" || scheme == "https")) {
                for (pkg in quarkAppPackages) {
                    val intent = Intent(Intent.ACTION_VIEW, uri)
                        .setPackage(pkg)
                        .addCategory(Intent.CATEGORY_BROWSABLE)
                    if (intent.resolveActivity(activity.packageManager) != null &&
                        startExternalLoginIntent(intent)) return
                }
            }
            if (launchQuarkAppHome()) return
            Toast.makeText(
                activity,
                "未检测到对应的 App，请使用页面上的手机号或短信登录。",
                Toast.LENGTH_LONG,
            ).show()
        }

        private fun launchQuarkAppHome(): Boolean {
            for (pkg in quarkAppPackages) {
                val intent = activity.packageManager.getLaunchIntentForPackage(pkg) ?: continue
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (startExternalLoginIntent(intent)) return true
            }
            return false
        }

        private inner class LoginBridge {
            @JavascriptInterface
            fun openApp(url: String?) {
                main.post {
                    if (!cancelled.get() && mobileLoginMode) {
                        launchLoginAppFromBridge(url)
                    }
                }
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

        private fun exitMobileLoginAndReload() {
            if (!mobileLoginMode) return
            mobileLoginMode = false
            web.settings.userAgentString = desktopUserAgent
            clicked = false
            signedDownloadStarted = false
            preparingSong = false
            returnedToShare = false
            waitFor(25_000)
            web.loadUrl(url.toString())
        }

        private fun beginDownload(source: String, agent: String, disposition: String?, mime: String?, length: Long) {
            if (downloading || cancelled.get()) return
            val extension = if (direct) "mp3" else URLUtil.guessFileName(source, disposition, mime)
                .substringAfterLast('.', "").lowercase()
            if (extension !in audioExtensions || length > maxBytes || !trustedDownload(source, direct)) {
                fail("invalidAudio", "该文件无法作为音频下载。")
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
                    download(source, agent, target, cancelled, direct)
                    val metadata = audioMetadata(target)
                    main.post {
                        if (cancelled.get()) {
                            target.delete()
                        } else {
                            finish(metadata + mapOf("path" to target.path, "extension" to extension))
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
            if (direct) (web.parent as? ViewGroup)?.removeView(web)
            web.destroy()
            session = null
            if (error == null) result.success(file) else result.error(error.first, error.second, null)
        }
    }

    private fun trustedDownload(source: String, direct: Boolean): Boolean {
        val uri = Uri.parse(source)
        if (direct) return uri.scheme == "https" && uri.encodedAuthority in directFileHosts &&
            uri.path.orEmpty().endsWith(".mp3", ignoreCase = true)
        val host = uri.host.orEmpty()
        return uri.scheme == "https" && uri.userInfo == null && uri.port == -1 &&
            (host == "quark.cn" || host.endsWith(".quark.cn") || host.endsWith(".uc.cn") ||
                host.endsWith(".alicdn.com") || host.endsWith(".aliyuncs.com"))
    }

    private fun download(source: String, agent: String, file: File, cancelled: AtomicBoolean, direct: Boolean) {
        var url = URL(source)
        repeat(6) {
            check(!cancelled.get() && trustedDownload(url.toString(), direct))
            val connection = url.openConnection() as HttpsURLConnection
            try {
                connection.instanceFollowRedirects = false
                connection.connectTimeout = 15_000
                connection.readTimeout = 20_000
                connection.setRequestProperty("User-Agent", agent)
                if (!direct) {
                    CookieManager.getInstance().getCookie(url.toString())?.let {
                        connection.setRequestProperty("Cookie", it)
                    }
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

    private fun audioMetadata(file: File): Map<String, Long> {
        val reader = MediaMetadataRetriever()
        try {
            reader.setDataSource(file.path)
            check(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes")
            check(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) != "yes")
            val duration = checkNotNull(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull())
            val bitrate = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull()
            return buildMap {
                put("durationMs", duration)
                if (bitrate != null && bitrate > 0) put("bitrateBps", bitrate)
            }
        } finally {
            reader.release()
        }
    }
}
