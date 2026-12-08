# An app's own NDK beside Isomer's r30 (`isomer_ndk_toolchains`)

A consumer that builds C for its own Android platform with an NDK of its own
(a local one, through rules_android_ndk), and for Isomer's platform with r30
(hermetic_android_toolchains, through `isomer_ndk_toolchains`). Checked by hand,
not in CI: it needs a second NDK on the machine.

On Linux (an arm64 host runs the NDKs' x86_64 tools through Rosetta, named
explicitly with the x86_64 execution platform):

```sh
# The app's NDK: r27c here.
curl -fsSLO https://dl.google.com/android/repository/android-ndk-r27c-linux.zip
unzip -q android-ndk-r27c-linux.zip -d /opt
export ANDROID_NDK_HOME=/opt/android-ndk-r27c

cd tests/ndk_scoped_consumer
X=--extra_execution_platforms=//:linux_x86_64_exec   # arm64 hosts only
for p in //:app_android_arm64 @isomer//platforms:android_arm64; do
  echo "== $p"
  bazel aquery $X --platforms=$p 'mnemonic("CppCompile", //:hello)' 2>/dev/null \
    | grep -oE -- '--sysroot=[^ ]+|external/[^/ ]+/toolchains/llvm/prebuilt/[^/ ]+/bin/clang' | sort -u
  bazel build $X --platforms=$p //:hello 2>&1 | tail -1
done
```

The app's platform compiles with r27c's sysroot (in `@app_ndk`), Isomer's with
r30's (in `@androidndk_linux`); both compile.
