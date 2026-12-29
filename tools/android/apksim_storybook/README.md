# The Android Storybook on apksim

CI checks the Compose Storybook on Android with
[apksim](https://github.com/aglose/apksim) (Apache-2.0): Android 17's
framework and an app's own code, its native libraries too, run headless in
one JVM, with no emulator and no KVM. CI's image carries it at
`/opt/apksim`, built from source at a pinned tag.

`apksim_storybook` works in five steps:

1. It launches the Storybook's APK on apksim, with its control channel.
2. It opens every story in the sidebar's order, by its link
   (`iso://story/<id>`).
3. It waits until the story settles: no frame wanted and nothing due on the
   main thread.
4. It takes a picture of the story.
5. It compares that picture with main's.

```sh
cd examples
bazel run @isomer//tools/android/apksim_storybook -- \
  --apk-target //isomer/android/storybook_android_application:storybook_android_application_apk \
  --storybook isomer/storybook --out ../.ci/apksim [--goldens ../.ci/apksim-main]
```

- **Runs are stable.** apksim draws the same pixels run after run, so a
  picture that differs from main's is the change's own. The run fails when:
  - the app ends;
  - a story draws nothing;
  - a settled story's picture differs from main's.
- **Where the pictures come from in CI:**
  - main's job keeps its pictures as `apksim-main-<commit>` in GitHub's
    Actions cache, with the commit in `commit.txt` (`--commit`);
  - a pull request compares with its base commit's alone (`--base`). It
    waits up to 5 minutes for them while main's run of that commit is still
    going. Without them it fails as "NOT COMPARED", naming the commit: an
    older commit's pictures would show other changes as the pull request's.
    Rerun the job once main's run has saved them, or bring main into the
    branch when that run has ended without them;
  - the release compares with its own commit's. It fails, and says why,
    when they're missing: main's apksim step failed or the entry expired
    (`fail-on-cache-miss`, `--require-goldens`). It also fails when a
    settled story has no picture of main's to compare with.
  - whenever main's pictures are at hand, a run that compares nothing
    (no story settled, or main's set has none of the stories run) fails. A
    pull request's new stories, which main hasn't pictured yet, are listed
    as new and not compared.
- **When a release fails for want of main's pictures:** re-run main's job
  for the release's commit (the `main` job of its push run, in the
  Actions tab, or `gh run rerun <run id> --job <job id>`). It saves
  `apksim-main-<commit>` again, and the release can then be dispatched
  again. If main's apksim step itself failed there, fix that first: a
  release of that commit can't pass until main has pictures of it. Expect
  this after a week without a release of main's latest commit, since
  GitHub drops unused entries after 7 days, and sooner when isomer's other
  caches crowd the 10 GB.
- **Cache size:** one commit's set is about 15 MB (104 pictures of about
  150 KB each, already compressed). GitHub drops an entry after 7 days
  unused, and the oldest entries once the repository's caches pass 10 GB,
  shared with its other caches. So a few hundred of main's commits stay
  comparable at most, in practice the last week's.
- **Changing pictures on purpose:** a pull request labelled
  `android-pictures-change` passes when its pictures differ. Its
  `diff-<id>.png` maps show what moved.
- **Spinners:** a story that never settles, such as an indeterminate
  spinner, is pictured but not compared.
- **Speed:** about 85 s for the 104 stories on a Nimbus runner, with a peak
  of 0.3 GB. Waydroid took 199 s for its 16 stories and 488 s for the
  proof's pictures.

## What stays on Waydroid

Work that wakes the main thread from another thread runs on apksim too:
its looper never fires the file-descriptor events Isomer's main-queue
eventfd uses, so the startup check (#652) hands that wake to a watcher
thread there. `.task`, `state.task` and the wasm page app settle on apksim
as on a phone.

apksim is not a whole Android system. These run on a real Android
(Waydroid in the release job: `tools/ci/hosted_android_test.sh`,
`hosted_headful_test.sh`, the proof):

- **Web views:** apksim has no browser engine, so a page stays blank. The
  web-view Storybook (`webview.apk`) and `isomer.webview` are affected.
- **The headful driver,** which drives the app from outside, as the
  proof's and the headful tests' runs do.
- **GL surfaces:** a `GLSurfaceView` draws nothing on apksim. The GPU
  renderer and SwiftMap's map surface are affected.
- **The release's Android proof,** with the system bars as a phone draws
  them.

## Insets

`tools/android/apksim_insets` is another check on apksim. Android tells an
app the window's insets just after the first frame, and again whenever a
system bar or the keyboard comes or goes, and no view may lose its state at
that. The check opens one screen for each container
(`examples/isomer/android/insets_probe_android_application`), changes the
insets, and fails if a view that was on screen is made again.
Its last screens hold navigation stacks in a grid, in a `ViewThatFits` and with
`.fixedSize()`: it fails there if the app ends, or if a stack that has room
doesn't show its view.
`tools/ci/container_build.sh pr` runs it.

```sh
cd examples
bazel run @isomer//tools/android/apksim_insets -- --out ../.ci/apksim-insets \
  --apk-target //isomer/android/insets_probe_android_application:insets_probe_android_application_apk
```

## Gestures

`tools/android/apksim_gestures` sends real touches to the renderer's own
Compose nodes (`examples/isomer/tests/android_gestures`): a drag in a view that
the app moves back to its place under the finger must still end as a drag, one
the system takes must be cancelled, and a view at rest must let a tap through
to the button behind it. `tools/ci/container_build.sh pr` runs it.

```sh
cd examples
bazel run @isomer//tools/android/apksim_gestures -- --out ../.ci/apksim-gestures \
  --apk-target //isomer/tests/android_gestures:gestures_apk
```
