# Web views

`WebView` and `WebPage` are the Isomer module's (`import Isomer`), on every
platform, Apple's included. `WebView(url:)` shows a page. `WebView(_ page:)`
shows a `WebPage`, WebKit's (iOS 26, macOS 26) in a subset: the same names
and signatures, so code written against WebKit's builds against Isomer's.

In a compiled Apple feature, the typed `AsyncSequence` returned by
`WebPage.load` and `reload` requires iOS 18 or macOS 15. A feature that
only displays a URL can still target iOS 17 or macOS 14. Native Apple
hosts use the separate WKWebView implementation.

```swift
import Isomer

struct Browser: View {
    @State private var page = WebPage()

    var body: some View {
        NavigationStack {
            WebView(page)
                .overlay(alignment: .top) {
                    if page.isLoading { ProgressView(value: page.estimatedProgress) }
                }
                .navigationTitle(page.title)
                .toolbar {
                    Button("Back") {
                        if let item = page.backForwardList.backList.last { page.load(item) }
                    }
                    .disabled(page.backForwardList.backList.isEmpty)
                }
        }
        .onAppear { page.load(URLRequest(url: URL(string: "https://swift.org")!)) }
    }
}
```

## What's there

- `WebPage(configuration:)`; `WebPage.Configuration()` (none of its
  settings yet).
- State, observable: `url`, `title`, `isLoading`, `estimatedProgress`,
  `backForwardList` (`backList`, `currentItem`, `forwardList`, and a
  subscript counting from the current item; each `Item` its `id`, `url`,
  `initialURL` and `title`).
- Navigation: `load(_: URLRequest)` (its URL; the method, headers and body
  are a plain GET's), `load(_: URL?)`, `load(html:baseURL:)`,
  `load(_: BackForwardList.Item)` (back or forward to it, as many steps as it
  is from the current item), `reload(fromOrigin:)`, `stopLoading()`. Each
  `load` and `reload` returns the navigation's events
  (`startedProvisionalNavigation`, `receivedServerRedirect`, `committed`,
  `finished`), and throws a `NavigationError` if it fails; the result can be
  ignored.
- Not there: a navigation decider, a dialog presenter, `callJavaScript`,
  snapshots and PDFs, and the rest of WebKit's `WebPage` and `WebView`
  modifiers.

`WebView(url:ephemeral: true)` keeps none of what its page stores (cookies,
local storage, databases) once it closes, and finds none of what other web
views kept: a non-persistent data store on Apple's platforms, a WebView
profile of its own on Android. An Android device whose WebView is too old for
profiles has one store for the app, emptied before and after such a view.
On those platforms a view whose `ephemeral` changes gets a new web view, and
loads its page again.

**The web and Linux don't follow `ephemeral` yet**, so don't rely on
it for privacy there. On the web the page is in an `<iframe>`, and the browser
keeps its cookies, local storage and databases as it does for any embedded
page. It may keep them apart for each site that embeds the page, but they are
there the next time. (An app on a cross-origin isolated page is the exception
in Chrome and Edge, `ephemeral` or not: its frames are `credentialless`,
docs/web_threads.md, so the page finds nothing stored before, and what it
stores goes when the app's own page closes.) Linux's WebKitGTK view uses
its ordinary store.

A page loads once its `WebView` is on screen: a `load` made before then waits
for it. One `WebView` shows a page at a time, as in WebKit.

## Each platform

| | Loads, reload, stop, back and forward | `isLoading` | `title`, `url` | `estimatedProgress` | Failures |
|---|---|---|---|---|---|
| Apple (`WKWebView`) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Android (`android.webkit.WebView`) | ✅ | ✅ | ✅ | ✅ | ✅ |
| Web (`<iframe>`)⁴ | ✅¹ | ✅¹ | same origin only² | 0, then 1 | no³ |
| Linux | the first load only | no | no | no | no |
| Windows | no: a card that opens the page | | | | |

1. The iframe sees a page's loads (its `load` event) but, for a page of
   another origin, not where the person went inside it. The history is the
   frame's own record of the loads it saw, and back and forward load that
   entry's URL again (a new load, not the browser's own history); a link
   followed inside another origin's page shows as a load of the address
   last asked for.
2. A page of the app's own origin, or HTML loaded with `load(html:)`, gives
   its address and title; another origin's gives neither (`title` stays
   `""`, `url` is the address asked for). The HTML of a wasm guest
   (`runHotBundle`) or of an app on a server runs in an origin of its own,
   so it can't reach the page or what the page keeps: it has no storage or
   cookies, and its `fetch`, modules and fonts load only what a server lets
   any site read. It still gives its title.
3. An iframe fires `load` for a page that didn't load as for one that did;
   `stopLoading()` ends the navigation with an error.
4. In Safari, HTML loaded with `load(html:baseURL:)` gets a relative
   `import("./x.js")` of its own scripts from the app's page's folder, not
   from `baseURL` (Safari 27.0.1;
   [WebKit bug 201692](https://bugs.webkit.org/show_bug.cgi?id=201692)). Import at the top of
   the script (`import { x } from "./x.js";`), or give the whole address:
   `import(new URL("./x.js", document.baseURI).href)`. Both are right in
   every browser and in Apple's `WKWebView`.

Linux (WebKitGTK, in an X11 window) shows the page's URL as `WebView(url:)`
does, and reports nothing back. The page ends with its view; it goes on
while it is only out of sight, behind a sheet, a pushed screen or another tab.
Its window floats over the app's own, so a scroll view or a bar doesn't clip
it, and while a sheet or a menu is open it is hidden. Without WebKitGTK, on Wayland, on Windows, and
wherever else Isomer's GPU renderer draws the window, a web view is a card
that opens the page in the system's browser.

## How it works

`WebView(_ page:)` is the `webview` host view, as `WebView(url:)` is, with
parameters: `page` "1", `load` (the request's number; its URL the value, an
HTML string's in `html`) and `command` (`<number>:<verb>`: `reload`,
`reloadFromOrigin`, `stop`, `go:<steps>`). The host does what a number it
hasn't seen asks (except a command it finds as it makes its view) and
reports the web view's state as the host view's value, a JSON object with
`event` (`start`, `redirect`, `commit`, `finish`, `fail`), `url`, `title`,
`progress` and `history`. The hosts: `IsomerPageWebView.kt` (Android, the
Compose renderer and the GL path), `dom_renderer.js`'s `WebFrame` (the web),
`TreeHostViews.swift` (Apple's tree renderer); `AppleWebView.swift` is a
`WKWebView` of its own. tests/renderer/WebPageTests.swift checks the Swift
side.
