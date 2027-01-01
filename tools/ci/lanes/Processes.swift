import Glibc

/// The processes this one started, and those they started.
enum Processes {
    /// A bash command with its output and errors in `log`, in a process group
    /// of its own, with no input.
    static func start(_ command: String, in directory: String, environment: [String: String], log: String) throws -> pid_t {
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory)
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // The signals this tool waits for (Signals) as they usually are.
        var none = sigset_t(), ours = Signals.waitedFor
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &ours)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        var arguments: [UnsafeMutablePointer<CChar>?] = ["bash", "-e", "-c", command].map { strdup($0) } + [nil]
        var variables: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + variables).forEach { free($0) } }
        var id = pid_t()
        let error = posix_spawnp(&id, "bash", &actions, &attributes, &arguments, &variables)
        guard error == 0 else {
            throw PlanError(description: "couldn't start a command in \(directory): \(String(cString: strerror(error)))")
        }
        return id
    }

    /// One that has ended, taken off the system's list, with its exit status
    /// (a signal's: 128 and its number). Orphans are ours too (reaper.h).
    static func ended() -> (id: pid_t, status: Int32)? {
        var status: Int32 = 0
        let id = waitpid(-1, &status, WNOHANG)
        guard id > 0 else { return nil }
        let signal = status & 0x7f
        return (id, signal == 0 ? (status >> 8) & 0xff : 128 + signal)
    }

    /// Every running process whose parent, or its parent, and so on, is this
    /// one. None else: nothing is found by its name.
    static func descendants() -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        guard let folder = opendir("/proc") else { return [] }
        defer { closedir(folder) }
        while let entry = readdir(folder) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
            }
            guard let id = pid_t(name), let parent = parent(of: id) else { continue }
            children[parent, default: []].append(id)
        }
        var found: [pid_t] = [], next = [getpid()]
        while let id = next.popLast() {
            let below = children[id] ?? []
            found += below
            next += below
        }
        return found
    }

    /// The parent of a process that still runs (a zombie has ended).
    private static func parent(of id: pid_t) -> pid_t? {
        guard let file = fopen("/proc/\(id)/stat", "r") else { return nil }
        defer { fclose(file) }
        var bytes = [CChar](repeating: 0, count: 1024)
        guard fgets(&bytes, Int32(bytes.count), file) != nil else { return nil }
        // "id (name) state parent …", the name with any character in it.
        let line = bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        guard let close = line.lastIndex(of: ")") else { return nil }
        let fields = line[line.index(after: close)...].split(separator: " ")
        guard fields.count > 1, fields[0] != "Z" else { return nil }
        return pid_t(fields[1])
    }
}

/// A child's end and the end of the job, waited for rather than interrupted by.
enum Signals {
    static var waitedFor: sigset_t {
        var set = sigset_t()
        sigemptyset(&set)
        for signal in [SIGCHLD, SIGTERM, SIGINT, SIGHUP] { sigaddset(&set, signal) }
        return set
    }

    static func block() {
        var set = waitedFor
        sigprocmask(SIG_BLOCK, &set, nil)
    }

    /// The next one, if it comes in this time.
    static func wait(milliseconds: Int) -> Int32? {
        var set = waitedFor
        var time = timespec(tv_sec: milliseconds / 1000, tv_nsec: milliseconds % 1000 * 1_000_000)
        let signal = sigtimedwait(&set, nil, &time)
        return signal > 0 ? signal : nil
    }
}
