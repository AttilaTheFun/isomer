# Driving Isomer apps (0.46)

An Isomer app can be driven, by a person at a terminal, an agent, or a test,
by what it shows (its texts, buttons, fields and controls), never by pixels:
headless on a server or in a container, or headful on a phone, a simulator,
an emulator or in a browser, on this machine or another. The same SwiftUI
source still builds natively against Apple's SwiftUI with none of this in it:
driving is something a build opts into, never an API an app calls.

## The protocol and its transports

shared/wire/headless.proto is the driver's protocol (ls, info, tap, type,
set, select, swipe, longpress, back, dismiss, scene, wait, quit); shared/wire/session.proto a
head's session (drawing the app). An app serves both as an `IsomerServer`
(drive/serving), apart from any transport; adapters carry it:

| Transport | Module | For |
| --- | --- | --- |
| gRPC Swift 2, HTTP/2 | IsomerGRPCTransport (drive/grpc) | driving remotely: the CLI, tests, servers (macOS 15, iOS 18, Linux) |
| WebSockets | IsomerWebSocketTransport (drive/websocket), IsomerURLSessionConnection | clients without gRPC: browsers, the Android head, iOS before 18 |
| standard input and output, Unix sockets | IsomerProcessTransport (drive/process) | one machine, no TCP |
| a call in the same process | IsomerLocalConnection | a test hosted in the app |

`IsomerRemote` picks one by URL: `grpc://host:port`, `grpcs://…` (TLS),
`ws://host:port`, `unix:/path`, `exec:/path/to/app` (an app built headless,
started for the call).

## Serving an app

An app built headless (`--@isomer//headless`) serves itself:

```sh
ISO_DRIVE_LISTEN="grpc://127.0.0.1:7701 ws://127.0.0.1:7702 unix:/tmp/app.sock" \
ISO_HEADLESS_PROTOCOL=serve ./app
# isomer: listening grpc://127.0.0.1:7701 …
```

- `ISO_DRIVE_LISTEN`: where (port 0 is the system's choice; the bound port is
  printed). A listener on another address than the loopback needs a token:
  `ISO_DRIVE_TOKEN`, or `ISO_DRIVE_TOKEN_FILE` naming a file whose first line
  it is. Calls carry it as `authorization: Bearer <token>` (gRPC metadata, a
  WebSocket's header or its `token` query parameter).
- `ISO_DRIVE_SITE`: a directory the WebSocket listener also serves over HTTP:
  web/remote_client, the web's thin client, which draws the app
  (docs/remote_sessions.md).
- Without `ISO_DRIVE_LISTEN`, the app speaks JSON lines on standard input and
  output (a command a line); `ISO_HEADLESS_PROTOCOL=binary` serves one call
  there (what `exec:` URLs use).

## The iso CLI

`bazel run @isomer//xplat/iso -- …` (`//xplat/iso` in the examples), or the
binary it builds, which `bazel build` leaves at bazel-bin/xplat/iso/iso to run
in place or copy anywhere. It was `isomer` (drive/cli) until 0.49.

The quickest way to see it: the Storybook on the iPhone's simulator, the
Android emulator and the web, driven from one terminal at once, in the
examples:

```sh
bazel run //isomer/apple/storybook_ios_application --config=cli       # builds, installs, launches in a simulator
bazel run //isomer/android/storybook_android_application --config=cli # boots the emulator, installs, launches
bazel run //isomer/web/storybook_web_application --config=cli         # serves it and opens a browser
bazel run //xplat/iso -- apps                                  # in another shell: ios, android, web
bazel run //xplat/iso -- tap ObservableObject                  # a story, scrolled to and opened, on each
bazel run //xplat/iso -- tap Tap
bazel run //xplat/iso -- wait "Taps: 1"
bazel run //xplat/iso -- --app ios ls                          # one of them
```

`--config=cli` is `--@isomer//drive:headful`. An app built so and launched
without `ISO_DRIVER` dials the hub on its machine, ws://127.0.0.1:7710 (an
Android emulator's 10.0.2.2, its name for the machine it runs on), under its
platform's name (`ios`, `macos`, `android`, `web`; `ISO_DRIVER_NAME` another),
and again a second later whenever it isn't attached, so the apps and the CLI
start in either order (drive/serving/IsomerDriving.swift; `ISO_DRIVER=none`:
no dialling). With no application selected, the CLI drives the apps attached
to that hub, starting it in the background when none is running (`iso hub
stop` ends it): one attached, that one; several, every one at once, each
app's answers under its name; `--app ios,web` some; `--all` every one. A
command waits up to 20 seconds for the apps it names to attach. Before it
taps, types into or sets an element, a driver scrolls it into sight, as a
person would: the iPhone's through its accessibility tree, Isomer's through
the scroll holding it (Runtime.reveal).

Apps elsewhere are kept by name:

```sh
iso application add storybook exec:/path/to/storybook_headless_application
iso application add staging grpc://build-host:7701 --token-file ~/.staging-token
iso application select storybook
iso application list

iso ls                          # the screen, a line an element: button-1 "Tap", text-3 "Taps: 0"
iso ls text                     # one role: text, button, textField, toggle…
iso info                        # name, platform, renderer, window
iso inspect text-3              # one element in full: kind, actions, font, colour, its parameters
iso tap button-1                # by name (role and place), identifier or label
iso tap Tap
iso type Title "Hits"
iso set Wi-Fi 0
iso select Flavor Chocolate
iso swipe Board left
iso swipe "Weekly report" left  # a list row's trailing swipe actions, listed as buttons to tap
iso swipe "Weekly report" left Delete   # or the one named, performed
iso longpress "Weekly report"   # its context menu: its items are the screen's buttons
iso back | dismiss
iso scene background            # the app left (its scene phase), then come back to:
iso scene active                # .onChange(of: scenePhase) sees each step
iso wait "Taps: 1" --timeout 10
iso drive                       # JSON lines on standard input
iso launch …/drive/launchers/ios_launcher.sh   # a headful app of a launcher's (below)
iso launch stop ios
```

An element's name is its role and its place among that role's on the
screen, from 1 (`button-3`, `textField-1`; `text-2` the second text): any
command takes it as its target, resolved by the app against the screen
as it stands, so a name from one `ls` holds until the screen changes. A
text names the button it is in for `tap`. An element is found by the accessibility identifier and label SwiftUI gives
it, whatever modifiers stand between: an identifier outside `.padding`, a
`.background` or an app's own modifier is the button's (or the toggle's, the
field's) inside; a `List(selection:)` row takes its content's; a view with an
identifier and nothing to use in it (a text, an `.accessibilityElement(children:
.combine)` card) is listed as a `staticText`. A disabled element is listed,
disabled (`(disabled)` in `ls`), and a tap on it fails. A pushed page's bar
lists its Back (identifier `BackButton`, labelled with the title of the page
before, as UIKit's), and `back` takes it: in a sheet, the sheet's own page
before, then the sheet. `--app <name>` drives another than the selected one, `--url <url>` one with
no name, `--json` prints protobuf's JSON; with neither and none selected, the
hub's apps (above). An `exec:` application is started
on its first command and kept running on a Unix socket, so its state lasts
between commands, until `iso application stop <name>`. Applications are
kept in `~/.config/isomer/applications.json`, readable only by their user.

## Headful apps

Which builds carry the driver, and how an app embeds it: docs/driver_in_apps.md.

A headful app can't usually be reached (a simulator, an emulator, a phone, a
browser tab), so it dials out instead. Built with `--@isomer//drive:headful`
(off by default, and never in a release: such an app obeys whoever its
launch names) and launched with `ISO_DRIVER=ws://host:port`, it connects to a
hub and is driven over that connection: an Isomer app's screen read through
its runtime as the headless host's is (the web's, Android's, Linux's and
Windows' hosts), an app on Apple's SwiftUI through its accessibility tree
(below). The CLI is a hub:

```sh
iso hub --ws 7710                # a token with --token when not on the loopback
# then launch the app with ISO_DRIVER=ws://<this machine>:7710
#   (the web: ?ISO_DRIVER=…; Android: -e ISO_DRIVER …)
iso --url ws://127.0.0.1:7710 ls
```

With several apps attached, name one: `?target=<name>` (gRPC: the URL's
path), the name being the app's or its `ISO_DRIVER_NAME`. A headless app
dials out too (`ISO_DRIVER`), which is how the tests cover the hub on Linux.

**Apps on Apple's SwiftUI** (the iPhone and Mac Storybooks, and any app on
Apple's frameworks): with the flag, @isomer//apple/libraries/swift_ui links
drive/apple, which a constructor starts (the app calls nothing). It answers
the same commands from the app's accessibility tree, with the same names:
on iOS it walks UIKit's accessibility containers once the app's
accessibility is on (SwiftUI's own elements, a List's or a Form's rows and
the controls in them, give their identifiers to the selector, as XCUITest
reads them, not through UIAccessibilityIdentification; a multi-line
`TextField` is labelled by its placeholder), scrolls to what is off screen
as a person would, waits out navigation transitions and, after an action,
what it starts a moment later (a sheet presented from a sheet), and taps
what takes no activation (a list's cell, a control) as a tap would, at its
place in the window however the app is turned. `dismiss` closes what is
presented on top: escape, else a sheet a person may swipe away, as the
swipe does (its `onDismiss` runs), else its own Cancel, Close or Done.
An alert or a confirmation dialog is the screen while it is up, as
Isomer's driver gives it: its buttons, its text fields, its title and
message (the presentation's, and texts), tapped and typed into by their
labels; on iOS they are what the alert's views give accessibility, and what
they don't give (an alert whose views the walk can't reach) is read from
its UIAlertController (its actions, its text fields), an action chosen as
its button chooses it (`_dismissWithAction:`; ISO_DRIVE_ALERT_FROM_CONTROLLER=1
reads it so alone, the driver probe's check); on the Mac, its sheet's
elements, and `dismiss` presses its cancel button (the one Escape presses).
`longpress` on iOS is a finger's, delivered as UIKit delivers one: a
UITouch on the view under the element (SwiftUI's gesture container there),
in the application's touches event with the IOHIDEvent UIKit reads, held a
second and lifted (UIKit's and IOKit's SPI, as KIF makes touches: the
driver is never in a release), so a `.contextMenu` opens (its items then
the screen's buttons, as an open menu's are) and an `onLongPressGesture`
fires; should the touch open nothing where a context menu is, its
interaction presents it as the long press would (`_presentMenuAtLocation:`).
On the Mac, where a secondary click opens a context menu, `longpress` takes
the menu the view gives one (`menu(for:)`) and holds it open in the driver,
not shown, its items the screen's buttons until one is tapped or another
command comes (a menu AppKit shows tracks the mouse in a loop on the main
thread, where the driver's work would wait until it closed); a view with
none is pressed with the mouse a second, by events of the app's own queue
(the app made active first), which fires an `onLongPressGesture`. A
long press that changes nothing on the screen is an error, as Isomer's
driver's is for a view that takes none. What isn't driven: a long press's
drag (a context menu's preview dragged, a reorder), a press held for a
given time, and on the Mac a menu shown on its screen.
`scene` moves SwiftUI's scene phase as leaving the app and coming back
does: on iOS, SwiftUI's own scene delegate is told each step UIKit tells it
(will resign active, did enter background, will enter foreground, did become
active) and UIKit's notifications are posted after each, the app staying on
screen and driven (posting the notifications alone moves nothing, and a
simulator's real trip to the home screen takes seconds and suspends the
app); on the Mac the app is hidden (background), its windows put in the
Dock (inactive) or shown and brought to the front (active). Isomer's own
driver sets its runtime's phase; a test's `HeadlessApp.scene` asks the
launcher first, as `iso scene` does for an app `iso launch` started, and
the platform's own trip is taken where there is one: Android's launcher
sends the app home and brings it back, its activity stopped and resumed;
the iPhone's sends it home (SpringBoard opened: iOS suspends the app there,
so `scene(.background)` answers an empty screen and asks the app nothing)
and brings back the same process, its state as it was, as its icon does
(`simctl launch` without terminating it, from the home screen, so no other
app's "◀" link shows in the status bar), and brings back so too an app iOS
suspended because it opened another (Safari, for a link). Inactive, and
active from inactive, are the driver's, and after the launcher brings an
app back `HeadlessApp.scene(.active)` has its driver make the phase active
too: iOS can leave the scene it brought back inactive (seen on a
Shireworks slot, whose simulators no Simulator.app shows). The driver
steps from the phase SwiftUI's scene delegate was last told, by iOS or by
the driver (UIKit's scene notifications, followed from the driver's
start), so a phase the app has already moves nothing. The launcher knows
the app is suspended from RunningBoard's jetsam state where `sudo` asks no
password (`launchctl procinfo`, root's alone), else from what RunningBoard
last logged of the process in the simulator's log ("Suspending task." or
"Resuming task.", `simctl spawn … log show`, about a second a reading),
else from its scheduling priority (4 once suspended, though it can stay
where it was). Every command the launcher runs has a deadline, for a
call that hangs rather than one that is slow (a minute for a `simctl
launch` or `terminate`, tried once more if it was ended; 20 s for
`launchctl` and for the log): simctl can stop answering while SpringBoard
is busy, and a launcher stuck in one woke the app no more, so the test's
command timed out; GitHub's Mac runners are at times slow enough that
shorter deadlines (15 s) ended calls that would have answered. A
wake's launches run in the background, beside the test's requests, and a
wake 20 s after one that hasn't answered starts another beside it. In CI
(tools/ci/hosted_headful_test.sh) a test that failed while a launcher's
call gave no answer runs again, CoreSimulator started again first. Each wake is in the test's
log with the time, and the app's driver says on standard error when its
call ends and it dials again. ISO_DRIVE_TRACE=1 in the app's environment prints each reading's walk of
the tree; on the Mac it asks its own process as an
accessibility client would (AXUIElement), on the main thread. A list's row
of texts is a button, as Isomer's renderers give it. Launch with simctl's
`SIMCTL_CHILD_ISO_DRIVER=…`, or a Mac app with `ISO_DRIVER` in its
environment, to dial out somewhere else than the CLI's hub (above).

## Tests

IsomerHeadless (`@isomer//headless/isomer_headless`) is one API over every
target:

```swift
let app = try HeadlessApp(executable: path, environment: ["ISO_STORYBOOK_STORY": "state.observableobject"])
let app = try HeadlessApp(url: "grpc://127.0.0.1:7701", token: token)
let app = try HeadlessApp(connection: IsomerLocalConnection(server))
let app = try HeadlessApp(launcher: launcher, environment: ["ISO_STORYBOOK_STORY": "state.observableobject"])
try app.tap("Tap")
try app.wait(for: "Taps: 1")
```

`HeadlessApp(launcher:environment:arguments:fresh:)` drives a headful app
with the same test: the test holds a hub of its own (IsomerServing's
`IsomerHub`, on a loopback WebSocket), and the launcher, run as
`<launcher> <hub URL> <name> [KEY=VALUE…] [-- <argument>…]`, starts the app
dialling out to it (ISO_DRIVER, ISO_DRIVER_NAME), its environment the
pairs and its command line the arguments, and ends it when stopped (SIGTERM,
or a file named `stop` among its requests, which `quit()` leaves, then
signals: drive/launchers/requests.sh).

- **The time to attach.** The app has 60 s on its first launch (half of
  `timeout`, 120 s by default), then the whole on one launch more, for a
  launch a simulator lost. A job whose machines start apps slowly sets
  ISO_DRIVE_ATTACH_SECONDS in the test's environment (`--test_env=…`): the
  first launch's time, the retry's at least twice it. An iPhone simulator
  freshly booted on Linux (agent-sim) attaches in 80-90 s.

- **Fresh by default.** A launch starts with none of the app's data from
  before, as an app built headless does (`fresh: true`, the launcher's
  ISOMER_FRESH=1): the iPhone's launcher clears the app's defaults (through
  the simulator's cfprefsd), its files and its app groups' and the
  simulator's keychain; Android's runs `pm clear`; the Mac's and Linux's
  give the app a new home; the web's page has a new browser profile every
  launch anyway. `fresh: false` (`iso launch --keep-data`) keeps it, for a
  test of what lasts between launches. Windows' launcher keeps it, for now.
- **Timeouts.** A command that the app hasn't answered in
  `commandTimeout` seconds throws, naming the command and the time waited
  ("no answer to tap Send in 60 s … the app is hung, suspended or gone"):
  60 s by default, ISOMER_COMMAND_TIMEOUT (seconds) in the test's
  environment for every app (`--test_env=ISOMER_COMMAND_TIMEOUT=120`), or
  the app's `commandTimeout` for one (`app.commandTimeout = 10`), a
  `wait`'s own timeout added on top. The app's call is out of step after
  one (a late answer would answer the next command), so every command
  after it throws at once. The launch has its own (`timeout:`, 120 s to
  attach), and so do opening the call, `layout()` (the command timeout),
  `picture` (60 s) and the launcher's `scene` (300 s). While a command
  waits, every 5 s, the test asks the launcher to wake the app (a `<n>.wake`
  request, requests.sh): the iPhone's brings back an app iOS has suspended
  (one that opened Safari, or a test's `wait` on an app sent home), and
  says so in the test's log; the other launchers do nothing then. A test
  hosted in its app (`hosted()`) has the same timeout on its commands.
- **Pictures** (`picture`) are named by the platform's device as the app
  stands (`ios/phone-landscape/…`, `android/phone-landscape/…` in a wide
  window). An iPhone app that turns itself to landscape on an upright
  simulator is drawn on its side in the simulator's frame; its driver says
  how it stands (Info's `orientation`), and the iPhone's launcher turns the
  picture to match.
- **Pictures hold still:** animations are no part of a picture, so a
  spinner or a transition pictures the same in every run, with no change
  to the app. `picture` asks the app's driver to `freeze` once the screen
  has settled, and to `thaw` once the picture is taken. While frozen:
  - Isomer's runtime shows every animated value at its end (a
    `repeatForever` too), and starts no animation;
  - on Apple's platforms, the app's windows have every Core Animation
    animation removed, their layers' speed is 0, UIKit's view animations
    are off, and spinners (`UIActivityIndicatorView`, `NSProgressIndicator`)
    are stopped where they stand (drive/driver/AnimationFreeze.swift; both
    drivers);
  - the launchers hold their hosts' own: the web's (browser_check) turns
    the page's CSS and Web Animations off, and Android's sets the system's
    animation scales to 0, which Compose follows.

  An app whose driver predates `freeze` is pictured as it is. A launcher a platform, beside the
Storybook's tests (examples' headless/storybook_headless_application): the
web's (headless Chrome under browser_check `--hold`), the iPhone's (simctl
on a booted simulator), the Mac's, Android's (`am start` with the extras,
the hub's port reversed with `adb reverse`) and Linux's (under Xvfb).
:storybook_headful_{web,linux}_test run in CI's container;
:storybook_headful_{ios,macos,android}_test on GitHub's macOS and Ubuntu VMs
in a run by hand (tools/ci/hosted_headful_test.sh, the apps the container's
with their drivers in, the test built there).

The examples' //headless tests drive the Storybook built headless, and
:storybook_headful_web_test runs the same source against the web Storybook
headful (ISOMER_HEADFUL_LAUNCHER names the launcher; CI's container runs
both on every pull request). The //remote tests drive it over each
transport, with tokens, a head's session, the hub and the CLI;
//remote:headful_web_test the web Storybook in Chrome through the CLI's hub.
