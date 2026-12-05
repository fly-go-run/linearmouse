// MIT License
// Copyright (c) 2021-2026 LinearMouse

import GestureKit
import KeyKit

/// Switches to the adjacent Space.
///
/// Prefers a simulated three-finger Dock swipe, which can interrupt a running Space transition so repeated
/// presses chain like trackpad flicks. Falls back to the "Move left/right a space" hot keys, which are
/// ignored until the previous transition finishes.
func switchSpace(_ direction: GestureEvent.DockSwipeDirection) throws {
    if let swipe = GestureEvent(dockSwipeDirection: direction) {
        swipe.post(tap: .cgSessionEventTap)
        return
    }

    try postSymbolicHotKey(direction == .left ? .spaceLeft : .spaceRight)
}
