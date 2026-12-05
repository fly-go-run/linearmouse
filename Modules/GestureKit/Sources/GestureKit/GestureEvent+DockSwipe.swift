// MIT License
// Copyright (c) 2021-2026 LinearMouse

import CoreGraphics
import Foundation

/// A horizontal Dock swipe, the event a three-finger trackpad swipe sends to switch Spaces.
///
/// Unlike the "Move left/right a space" hot keys, a Dock swipe can start while a Space transition is still
/// animating, so repeated presses chain like repeated trackpad flicks instead of being dropped.
///
/// Since macOS 27 the Dock reads these swipes from the IOHIDEvent attached to the CGEvent and ignores the
/// gesture CGEvent fields, so the IOHIDEvent is built with private IOKit functions and stored into the
/// CGEvent's event record. The record layout is only verified on macOS 27; other versions return nil so
/// callers can fall back to the hot keys.
public extension GestureEvent {
    enum DockSwipeDirection: Sendable {
        /// Move to the Space on the left.
        case left
        /// Move to the Space on the right.
        case right
    }

    convenience init?(dockSwipeDirection direction: DockSwipeDirection) {
        guard let api = DockSwipeAPI.shared else {
            return nil
        }

        // Positive progress moves towards the Space on the left.
        let sign: Double = direction == .left ? 1 : -1
        let step = 0.02 * sign

        // A short flick: a few small moves followed by a fast release, like a quick three-finger swipe.
        let moves: [(CGSGesturePhase, Double)] = [(.began, 1), (.changed, 2), (.changed, 3), (.changed, 4)]
        var cgEvents: [CGEvent] = []
        for (phase, distance) in moves {
            guard let event = api.makeEvent(phase: phase, progress: step * distance, velocity: nil) else {
                return nil
            }
            cgEvents.append(event)
        }
        guard let ended = api.makeEvent(phase: .ended, progress: step * 4, velocity: 200 * sign) else {
            return nil
        }
        cgEvents.append(ended)

        self.init(cgEvents: cgEvents)
    }
}

private final class DockSwipeAPI: @unchecked Sendable {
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

    func makeEvent(phase: CGSGesturePhase, progress: Double, velocity: Double?) -> CGEvent? {
        guard let hidEvent = create(nil, Self.dockSwipeType, 0, UInt32(phase.rawValue) << Self.phaseShift) else {
            return nil
        }
        setInteger(hidEvent, Self.field(Self.dockSwipeType, 1), Self.dockSwipeMotionHorizontal)
        setInteger(hidEvent, Self.field(Self.dockSwipeType, 5), Self.gestureFlavorDockPrimary)
        setFloat(hidEvent, Self.field(Self.dockSwipeType, 2), progress)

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
