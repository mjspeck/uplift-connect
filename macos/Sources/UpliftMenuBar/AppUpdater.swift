import AppKit
import OSLog
import UpliftUpdate

private let log = Logger(subsystem: "com.mattspeck.uplift-connect", category: "update")

/// Finds a newer release on GitHub and installs it with install.sh, the script the README installs
/// and updates with (see docs/adr/0007-update-through-install-script.md). Only the installed variant
/// checks: a development build is built from a checkout, and `app.sh` updates it.
@MainActor
final class AppUpdater {
    static let repository = "mjspeck/uplift-connect"
    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let installerURL = "https://raw.githubusercontent.com/\(repository)/main/install.sh"
    static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/uplift-connect/update.log")

    /// The running app's version; nil under `swift run`, whose binary has no Info.plist.
    let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        .flatMap { ReleaseVersion($0) }
    /// The latest release, once a check finds one newer than `current`.
    private(set) var available: ReleaseVersion?
    /// The release install.sh is installing. It quits this app before replacing it.
    private(set) var installing: ReleaseVersion?
    /// Called when `available` or `installing` changes, and with a message when an update fails.
    var onChange: (() -> Void)?
    var onFailure: ((String) -> Void)?
    private var timer: Timer?
    private var exitSource: DispatchSourceProcess?

    func start() {
        guard !AppVariant.isDevelopmentBuild, current != nil else { return }
        check()
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 10 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        Task {
            do {
                let latest = try await Self.latestRelease()
                guard let current, latest > current, latest != available else { return }
                available = latest
                onChange?()
            } catch {
                log.error("Checking for a new release failed: \(error, privacy: .public)")
            }
        }
    }

    /// `releases/latest` redirects to the latest release's tag page. install.sh looks it up the
    /// same way: unlike the REST API, it isn't rate-limited.
    private static func latestRelease() async throws -> ReleaseVersion {
        var request = URLRequest(url: URL(string: "https://github.com/\(repository)/releases/latest")!)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, let url = http.url,
              let version = ReleaseVersion(latestReleaseURL: url)
        else { throw URLError(.badServerResponse) }
        return version
    }

    /// Whether install.sh would replace this bundle: it updates the copy in ~/Applications or
    /// /Applications. A copy anywhere else would keep running next to the one install.sh adds.
    let canInstallInPlace: Bool = {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let applications = [
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
            URL(filePath: "/Applications"),
        ]
        return applications.contains { $0.resolvingSymlinksInPath() == folder }
    }()

    var releasePage: URL? {
        available.map { URL(string: "https://github.com/\(Self.repository)/releases/tag/v\($0)")! }
    }

    /// Runs install.sh for the available release, app only. The script downloads the release,
    /// quits this app, swaps the bundle, and opens the new one. It runs in its own session with
    /// none of this app's file descriptors, so it outlives the app and the new app can take the
    /// recorder lock at once. If it fails after quitting the app, the wrapper reopens the app.
    /// The menu stays up and shows the update in progress until install.sh quits this app.
    func install() {
        guard let version = available, installing == nil else { return }
        let wrapper = """
            script=$(mktemp) || exit 1
            trap 'rm -f "$script"' EXIT
            echo "Updating to $UPLIFT_VERSION at $(date)"
            curl -fsSL "$UPLIFT_INSTALLER" -o "$script" && sh "$script" && exit 0
            status=$?
            open "$UPLIFT_APP"
            exit $status
            """
        let environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "TMPDIR": NSTemporaryDirectory(),
            "UPLIFT_VERSION": version.description,
            "UPLIFT_NO_CLI": "1",
            "UPLIFT_QUIT_PID": String(ProcessInfo.processInfo.processIdentifier),
            "UPLIFT_INSTALLER": Self.installerURL,
            "UPLIFT_APP": Bundle.main.bundlePath,
        ]
        do {
            try FileManager.default.createDirectory(
                at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let pid = try Self.spawnDetached(
                ["/bin/sh", "-c", wrapper], environment: environment.map { "\($0)=\($1)" }, output: Self.logURL.path
            )
            installing = version
            watchExit(of: pid)
        } catch {
            log.error("Starting the update failed: \(error, privacy: .public)")
            onFailure?("Couldn't start the update: \(error.localizedDescription)")
        }
        onChange?()
    }

    /// Reports a failure if install.sh exits without having quit this app, such as when the
    /// download fails or another install holds the lock.
    private func watchExit(of pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                var status: Int32 = 0
                waitpid(pid, &status, 0)
                guard let self else { return }
                self.exitSource?.cancel()
                self.exitSource = nil
                self.installing = nil
                // WIFEXITED and WEXITSTATUS are macros Swift doesn't import.
                let exitedCleanly = status & 0x7f == 0 && (status >> 8) & 0xff == 0
                if exitedCleanly {
                    // A successful install quits this process. Still running means the old
                    // copy was left in place, which used to look like the update did nothing.
                    log.error("install.sh exited 0 but this app is still running")
                    self.onFailure?("Update didn't restart the app; see ~/Library/Logs/uplift-connect/update.log")
                } else {
                    log.error("install.sh failed with wait status \(status)")
                    self.onFailure?("Update failed; see ~/Library/Logs/uplift-connect/update.log")
                }
                self.onChange?()
            }
        }
        source.resume()
        exitSource = source
    }

    /// Starts `arguments` in a new session, with stdin from /dev/null, stdout and stderr to
    /// `output`, default signal handling, and no other inherited file descriptors.
    private static func spawnDetached(_ arguments: [String], environment: [String], output: String) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, output, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        )

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp)
        guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        return pid
    }
}
