// ============================================================================
// Original Author & Creator: Mohammed Awad (https://github.com/Mohammed-Awad-ENG)
// Free to use, fork, and adapt with author attribution.
// ============================================================================

// Replace the existing "launcher" CustomShortcut in Shortcuts.qml with this
// block. The SUPER hold peek dispatches the launcher on a quick tap, and closes
// the map on release through layoutMapPeekClose. This handler makes sure a
// launcher tap does not fire while the peek map is open.

CustomShortcut {
    name: "launcher"
    description: "Toggle launcher"
    onPressed: {
        // Handles Lua-dispatched taps/closes (hl.dispatch sends press).
        if (root.layoutMapPeekActive) {
            const comps = ShellState.componentsForActive();
            const popouts = comps?.bar?.popouts;
            if (popouts) {
                popouts.hasCurrent = false;
                popouts.layoutMapPeek = false;
            }
            root.layoutMapPeekActive = false;
        } else if (!root.hasFullscreen) {
            const screenState = ShellState.forActive();
            screenState.launcher = !screenState.launcher;
        }
        root.launcherInterrupted = false;
    }
    onReleased: {
        root.launcherInterrupted = false;
    }
}
