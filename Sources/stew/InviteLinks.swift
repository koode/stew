import AppKit
import StewLink

/// A pairing code that arrived as a link, until Settings ▸ Remote fills it in.
final class PairingInvite: ObservableObject {
    static let shared = PairingInvite()
    /// The stew:// code.
    @Published var code: String?
}

/// The links stew opens: a pairing code as `stew://pair?code=…` or as its
/// stewcli.com/app/invite link. A link only fills in Settings ▸ Remote ▸ Enter a code;
/// the person still presses Pair, compares the digits and allows the other Mac.
enum InviteLinks {
    /// The stew:// code in `link`, or nil when it holds none.
    static func code(in link: String) -> String? {
        let code = PairingCode.pasted(link)
        return code.hasPrefix(PairingCode.prefix) ? code : nil
    }
}

/// Takes the links macOS sends to Stew.app: to the daemon while it runs, else to the
/// process that macOS starts for the link (`AppLaunch`). `opened`, when set, hears of a
/// plain open with no link; without it AppKit keeps handling those.
final class LinkEvents: NSObject {
    private let link: (String) -> Void
    private let opened: (() -> Void)?

    init(link: @escaping (String) -> Void, opened: (() -> Void)? = nil) {
        self.link = link
        self.opened = opened
        super.init()
        let events = NSAppleEventManager.shared()
        events.setEventHandler(self, andSelector: #selector(getURL(_:reply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        guard opened != nil else { return }
        for eventID in [kAEOpenApplication, kAEReopenApplication] {
            events.setEventHandler(self, andSelector: #selector(openApplication(_:reply:)), forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(eventID))
        }
    }

    @objc private func getURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue else { return }
        link(text)
    }

    @objc private func openApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        opened?()
    }
}

/// Finder, `open` or a link started Stew.app while the daemon may not run: hand what
/// opened it to the daemon, starting it if needed. A link opens Settings ▸ Remote with
/// its code; a plain open shows the setup window until the person went through it, else
/// Settings.
enum AppLaunch {
    /// How long to wait for the event that says why the app opened. It comes at once;
    /// this only bounds a launch that sends none.
    private static let eventWait: TimeInterval = 1

    static func run() -> Never {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.finishLaunching()
        var link: String?
        var opened = false
        // Installed after finishLaunching, so these handlers replace AppKit's own.
        let events = LinkEvents(link: { link = $0 }, opened: { opened = true })
        let deadline = Date(timeIntervalSinceNow: eventWait)
        while link == nil, !opened, Date() < deadline {
            guard let event = application.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) else { break }
            application.sendEvent(event)
        }
        withExtendedLifetime(events) {}
        let control = link.map { "open-link \($0)" } ?? "launch"
        exit(Client.sendControl(control, startDaemon: true) == nil ? 1 : 0)
    }
}
