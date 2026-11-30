package com.firewatch.watchdog.pano

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.net.http.SslError
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream

/**
 * 重点单位 360° 云全景原生 WebView 视图插件。
 *
 * 复用系统 Chromium WebView（支持 WebGL / Pannellum 2.5.7）承载自托管 `/admin/pano.html`：
 * - 纵深安全加固：禁用文件/内容/地理定位/数据库/表单存储，API 26+ 启用 SafeBrowsing；
 * - 严格限制主帧与子帧均仅允许同源 http/https（规范化剥离默认端口 80/443），拦截非同源资源请求与危险协议；
 * - SSL 证书异常时主动 cancel 并回传错误，避免无限转圈；
 * - 销毁时仅清理内存缓存（clearCache(false)），不误伤高德地图磁盘缓存。
 */
object WatchdogPanoramaPlugin {
    const val VIEW_TYPE = "watchdog/pano_view"
}

class WatchdogPanoramaViewFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        return WatchdogPanoramaPlatformView(context, messenger, viewId, params)
    }
}

class WatchdogPanoramaPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<*, *>?,
) : PlatformView {

    private val channel = MethodChannel(messenger, "watchdog/pano_view_$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())
    private var allowedBaseOrigin: String? = null
    private var disposed = false

    @SuppressLint("SetJavaScriptEnabled")
    private val webView: WebView = WebView(context).apply {
        val bg = (params?.get("backgroundColor") as? Number)?.toInt()
            ?: Color.parseColor("#0C0F14")
        setBackgroundColor(bg)
        settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            @Suppress("DEPRECATION")
            allowFileAccessFromFileURLs = false
            @Suppress("DEPRECATION")
            allowUniversalAccessFromFileURLs = false
            setGeolocationEnabled(false)
            databaseEnabled = false
            @Suppress("DEPRECATION")
            saveFormData = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                safeBrowsingEnabled = true
            }
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            useWideViewPort = true
            loadWithOverviewMode = true
            mediaPlaybackRequiresUserGesture = false
            cacheMode = WebSettings.LOAD_DEFAULT
        }
        overScrollMode = View.OVER_SCROLL_NEVER
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
        webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?,
            ): Boolean {
                val url = request?.url ?: return true
                val target = url.toString()
                if (request.isForMainFrame && target == "about:blank") return false
                val scheme = url.scheme?.lowercase()
                if (scheme != "http" && scheme != "https") return true
                val allowed = allowedBaseOrigin
                return allowed == null || originOf(url) != allowed
            }

            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                val url = request?.url ?: return forbiddenResponse()
                val scheme = url.scheme?.lowercase() ?: return forbiddenResponse()
                if (scheme == "blob" || scheme == "data" || url.toString() == "about:blank") {
                    return null
                }
                if (scheme != "http" && scheme != "https") {
                    return forbiddenResponse()
                }
                val allowed = allowedBaseOrigin
                if (allowed == null || originOf(url) != allowed) {
                    return forbiddenResponse()
                }
                return null
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                if (disposed || url == "about:blank") return
                dispatchBridgeMessage("""{"type":"pageStarted"}""")
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                if (disposed || url == "about:blank") return
                dispatchBridgeMessage("""{"type":"pageFinished"}""")
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?,
            ) {
                if (disposed || request?.isForMainFrame != true) return
                val message = error?.description?.toString()?.takeIf { it.isNotBlank() }
                    ?: "360° 全景页面加载失败"
                dispatchBridgeMessage("""{"type":"loadError","message":${jsonQuote(message)}}""")
            }

            override fun onReceivedSslError(
                view: WebView?,
                handler: SslErrorHandler?,
                error: SslError?,
            ) {
                handler?.cancel()
                if (disposed) return
                dispatchBridgeMessage("""{"type":"loadError","message":"安全证书校验失败，已终止加载"}""")
            }
        }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            if (disposed) {
                result.error("disposed", "全景视图已销毁", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "loadUrl" -> {
                    val rawUrl = call.argument<String>("url")?.trim()
                    val rawOrigin = call.argument<String>("allowedOrigin")?.trim()
                    val uri = rawUrl?.let { runCatching { Uri.parse(it) }.getOrNull() }
                    val scheme = uri?.scheme?.lowercase()
                    val origin = uri?.let { originOf(it) }
                    val expectedOrigin = rawOrigin?.takeIf { it.isNotBlank() }
                        ?.let { runCatching { originOf(Uri.parse(it)) }.getOrNull() }
                        ?: origin
                    if (rawUrl.isNullOrBlank() ||
                        uri == null ||
                        (scheme != "http" && scheme != "https") ||
                        origin == null ||
                        expectedOrigin == null ||
                        origin != expectedOrigin
                    ) {
                        result.error("invalid_url", "全景链接无效或非同源地址", null)
                    } else {
                        allowedBaseOrigin = expectedOrigin
                        webView.loadUrl(rawUrl)
                        result.success(null)
                    }
                }
                "reload" -> {
                    webView.reload()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = webView

    override fun dispose() {
        if (disposed) return
        disposed = true
        channel.setMethodCallHandler(null)
        mainHandler.removeCallbacksAndMessages(null)
        runCatching { webView.stopLoading() }
        runCatching { webView.loadUrl("about:blank") }
        runCatching { webView.clearHistory() }
        // 仅清理内存缓存，避免 clearCache(true) 误删同进程高德地图 WebView 的磁盘缓存。
        runCatching { webView.clearCache(false) }
        runCatching { webView.removeAllViews() }
        runCatching { webView.destroy() }
    }

    private fun forbiddenResponse(): WebResourceResponse = WebResourceResponse(
        "text/plain",
        "utf-8",
        403,
        "Forbidden",
        emptyMap(),
        ByteArrayInputStream(ByteArray(0)),
    )

    private fun dispatchBridgeMessage(payload: String) {
        mainHandler.post {
            if (disposed) return@post
            runCatching {
                channel.invokeMethod("onBridgeMessage", payload)
            }
        }
    }

    private fun originOf(uri: Uri): String? {
        val scheme = uri.scheme?.lowercase() ?: return null
        val host = uri.host?.lowercase() ?: return null
        val port = uri.port
        val isDefault = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        return if (port == -1 || isDefault) "$scheme://$host" else "$scheme://$host:$port"
    }

    private fun jsonQuote(value: String): String {
        val sb = StringBuilder(value.length + 2)
        sb.append('"')
        for (ch in value) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> sb.append(ch)
            }
        }
        sb.append('"')
        return sb.toString()
    }
}
