// MIT License
// Copyright (c) 2021-2026 LinearMouse

import GestureKit
import KeyKit

/// Switches to the adjacent Space.
///
/// Prefers a simulated three-finger Dock swipe, which animates like a trackpad swipe and can interrupt a
/// running Space transition, so repeated presses chain. Falls back to the "Move left/right a space" hot
/// keys, which are ignored until the previous transition finishes.
func switchSpace(_ direction: DockSwipe.Direction) throws {
    if let dockSwipe = DockSwipe.shared {
        dockSwipe.swipe(direction)
        return
    }

    try postSymbolicHotKey(direction == .left ? .spaceLeft : .spaceRight)
}
