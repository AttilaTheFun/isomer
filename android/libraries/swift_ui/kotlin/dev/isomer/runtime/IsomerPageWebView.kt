package dev.isomer.runtime

// A `WebView` host view's web view (kind "webview"), for the Compose host
// (ComposeRenderer.kt) and the GL path's host views (HostViewManager.kt).
//
// `WebView(url:)` sends only its URL: the web view loads it when it changes.
// `WebView(_ page:)` (the Isomer module's WebPage, its params `page` "1")
// also numbers what it asks: `load` (the request's number; its URL the
// value, an HTML string's in `html`, the value its base) and `command`
// ("<number>:<verb>": `reload`, `reloadFromOrigin`, `stop`, `go:<steps>`).
// A number not seen before is done, except the command the view finds when
// it is made (a new web view has nothing to reload or go back through). The
// page's state goes back as the host view's value, a JSON object (WebPage's
// `_hostReported`): `event` (start, commit, finish, fail with `error`),
// `url`, `title`, `progress` (0 to 1) and `history` (the web view's
// back-forward list: `items` of url, initialURL and title, and `index`).
//
// `ephemeral` "1" (`WebView(url:ephemeral:)`) keeps nothing the page stores
// (EphemeralWebStorage.kt): said when the view is made, and `close` when it
// goes, and a view whose `ephemeral` changes is made again.

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import org.json.JSONArray
import org.json.JSONObject

@SuppressLint("SetJavaScriptEnabled")
class IsomerPageWebView(context: Context, val ephemeral: Boolean = false, var report: (String) -> Unit = {}) {
    val webView: WebView = WebView(context)
    private val ephemeralStorage = if (ephemeral) EphemeralWebStorage(webView) else null

    /** A page's: the load number done and the command seen (null until the
     *  first update); a plain view's: the URL it loaded. */
    private var load: String? = null
    private var command: String? = null
    private var loaded: String? = null
    /** A page's view reports; a plain one doesn't. */
    private var reporting = false

    init {
        webView.settings.javaScriptEnabled = true
        webView.settings.domStorageEnabled = true
        webView.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                send(JSONObject().put("event", "start").put("url", url ?: ""))
            }

            override fun onPageCommitVisible(view: WebView, url: String?) {
                send(JSONObject().put("event", "commit").put("url", url ?: "").put("history", history()))
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                send(JSONObject().put("url", url ?: "").put("history", history()))
            }

            override fun onPageFinished(view: WebView, url: String?) {
                send(JSONObject().put("event", "finish").put("url", url ?: "")
                    .put("title", view.title ?: "").put("history", history()))
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) send(JSONObject().put("event", "fail").put("error", error.description.toString()))
            }
        }
        webView.webChromeClient = object : WebChromeClient() {
            override fun onReceivedTitle(view: WebView, title: String?) {
                send(JSONObject().put("title", title ?: "").put("history", history()))
            }

            override fun onProgressChanged(view: WebView, newProgress: Int) {
                send(JSONObject().put("progress", newProgress / 100.0))
            }
        }
    }

    /** The host view's value and params, each frame. */
    fun update(value: String, params: JSONObject?) {
        if (params?.optString("page") != "1") {
            reporting = false
            if (value.isNotEmpty() && value != loaded) {
                loaded = value
                if (ephemeralStorage != null) ephemeralStorage.whenEmpty { webView.loadUrl(value) } else webView.loadUrl(value)
            }
            return
        }
        reporting = true
        val number = params.optString("load")
        if (number != load) {
            load = number
            if (params.has("html")) {
                webView.loadDataWithBaseURL(value.ifEmpty { null }, params.optString("html"), "text/html", "utf-8", null)
            } else if (value.isNotEmpty()) {
                webView.loadUrl(value)
            }
        }
        val next = params.optString("command")
        if (next != command) {
            val first = command == null
            command = next
            if (!first && next.isNotEmpty()) perform(next.substringAfter(':'))
        }
    }

    /** The host view is gone, for good. */
    fun close() {
        ephemeralStorage?.close()
    }

    private fun perform(verb: String) {
        when {
            verb == "reload" -> webView.reload()
            verb == "reloadFromOrigin" -> {
                webView.clearCache(false)
                webView.reload()
            }
            verb == "stop" -> webView.stopLoading()
            verb.startsWith("go:") -> {
                val steps = verb.removePrefix("go:").toIntOrNull() ?: return
                if (webView.canGoBackOrForward(steps)) webView.goBackOrForward(steps)
            }
        }
    }

    private fun send(message: JSONObject) {
        if (reporting) report(message.toString())
    }

    private fun history(): JSONObject {
        val list = webView.copyBackForwardList()
        val items = JSONArray()
        for (i in 0 until list.size) {
            val item = list.getItemAtIndex(i) ?: continue
            items.put(JSONObject().put("url", item.url ?: "").put("initialURL", item.originalUrl ?: "").put("title", item.title ?: ""))
        }
        return JSONObject().put("items", items).put("index", list.currentIndex)
    }
}
