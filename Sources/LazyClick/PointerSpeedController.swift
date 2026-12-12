import AppKit
import IOKit
import LazyClickCore

/// Main-run-loop event tap. Private HID identity functions are optional and runtime loaded:
/// unidentified input always passes through, so a trackpad/other mouse is never a fallback target.
final class PointerSpeedController {
    private typealias CopyHIDEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias SenderID = @convention(c) (CFTypeRef) -> UInt64
    private let copyHIDEvent: CopyHIDEvent?
    private let senderID: SenderID?
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var devices: [UInt64: Bool] = [:]
    private var scaler = PointerMotionScaler()
    private(set) var issue: String?

    init() {
        let symbols = dlopen(nil, RTLD_LAZY)
        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let symbols, let address = dlsym(symbols, name) else { return nil }
            return unsafeBitCast(address, to: type)
        }
        copyHIDEvent = load("CGEventCopyIOHIDEvent", as: CopyHIDEvent.self)
        senderID = load("IOHIDEventGetSenderID", as: SenderID.self)
        if let symbols { dlclose(symbols) }
    }

    deinit { stop() }

    func update(enabled: Bool, multiplier: Double) {
        let value = PointerSpeed.normalized(multiplier)
        if scaler.multiplier != value { scaler.multiplier = value }
        guard enabled, value != 1 else { stop(); issue = nil; return }
        guard copyHIDEvent != nil, senderID != nil else {
            stop()
            issue = "Custom pointer speed isn't available on this version of macOS."
            return
        }
        updateDisplays()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true); issue = nil; return }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<PointerSpeedController>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = controller.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if !CGEventPoster.isSynthetic(event), controller.isMagicMouse(event) {
                controller.scaler.apply(to: event)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            issue = "Custom pointer speed couldn't start. Check Accessibility access and try again."
            return
        }
        tap = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        issue = nil
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
        devices.removeAll(keepingCapacity: true)
    }

    func devicesChanged() { devices.removeAll(keepingCapacity: true) }

    func updateDisplays() {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return }
        scaler.displayBounds = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    private func isMagicMouse(_ event: CGEvent) -> Bool {
        guard let hid = copyHIDEvent?(event)?.takeRetainedValue(), let senderID else { return false }
        let id = senderID(hid)
        guard id != 0 else { return false }
        if let known = devices[id] { return known }
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard entry != 0 else { return false }
        defer { IOObjectRelease(entry) }
        let magic = Self.belongsToMagicMouse(entry)
        devices[id] = magic
        return magic
    }

    private static func belongsToMagicMouse(_ entry: io_registry_entry_t) -> Bool {
        let driverClass = "AppleMultitouchMouseHIDEventDriver"
        if IOObjectConformsTo(entry, driverClass) != 0 { return true }

        // macOS can report the AppleMultitouchDevice child as the sender. Trackpads use
        // the same child class, so verify which driver owns it in the IOService plane.
        guard IOObjectConformsTo(entry, "AppleMultitouchDevice") != 0 else { return false }
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        return IOObjectConformsTo(parent, driverClass) != 0
    }
}
