import AppKit
import Carbon.HIToolbox

/// Keeps other programs from reading along while a terminal asks for a secret,
/// as macOS does for a password field and Terminal with Secure Keyboard Entry.
///
/// It is a switch for the whole computer: while it is on no other program sees a
/// key, those for its own shortcuts included. So it is on only while such a
/// terminal has the keyboard, and off as soon as another app does.
@MainActor
final class SecureTyping {
    static let shared = SecureTyping()

    private struct Terminal {
        weak var view: NSView?
        var isAsking: @MainActor () -> Bool
    }

    private(set) var isOn = false
    private var terminals: [Terminal] = []
    private var observer: CFRunLoopObserver?
    private let hasKeyboard: @MainActor (NSView) -> Bool
    private let turn: @MainActor (_ on: Bool) -> Void

    /// Both are for tests, which have no keyboard to give and must not take it
    /// from the rest of the computer.
    init(hasKeyboard: @escaping @MainActor (NSView) -> Bool = SecureTyping.isTypedInto,
         turn: @escaping @MainActor (_ on: Bool) -> Void = SecureTyping.turn) {
        self.hasKeyboard = hasKeyboard
        self.turn = turn
    }

    /// For as long as `isAsking` says so. What is said no to once is forgotten.
    func protect(_ view: NSView, while isAsking: @escaping @MainActor () -> Bool) {
        terminals.append(Terminal(view: view, isAsking: isAsking))
        update()
        guard observer == nil, !terminals.isEmpty else { return }
        // The keyboard moves with a click, a tab, a form, another app, and a
        // question ends with a word from the server. All of it has been dealt with
        // when the main thread is about to wait, and no further key has come.
        let made = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.update() }
        }
        observer = made
        CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
    }

    func update() {
        terminals.removeAll { $0.view == nil || !$0.isAsking() }
        let isNeeded = terminals.contains { $0.view.map(hasKeyboard) ?? false }
        // macOS counts: turned on twice, once would not turn it off.
        if isNeeded != isOn {
            isOn = isNeeded
            turn(isNeeded)
        }
        if terminals.isEmpty, let observer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = nil
        }
    }

    static func isTypedInto(_ view: NSView) -> Bool {
        guard NSApp.isActive, let window = view.window else { return false }
        return window.isKeyWindow && window.firstResponder === view
    }

    static func turn(_ on: Bool) {
        if on { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }
}
