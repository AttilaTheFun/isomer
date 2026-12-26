import ArgumentParser
import Foundation

/// The fixture's arm64 APK run by an old Android's own runtime, C library and
/// loader, from Google's emulator image, in a chroot: no emulator, so it runs
/// in any arm64 Linux container. It shows what an old Android refuses in a
/// library (relocations its loader doesn't know, functions its C library
/// hasn't) and in the bridge's Kotlin and JNI. It doesn't install the APK or
/// launch its activity: there is no package or activity manager.
struct RunOldAndroid: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run-old-android",
        abstract: "Runs the fixture's arm64 APK by Android 6's or 9's own runtime, in a chroot (arm64 Linux, as root)."
    )

    @OptionGroup var fixture: FixtureOption

    /// What `build --out` puts beside the APKs for this: libcutils' stand-in,
    /// and two libraries Android 6 refuses and Android 9 loads.
    static let libraries = ["libashmem.so", "librefused_relocations.so", "librefused_function.so"]

    @Option(help: "The directory `build --out` wrote (smoke_aarch64.apk and the libraries beside it).")
    var apks: String

    @Option(help: "Android's API level: the cell's unless given.")
    var api: Int?

    @Option(help: "Where Google's images are kept, downloaded if they aren't there.")
    var images: String = "/tmp/isomer-old-android"

    @Option(help: "How long the checks may take, in seconds.")
    var timeout: Int = 120

    /// Google's arm64 image of an Android (dl.google.com's sys-img2-3.xml).
    struct Image {
        var archive: String
        var sha256: String
        /// Where the system partition's files are in its file system: the
        /// partition is /system itself, or (from Android 9) the root.
        var system: String
        /// Whether its runtime needs /dev/ashmem (ashmem.c).
        var needsAshmem: Bool
    }

    static let released: [Int: Image] = [
        23: Image(archive: "arm64-v8a-23_r07.zip", sha256: "74427db25e4b56a424d4f7d874a253bcd43c0db7be2c7b0b5dbb142e860131a4", system: "", needsAshmem: true),
        28: Image(archive: "arm64-v8a-28_r02.zip", sha256: "86844d2edf6ba7c7f11261f6be3fb37788c985cfcf3b8924cfe9f57a1ccbc0a9", system: "/system", needsAshmem: false),
    ]

    func run() throws {
        let cell = try fixture.cell()
        let api = api ?? cell.api
        guard let image = Self.released[api] else {
            throw ValidationError("no image for API \(api): \(Self.released.keys.sorted().map(String.init).joined(separator: ", "))")
        }
        guard getuid() == 0 else { throw ToolFailure("chroot needs root") }
        let root = try unpacked(image, api: api)

        // The APK's library as an installed app has it: a file, in a
        // directory the runtime looks in. A new directory for each run.
        let app = "/data/local/tmp/smoke-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root + app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root + app) }
        try runChecked(["unzip", "-q", "-j", "\(absolute(apks))/smoke_aarch64.apk", "lib/arm64-v8a/*", "-d", "\(root)\(app)"])
        try FileManager.default.copyItem(atPath: "\(absolute(apks))/smoke_aarch64.apk", toPath: "\(root)\(app)/smoke.apk")
        for name in Self.libraries {
            try FileManager.default.copyItem(atPath: "\(absolute(apks))/\(name)", toPath: "\(root)\(app)/\(name)")
        }
        let runtime = Runtime(root: root, app: app, preload: image.needsAshmem ? "\(app)/libashmem.so" : nil, timeout: TimeInterval(timeout))

        let result = try runtime.start([])
        guard result.status == 0 else {
            for line in result.lines { print("  | \(line)") }
            throw ToolFailure("API \(api)'s own runtime ended with exit code \(result.status) (its loader's and runtime's messages are above)")
        }
        try check(lines: result.lines, i18n: cell.i18n, where: "the APK by API \(api)'s own runtime")
        try checkRefusals(runtime, api: api)
    }

    /// That a library this Android can't load is still seen to fail: what
    /// passes above would mean nothing otherwise. The two that Android 6
    /// refuses load on Android 9, so it is Android 6 that refuses them.
    func checkRefusals(_ runtime: Runtime, api: Int) throws {
        // The app's own library, cut to its first 4 KB, its headers: no
        // Android loads it. (Cut in half it has lost only its symbol table,
        // which Android 6 doesn't look at.)
        let damaged = "\(runtime.app)/libdamaged.so"
        let names = try FileManager.default.contentsOfDirectory(atPath: runtime.root + runtime.app)
        guard let library = names.first(where: { $0.hasPrefix("libsmoke_android_") && $0.hasSuffix(".so") }) else {
            throw ToolFailure("the APK has no libsmoke_android_*.so")
        }
        let whole = try Data(contentsOf: URL(fileURLWithPath: "\(runtime.root)\(runtime.app)/\(library)"))
        try whole.prefix(4096).write(to: URL(fileURLWithPath: runtime.root + damaged))

        // Each library, whether this Android loads it, and what its runtime
        // says if not (nothing, where the process crashes).
        let cases: [(name: String, path: String, loads: Bool, says: String?)] = [
            ("relocations from Android 9", "\(runtime.app)/librefused_relocations.so", api >= 28, nil),
            ("a C function from Android 9", "\(runtime.app)/librefused_function.so", api >= 28, "getrandom"),
            ("a library cut short", damaged, false, nil),
        ]
        for item in cases {
            let result = try runtime.start([item.path])
            let loaded = result.status == 0 && result.lines.contains("SDKSMOKE LOADED")
            guard loaded == item.loads else {
                for line in result.lines { print("  | \(line)") }
                throw ToolFailure("API \(api) \(loaded ? "loaded" : "refused") \(item.name), which it should \(item.loads ? "load" : "refuse")")
            }
            if !loaded {
                guard result.status != timedOut else { throw ToolFailure("API \(api) hung on \(item.name)") }
                if let says = item.says, !result.lines.contains(where: { $0.contains(says) }) {
                    for line in result.lines { print("  | \(line)") }
                    throw ToolFailure("API \(api) refused \(item.name), but not for that: nothing it said has \"\(says)\"")
                }
            }
            print("  | ok \(loaded ? "loads" : "refuses") \(item.name)")
        }
        print("PASS API \(api)'s own runtime loads and refuses what it should")
    }

    /// An unpacked Android with the app's files in it.
    struct Runtime {
        var root: String
        var app: String
        var preload: String?
        var timeout: TimeInterval

        /// SmokeMain, started by the image's own runtime.
        func start(_ arguments: [String]) throws -> (status: Int32, lines: [String]) {
            var environment = ["ANDROID_ROOT=/system", "ANDROID_DATA=/data", "PATH=/system/bin", "TMPDIR=\(app)", "LD_LIBRARY_PATH=\(app)"]
            if let preload { environment.append("LD_PRELOAD=\(preload)") }
            // /dev and /proc in a mount namespace of its own: gone when it
            // ends. Its errors with its output, to be read together.
            let result = try runStatus(
                ["unshare", "--mount", "sh", "-c",
                 "mount --bind /dev \"$0/dev\" && mount -t proc proc \"$0/proc\" && exec chroot \"$@\" 2>&1",
                 root, root, "/system/bin/env", "-i"] + environment
                    + ["/system/bin/dalvikvm64", "-cp", "\(app)/smoke.apk", "dev.isomer.sdksmoke.SmokeMain"] + arguments,
                capture: true, timeout: timeout)
            return (result.status, result.output.split(whereSeparator: { $0.isNewline }).map(String.init))
        }
    }

    /// The image's files needed to run a program, in a directory kept between
    /// runs: made whole under another name first, then moved into place.
    func unpacked(_ image: Image, api: Int) throws -> String {
        let files = FileManager.default
        let images = absolute(images)
        let root = "\(images)/api\(api)"
        if files.fileExists(atPath: root) { return root }
        let work = "\(images)/work-\(UUID().uuidString)"
        try files.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(atPath: work) }

        let archive = "\(work)/\(image.archive)"
        try runChecked(["curl", "-fsSL", "--retry", "5", "--retry-all-errors", "--retry-delay", "10", "-o", archive,
                        "https://dl.google.com/android/repository/sys-img/android/\(image.archive)"])
        let sum = try runChecked(["sha256sum", archive], capture: true).prefix(64)
        guard sum == image.sha256 else { throw ToolFailure("\(image.archive)'s checksum is \(sum), not \(image.sha256)") }
        try runChecked(["unzip", "-q", "-j", archive, "arm64-v8a/system.img", "-d", work])

        for directory in ["system", "dev", "proc", "data/local/tmp", "data/dalvik-cache/arm64"] {
            try files.createDirectory(atPath: "\(work)/root/\(directory)", withIntermediateDirectories: true)
        }
        // debugfs reads an ext4 file system without mounting it.
        let offset = try Self.partitionOffset(ofImage: "\(work)/system.img")
        let dumps = ["bin", "lib64", "framework", "etc", "usr"].map { "rdump \(image.system)/\($0) \(work)/root/system" }
        try (dumps.joined(separator: "\n") + "\n").write(toFile: "\(work)/dump", atomically: true, encoding: .utf8)
        try runChecked(["debugfs", "-f", "\(work)/dump", "\(work)/system.img?offset=\(offset)"], capture: true)
        guard files.isExecutableFile(atPath: "\(work)/root/system/bin/dalvikvm64") else {
            throw ToolFailure("\(image.archive)'s system image has no dalvikvm64")
        }
        try files.moveItem(atPath: "\(work)/root", toPath: root)
        return root
    }

    /// Where the image's first partition starts: 0 for a bare file system,
    /// or as its GUID partition table says.
    static func partitionOffset(ofImage path: String) throws -> UInt64 {
        guard let file = FileHandle(forReadingAtPath: path) else { throw ToolFailure("can't read \(path)") }
        defer { try? file.close() }
        func bytes(at offset: UInt64, _ count: Int) throws -> [UInt8] {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: count), data.count == count else { throw ToolFailure("\(path) is cut short") }
            return [UInt8](data)
        }
        func number(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        let sector: UInt64 = 512
        let header = try bytes(at: sector, 80)
        guard Array(header[0..<8]) == Array("EFI PART".utf8) else { return 0 }
        let entry = try bytes(at: number(header[72..<80]) * sector, 48)
        return number(entry[32..<40]) * sector
    }
}
