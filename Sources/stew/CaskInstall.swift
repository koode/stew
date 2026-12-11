import Foundation
import StewCore

/// The Homebrew cask's installer and uninstall scripts: `stew _cask-install` and
/// `stew _cask-uninstall`, run from the Stew.app that Homebrew unzipped into its Caskroom.
/// The installer also runs `stew setup` from the installed app, so the cask needs no
/// `postflight` block, which Homebrew has deprecated.
///
/// The cask puts Stew.app in `~/Applications`, the folder the install script uses, and
/// not in `/Applications` with an `app` stanza. Homebrew's `app` stanza runs
/// `sudo chgrp -R admin` on an app it moves into `/Applications`, and macOS refuses to
/// change the files of an app that has run once unless the terminal has the App
/// Management permission. This way nothing needs sudo, and no file inside an app that
/// has run is ever changed: a new app is a fresh copy, moved into place whole, and an
/// old one is moved aside and deleted whole, which macOS allows.
enum CaskInstall {
    /// Copies the app this binary runs from to `appDirectory/Stew.app`, replacing what is
    /// there with two renames, the way the updater swaps versions, then runs `stew setup`
    /// from the copy. `oldApp` is where an earlier version of the cask put Stew.app; a
    /// copy of stew still there is removed, or pointed out when it cannot be.
    static func install(appDirectory: String, oldApp: String?) -> Int32 {
        guard let source = AppVersion.appBundle(forExecutable: Paths.executable) else {
            fail("this stew is not inside Stew.app")
            return 1
        }
        let fileManager = FileManager.default
        let app = appDirectory + "/Stew.app"
        let staging = appDirectory + "/.Stew.app.installing"
        let previous = appDirectory + "/.Stew.app.previous"
        let version = AppVersion.installed(at: source) ?? AppVersion.running

        Launchctl.run(["bootout", "gui/\(getuid())/\(Paths.launchAgentLabel)"])

        print("==> Installing stew \(version) in \(appDirectory)")
        do {
            try fileManager.createDirectory(atPath: appDirectory, withIntermediateDirectories: true)
            try removeIfPresent(staging)
            try removeIfPresent(previous)
        } catch {
            fail("could not prepare \(appDirectory): \(error.localizedDescription)")
            return 1
        }
        // ditto keeps the code signature, the stapled ticket and Homebrew's quarantine
        // attribute, so Gatekeeper checks the copy as it would the download.
        let (copyStatus, copyOutput) = runTool("/usr/bin/ditto", [source, staging])
        guard copyStatus == 0 else {
            fail("could not copy \(source) to \(staging): \(copyOutput)")
            try? fileManager.removeItem(atPath: staging)
            return 1
        }
        let rename: (String, String) -> Int32 = { from, to in Darwin.rename(from, to) == 0 ? 0 : errno }
        do {
            if exists(app) {
                try AppSwap.swap(installed: app, staged: staging, backup: previous, rename: rename)
            } else {
                let moved = rename(staging, app)
                guard moved == 0 else { throw UpdateError.install("cannot move the new app into \(app): \(String(cString: strerror(moved)))") }
            }
        } catch {
            fail((error as? UpdateError)?.description ?? "\(error)")
            try? fileManager.removeItem(atPath: staging)
            return 1
        }
        if exists(previous) {
            do {
                try fileManager.removeItem(atPath: previous)
            } catch {
                note("could not remove the previous version at \(previous): \(error.localizedDescription)")
            }
        }
        note("\(app)")

        if let oldApp, oldApp != app {
            removeOldCopy(oldApp)
        }
        runSetup(tool: InstallLocation.executable(inApp: app))
        return 0
    }

    /// `stew setup` from the installed app, so the LaunchAgent, the skill and the hooks
    /// name that app and not the copy in the Caskroom. Homebrew links the command and the
    /// completion scripts only after this script, so setup cannot see them yet; the
    /// environment tells it that Homebrew provides both. Setup also removes completion
    /// files an install from the script wrote, which would block those links. A setup
    /// that finishes with failures says which; the app is in place either way, and
    /// `stew setup` can be run again.
    private static func runSetup(tool: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["setup"]
        var environment = ProcessInfo.processInfo.environment
        environment[Setup.homebrewCaskEnvironmentKey] = "1"
        process.environment = environment
        // Homebrew reads this output through a pipe, where stdout is buffered: flush it, so
        // what this script printed comes before setup's lines.
        fflush(stdout)
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            note("could not run \(tool) setup: \(error.localizedDescription). Run it yourself: stew setup")
            return
        }
        if process.terminationStatus != 0 {
            note("Setup did not finish completely; see above. To try again: stew setup")
        }
    }

    /// Removes `appDirectory/Stew.app` and what an install or update leaves next to it.
    /// Homebrew stops the daemon first, with the cask's `uninstall launchctl:`.
    static func uninstall(appDirectory: String) -> Int32 {
        var failures = 0
        let app = appDirectory + "/Stew.app"
        if exists(app), !isStew(app) {
            print("\(app) is not stew's app (\(Paths.launchAgentLabel)); leaving it.")
        } else {
            remove(app, &failures)
        }
        for name in [".Stew.app.installing", ".Stew.app.previous", ".stew-update"] {
            remove(appDirectory + "/" + name, &failures)
        }
        return failures == 0 ? 0 : 1
    }

    /// The copy in `/Applications` from the cask before it moved to `~/Applications`, or
    /// one the user put there. Two copies would show up in Spotlight, and only one of
    /// them is kept up to date. Deleting a whole app needs no App Management permission;
    /// only changing the files inside one does.
    private static func removeOldCopy(_ oldApp: String) {
        guard exists(oldApp), isStew(oldApp) else { return }
        do {
            try FileManager.default.removeItem(atPath: oldApp)
            note("Removed the copy of stew in \(oldApp); stew now lives in ~/Applications.")
        } catch {
            note("An older copy of stew is still in \(oldApp) and could not be removed (\(error.localizedDescription)).")
            note("stew no longer uses it. Drag it to the Trash in Finder.")
        }
    }

    private static func isStew(_ app: String) -> Bool {
        Bundle(path: app)?.bundleIdentifier == "nl.koode.stew"
    }

    private static func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }

    private static func removeIfPresent(_ path: String) throws {
        if exists(path) { try FileManager.default.removeItem(atPath: path) }
    }

    private static func remove(_ path: String, _ failures: inout Int) {
        guard exists(path) else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
            print("removed \(path)")
        } catch {
            print("could not remove \(path): \(error.localizedDescription)")
            failures += 1
        }
    }

    private static func runTool(_ path: String, _ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func note(_ text: String) { print("    \(text)") }
    private static func fail(_ text: String) { FileHandle.standardError.write(Data("stew: \(text)\n".utf8)) }
}
