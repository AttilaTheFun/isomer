# Comparing Storybook on iPad

Run from `examples/` on an iPad Pro 13-inch (M5) simulator running iOS 27.2.
Use the same simulator for both renderers, with default text size and display
zoom. Set `UDID` to its identifier. Start with a dedicated simulator
without Storybook installed. Xcode can reuse a previous build on the
same simulator even when Bazel rebuilt the app.

To repeat after rebuilding, remove **only the test copy** of Storybook
from that dedicated simulator before the command below. This also
removes its saved state.

```sh
xcrun simctl uninstall "$UDID" com.LoganShire.Storybook
```

Then run the replay.

```sh
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
  --operatorName "" --batteryState charged --batteryLevel 100
bazel test //isomer/headless/storybook_headless_application:storybook_ipad_replay \
  --ios_multi_cpus=sim_arm64 --spawn_strategy=local --nocache_test_results \
  --test_env=ISOMER_SIMULATOR="$UDID" --test_timeout=900
```

The runner sets English (US) and launches each renderer by name. In light
appearance it drags each pane independently, selects the bottom row, hides
and restores the sidebar, rotates to portrait and repeats the toggle. It
checks the selection and compares each pane with its own settled frame. A
second sequence opens Settings, cancels a short drag and completes a long
one. The sheet shadow is sampled outside the panel, away from the contents.

The visual cases compare Text styles, App images, Materials, Effects,
Symbols and Transitions in light and dark appearances. The first two also
check the canvas colour and the syntax colours in the listing. For a catalogue pass, add
`--test_filter=StorybookReplayTests.StorybookReplay/testCatalogue` and
`--test_env=ISOMER_REPLAY_STORIES=all`, increasing the timeout to 7200.
This launches each example four times. For a smaller batch, use
`--test_env=ISOMER_REPLAY_STORIES=shapes.effects:images.symbols`. IDs
come from the same catalogue as the app's code listings.

The catalogue checks the sidebar colour at every launch. If the simulator
reports an appearance change without updating its display, run the same
command twice. First run `xcrun simctl ui "$UDID" appearance light` and add
`--test_env=ISOMER_REPLAY_APPEARANCE=light` to the Bazel command. Save its
test outputs before repeating with `dark` in both commands. When pinned,
the test leaves the simulator appearance alone. If the display still
disagrees, shut down and boot that simulator and repeat the setup above.

Open `tests.xcresult` from the test outputs. Pair the SwiftUI and Metal
screenshots by story, appearance and action. Check the position of controls,
type, clipping, spacing, selection and the visibility of the last row.
Differences in font rasterization can change pixels without moving a control.
A passing interaction test still needs visual review. Keep an unexpected
difference as a failing case before accepting a new reference.

## Scrolling reference

We compared the SwiftUI interaction with the techniques in ZeroKit at
[4966070](https://github.com/OskarGroth/ZeroKit/tree/4966070b5ba759eb63e158c43121865d7001c4cf).
Its SpringPhysics applies resistance to outward motion and advances the
return using elapsed time. Its Mac canvas distinguishes precise wheel
movement and momentum. The drawn renderer keeps the logical scroll offset
clamped and applies displacement during placement. This keeps the viewport
fixed and lets the same code run with a touch pointer or a wheel. AppKit
already sends wheel momentum, so it does not need an additional fling.
These changes use an independent implementation. No ZeroKit source was
copied into the renderer.
