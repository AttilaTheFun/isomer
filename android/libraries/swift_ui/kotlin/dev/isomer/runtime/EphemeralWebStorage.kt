package dev.isomer.runtime

// Where a `WebView(url:ephemeral: true)` keeps what its page stores: not with
// the app's other web views, and not for the next one.
//
// Each such web view has a WebView profile of its own (its own cookies, DOM
// storage, databases and service workers). The device's WebView won't delete
// a profile while the process that loaded it lives, so a closed view's is
// emptied, and deleted by the first ephemeral web view of the app's next run.
//
// A device whose WebView is too old for profiles has one store for the whole
// app. It is emptied before the page loads and again when the view closes, so
// a page finds nothing and leaves nothing; what the app's other web views
// keep goes with it.

import android.webkit.CookieManager
import android.webkit.WebStorage
import android.webkit.WebView
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.util.UUID

/** One ephemeral web view's storage. Made before the web view loads anything
 *  (a profile can't be given to one that has); on the main thread, as the
 *  web view itself. */
internal class EphemeralWebStorage(private val webView: WebView) {
    private val profile: Profile?
    private var ready = false
    private var waiting: (() -> Unit)? = null

    init {
        profile = if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
            deleteEarlierProfiles()
            ProfileStore.getInstance().getOrCreateProfile(PREFIX + UUID.randomUUID()).also {
                WebViewCompat.setProfile(webView, it.name)
            }
        } else {
            null
        }
        if (profile != null) {
            ready = true
        } else {
            webView.clearCache(true)
            WebStorage.getInstance().deleteAllData()
            // The cookies go later than this call: the page waits for it.
            CookieManager.getInstance().removeAllCookies {
                ready = true
                waiting?.invoke()
                waiting = null
            }
        }
    }

    /** Does `load` once the storage is empty: the last one asked for, if
     *  several are before it is. */
    fun whenEmpty(load: () -> Unit) {
        if (ready) load() else waiting = load
    }

    /** The view is gone: its web view destroyed, and what it kept. */
    fun close() {
        waiting = null
        webView.stopLoading()
        if (profile == null) webView.clearCache(true)
        webView.destroy()
        (profile?.webStorage ?: WebStorage.getInstance()).deleteAllData()
        (profile?.cookieManager ?: CookieManager.getInstance()).run {
            removeAllCookies(null)
            flush()
        }
    }

    private companion object {
        const val PREFIX = "isomer-ephemeral-"
        var deleted = false

        /** The profiles the app's earlier runs left: once a run, before it
         *  has any of its own. */
        fun deleteEarlierProfiles() {
            if (deleted) return
            deleted = true
            val store = ProfileStore.getInstance()
            for (name in store.allProfileNames.filter { it.startsWith(PREFIX) }) {
                try {
                    store.deleteProfile(name)
                } catch (error: IllegalStateException) {
                    android.util.Log.w("Isomer", "a web view's profile is still in use: $error")
                }
            }
        }
    }
}
