// MIT License
// Copyright (c) 2021-2026 LinearMouse

import CoreGraphics
import Foundation

/// Plays a horizontal Dock swipe, the gesture a three-finger trackpad swipe sends to switch Spaces.
///
/// Unlike the "Move left/right a space" hot keys, a Dock swipe can start while a Space transition is still
/// animating, so repeated presses chain like repeated trackpad flicks instead of being dropped. The swipe is
/// spread over a few frames and released at a trackpad-like speed so the Dock animates the transition the
/// same way it does for a real swipe.
///
/// Since macOS 27 the Dock reads these swipes from the IOHIDEvent attached to the CGEvent and ignores the
/// gesture CGEvent fields, so the IOHIDEvent is built with private IOKit functions and stored into the
/// CGEvent's event record. The record layout is only verified on macOS 27; elsewhere `shared` is nil so
/// callers can fall back to the hot keys.
public final class DockSwipe: @unchecked Sendable {
    public enum Direction: Sendable {
        /// Move to the Space on the left.
        case left
        /// Move to the Space on the right.
        case right
    }

    public static let shared: DockSwipe? = DockSwipeAPI.shared.map(DockSwipe.init)

    /// Per-frame progress of a quick three-finger trackpad swipe, recorded on macOS 27: the trackpad reports
    /// every 8 ms, speeds up then slows down, and releases at about a fifth of a Space at a velocity near 4.
    private static let frameDeltas = [0.020, 0.025, 0.035, 0.040, 0.038, 0.032, 0.026]
    private static let frameInterval = DispatchTimeInterval.milliseconds(8)
    private static let releaseVelocity = 3.9

    private let api: DockSwipeAPI
    private let queue = DispatchQueue(label: "GestureKit.DockSwipe", qos: .userInteractive)

    // Accessed on `queue` only.
    private var timer: DispatchSourceTimer?
    private var sign = 0.0
    private var frame = 0
    private var progress = 0.0

    private init(api: DockSwipeAPI) {
        self.api = api
    }

    /// Starts a swipe. A swipe still in progress is released first, so the new one chains after it.
    public func swipe(_ direction: Direction) {
        queue.async { [self] in
            if timer != nil {
                release()
            }

            // Positive progress moves towards the Space on the left.
            sign = direction == .left ? 1 : -1
            frame = 0
            progress = 0
            post(.began)

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.frameInterval, repeating: Self.frameInterval)
            timer.setEventHandler { [self] in
                if frame < Self.frameDeltas.count {
                    post(.changed)
                } else {
                    release()
                }
            }
            self.timer = timer
            timer.resume()
        }
    }

    private func release() {
        timer?.cancel()
        timer = nil
        post(.ended)
    }

    private func post(_ phase: CGSGesturePhase) {
        var delta = 0.0
        if phase != .ended {
            delta = Self.frameDeltas[frame] * sign
            frame += 1
            progress += delta
        }
        let velocity = phase == .ended ? Self.releaseVelocity * sign : nil
        api.makeEvent(phase: phase, progress: progress, delta: delta, velocity: velocity)?
            .post(tap: .cgSessionEventTap)
    }
}

final class DockSwipeAPI: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> UnsafeMutableRawPointer?
    private typealias SetIntegerFn = @convention(c) (UnsafeMutableRawPointer, UInt32, CFIndex) -> Void
    private typealias SetFloatFn = @convention(c) (UnsafeMutableRawPointer, UInt32, Double) -> Void
    private typealias AppendFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> Void
    private typealias CopyFromCGEventFn = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?

    /// IOHIDEventType values from IOHIDFamily's IOHIDEventTypes.h.
    private static let velocityType: UInt32 = 9
    private static let dockSwipeType: UInt32 = 23
    private static let dockSwipeMotionHorizontal = 1
    private static let gestureFlavorDockPrimary = 3
    private static let phaseShift: UInt32 = 24
    /// NSEventTypeMagnify; the Dock swipe gesture events use this CGEvent type.
    private static let cgEventType = CGEventType(rawValue: 30)!

    /// Offsets of the event record inside a CGEvent and of the IOHIDEvent inside that record (macOS 27).
    private static let recordOffset = 0x18
    private static let hidEventOffset = 0xD0

    private static func field(_ type: UInt32, _ index: UInt32) -> UInt32 {
        (type << 16) | index
    }

    static let shared: DockSwipeAPI? = {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else {
            return nil
        }
        return DockSwipeAPI()
    }()

    private let create: CreateFn
    private let setInteger: SetIntegerFn
    private let setFloat: SetFloatFn
    private let append: AppendFn
    private let copyFromCGEvent: CopyFromCGEventFn

    private init?() {
        guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let create = dlsym(iokit, "IOHIDEventCreate"),
              let setInteger = dlsym(iokit, "IOHIDEventSetIntegerValue"),
              let setFloat = dlsym(iokit, "IOHIDEventSetFloatValue"),
              let append = dlsym(iokit, "IOHIDEventAppendEvent"),
              let copyFromCGEvent = dlsym(coreGraphics, "CGEventCopyIOHIDEvent") else {
            return nil
        }

        self.create = unsafeBitCast(create, to: CreateFn.self)
        self.setInteger = unsafeBitCast(setInteger, to: SetIntegerFn.self)
        self.setFloat = unsafeBitCast(setFloat, to: SetFloatFn.self)
        self.append = unsafeBitCast(append, to: AppendFn.self)
        self.copyFromCGEvent = unsafeBitCast(copyFromCGEvent, to: CopyFromCGEventFn.self)

        guard verifyLayout() else {
            return nil
        }
    }

    func makeEvent(phase: CGSGesturePhase, progress: Double, delta: Double, velocity: Double?) -> CGEvent? {
        guard let hidEvent = create(nil, Self.dockSwipeType, 0, UInt32(phase.rawValue) << Self.phaseShift) else {
            return nil
        }
        setInteger(hidEvent, Self.field(Self.dockSwipeType, 1), Self.dockSwipeMotionHorizontal)
        setInteger(hidEvent, Self.field(Self.dockSwipeType, 5), Self.gestureFlavorDockPrimary)
        setFloat(hidEvent, Self.field(Self.dockSwipeType, 2), progress)
        setFloat(hidEvent, Self.field(Self.dockSwipeType, 3), delta)

        if let velocity, let velocityEvent = create(nil, Self.velocityType, 0, 0) {
            setFloat(velocityEvent, Self.field(Self.velocityType, 0), velocity)
            setFloat(velocityEvent, Self.field(Self.velocityType, 1), velocity)
            append(hidEvent, velocityEvent, 0)
            Unmanaged<CFTypeRef>.fromOpaque(velocityEvent).release()
        }

        guard let event = CGEvent(source: nil) else {
            Unmanaged<CFTypeRef>.fromOpaque(hidEvent).release()
            return nil
        }
        event.type = Self.cgEventType
        // The CGEvent takes over the +1 reference from IOHIDEventCreate and releases it with the event.
        attach(hidEvent, to: event)
        return event
    }

    private func attach(_ hidEvent: UnsafeMutableRawPointer, to event: CGEvent) {
        let record = Unmanaged.passUnretained(event).toOpaque()
            .load(fromByteOffset: Self.recordOffset, as: UnsafeMutableRawPointer.self)
        if let previous = record.load(fromByteOffset: Self.hidEventOffset, as: UnsafeMutableRawPointer?.self) {
            Unmanaged<CFTypeRef>.fromOpaque(previous).release()
        }
        record.storeBytes(of: hidEvent, toByteOffset: Self.hidEventOffset, as: UnsafeMutableRawPointer.self)
    }

    /// Attaches a probe IOHIDEvent and checks that CoreGraphics reads back the same event.
    private func verifyLayout() -> Bool {
        guard let event = CGEvent(source: nil),
              let probe = create(nil, Self.dockSwipeType, 0, 0) else {
            return false
        }
        let record = Unmanaged.passUnretained(event).toOpaque()
            .load(fromByteOffset: Self.recordOffset, as: UnsafeMutableRawPointer?.self)
        guard record != nil else {
            Unmanaged<CFTypeRef>.fromOpaque(probe).release()
            return false
        }
        attach(probe, to: event)
        guard let copied = copyFromCGEvent(event) else {
            return false
        }
        defer { Unmanaged<CFTypeRef>.fromOpaque(copied).release() }
        return copied == probe
    }
}
