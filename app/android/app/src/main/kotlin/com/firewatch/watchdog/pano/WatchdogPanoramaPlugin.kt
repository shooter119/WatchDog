package com.firewatch.watchdog.pano

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * 重点单位 360° 云全景原生 WebView 视图插件。
 *
 * 复用系统 Chromium WebView（支持 WebGL / Pannellum 2.5.7）承载自托管 `/admin/pano.html`：
 * - 严格限制仅允许 http/https 同源导航，禁止 file/content/javascript 协议与第三方外跳；
 * - 销毁时主动清除 sessionStorage 中的临时会话令牌并销毁 WebView，防止 WebGL 泄漏或令牌残留。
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
                if (!request.isForMainFrame) return false
                val target = url.toString()
                if (target == "about:blank") return false
                val scheme = url.scheme?.lowercase()
                if (scheme != "http" && scheme != "https") return true
                val allowed = allowedBaseOrigin
                return allowed == null || originOf(url) != allowed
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
        runCatching {
            webView.evaluateJavascript(
                "try { window.sessionStorage.removeItem('watchdog_pano_token'); } catch (_) {}",
                null,
            )
        }
        runCatching { webView.stopLoading() }
        runCatching { webView.loadUrl("about:blank") }
        runCatching { webView.clearHistory() }
        runCatching { webView.clearCache(true) }
        runCatching { webView.removeAllViews() }
        runCatching { webView.destroy() }
    }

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
        return if (port == -1) "$scheme://$host" else "$scheme://$host:$port"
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
