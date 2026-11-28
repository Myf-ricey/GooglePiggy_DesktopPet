import CoreFoundation
import Darwin
import Foundation

/// Reads only the contact count from the trackpad during an active pet grab.
/// The undocumented per-contact layout is never dereferenced.
final class PetTrackpadContacts {
    private typealias Frame = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeRawPointer, Frame) -> Void
    private typealias Start = @convention(c) (UnsafeRawPointer, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeRawPointer) -> Int32

    struct Observation {
        var frames = 0
        var maxFingers = 0
    }

    private final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = true
        private var armedDevices: Set<UInt> = []
        private var observation = Observation()
        private var delivery: ((Double) -> Void)?

        init(delivery: @escaping (Double) -> Void) { self.delivery = delivery }

        func receive(device: UInt, count: Int, at time: Double) {
            let release = lock.withLock { () -> ((Double) -> Void)? in
                guard enabled else { return nil }
                observation.frames += 1
                observation.maxFingers = max(observation.maxFingers, count)
                if count == 3 { armedDevices.insert(device) }
                if count > 3 { armedDevices.remove(device) }
                guard count == 0, armedDevices.remove(device) != nil else { return nil }
                let handler = delivery
                delivery = nil
                return handler
            }
            if let release { DispatchQueue.main.async { release(time) } }
        }

        func finish() -> Observation {
            lock.withLock {
                enabled = false
                delivery = nil
                return observation
            }
        }
    }

    private static let callbackLock = NSLock()
    // Only the UI thread installs a session. The framework invokes callbacks on its own thread.
    private static var activeSession: Session?
    private static let callback: Frame = { device, _, count, _, _ in
        if let device, (0...16).contains(count) {
            let session = callbackLock.withLock { activeSession }
            session?.receive(device: UInt(bitPattern: device), count: Int(count),
                             at: ProcessInfo.processInfo.systemUptime)
        }
        // A zero return leaves gesture recognition with macOS.
        return 0
    }

    private let library: UnsafeMutableRawPointer
    private let createList: CreateList
    private let register: Register
    private let unregister: Register
    private let startDevice: Start
    private let stopDevice: Stop
    private var deviceList: CFArray?
    private var devices: [UnsafeRawPointer] = []
    private var session: Session?

    init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let library = dlopen(path, RTLD_LOCAL | RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let createList = symbol("MTDeviceCreateList", as: CreateList.self),
              let register = symbol("MTRegisterContactFrameCallback", as: Register.self),
              let unregister = symbol("MTUnregisterContactFrameCallback", as: Register.self),
              let start = symbol("MTDeviceStart", as: Start.self),
              let stop = symbol("MTDeviceStop", as: Stop.self) else {
            dlclose(library)
            return nil
        }
        self.library = library
        self.createList = createList
        self.register = register
        self.unregister = unregister
        startDevice = start
        stopDevice = stop
    }

    @discardableResult
    func start(onLift: @escaping (Double) -> Void) -> Bool {
        guard session == nil, let list = createList()?.takeRetainedValue() else { return false }
        let session = Session(delivery: onLift)
        let installed = Self.callbackLock.withLock {
            guard Self.activeSession == nil else { return false }
            Self.activeSession = session
            return true
        }
        guard installed else { return false }
        self.session = session
        deviceList = list
        for i in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, i) else { continue }
            register(device, Self.callback)
            if startDevice(device, 0) == 0 {
                devices.append(device)
            } else {
                unregister(device, Self.callback)
            }
        }
        if devices.isEmpty { _ = stop() }
        return !devices.isEmpty
    }

    @discardableResult
    func stop() -> Observation? {
        guard let session else { return nil }
        let observation = session.finish()
        Self.callbackLock.withLock { Self.activeSession = nil }
        for device in devices {
            _ = stopDevice(device)
            unregister(device, Self.callback)
        }
        devices.removeAll()
        deviceList = nil
        self.session = nil
        return observation
    }

    deinit {
        stop()
        dlclose(library)
    }
}
