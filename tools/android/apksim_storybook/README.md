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
  - a pull request compares with its base commit's. If those are gone, it
    falls back to the latest main's and says which commit it used
    (`--base`). With none at all, the summary says "no goldens: nothing
    compared";
  - the release compares with its own commit's. It fails, and says why,
    when they're missing: main's apksim step failed or the entry expired
    (`fail-on-cache-miss`, `--require-goldens`).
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

apksim is not a whole Android system. These run on a real Android
(Waydroid in the release job: `tools/ci/hosted_android_test.sh`,
`hosted_headful_test.sh`, the proof):

- **Web views:** apksim has no browser engine, so a page stays blank. The
  web-view Storybook (`webview.apk`) and `isomer.webview` are affected.
- **Work that wakes the main thread from another thread.** Isomer's eventfd
  watched by `MessageQueue.addOnFileDescriptorEventListener` never fires on
  apksim (`nativeSetFileDescriptorEvents` is not implemented). This covers:
  - `.task`, and so `state.task`;
  - the wasm page app;
  - the headful driver.
  On apksim those stories show their first state.
- **GL surfaces:** a `GLSurfaceView` draws nothing on apksim. The GPU
  renderer and SwiftMap's map surface are affected.
- **The release's Android proof,** with the system bars as a phone draws
  them.
