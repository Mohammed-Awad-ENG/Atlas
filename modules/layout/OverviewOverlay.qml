pragma ComponentBehavior: Bound

// ============================================================================
// Original Author & Creator: Mohammed Awad (https://github.com/Mohammed-Awad-ENG)
// Free to use, fork, and adapt with author attribution.
// ============================================================================

import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import Caelestia.Config
import qs.components
import qs.components.containers
import qs.components.images
import qs.services
import qs.utils
import "."
import "SpatialCanvas.js" as Spatial

/**
 * OverviewOverlay — true zoom-out view for Custom 2D.
 *
 * The live windows stay at 100% size and are stacked at the viewport origin.
 * This overlay captures each selected toplevel live and paints it scaled into
 * a 2x2 page, so an app keeps its normal full-size layout instead of reflowing
 * into a tiny window. A Float Place is captured as a single cell, with its
 * internal windows tiled inside that cell.
 *
 * The surface lives on the Top layer and is created before the shell "drawers"
 * surface, so Caelestia's bar and side panels render above the overview and
 * keep receiving input while the 2x2 grid is open. The surface is kept mapped
 * (but empty and input-masked) when the overview is closed so its stacking
 * order never changes.
 */
Scope {
    id: root

    readonly property bool overviewActive: LayoutState.activeMode === "custom" && LayoutState.customPreset === "overview"
    readonly property var plan: {
        root.overviewActive;
        LayoutState.updateTick;
        Hypr.activeWsId;
        Hypr.focusedMonitor;
        Hypr.toplevels.values;
        if (!root.overviewActive)
            return null;
        const rawCoords = LayoutState.activeCoords;
        if (!rawCoords)
            return null;
        const liveCoords = {};
        let count = 0;
        for (const addr in rawCoords) {
            if (root.toplevelFor(addr)) {
                liveCoords[addr] = rawCoords[addr];
                count++;
            }
        }
        if (count === 0)
            return null;
        return Spatial.overviewPlan(liveCoords, LayoutState.activeAddr, Hypr.focusedMonitor, 0);
    }

    property int selectedIndex: 0

    // True once the user has clicked into an app. The overview keeps drawing the
    // 2x2 grid, but releases the keyboard grab so typing goes to the app.
    property bool keyboardToApp: false

    // Click-through state. A small cutout is punched in the layer input mask at
    // the mapped full-size app coordinate, the real cursor is warped there,
    // clicked, and warped back. This lets a click inside a scaled preview reach
    // the real app without leaving the overview.
    property bool injecting: false
    property int injectDx: 0
    property int injectDy: 0
    property string hoverAddr: ""
    property string injectAddr: ""
    property bool maskReady: false
    // Preferred click-through path: leave the pointer alone and move the real
    // app under it for the few milliseconds of the click. This avoids the
    // visible cursor warp entirely. The old warp path remains as a fallback.
    property bool useWindowMoveInjection: true
    property bool previewsFrozen: false
    property bool moveActive: false
    property string moveAddr: ""
    property int restoreX: 0
    property int restoreY: 0
    property int clickX: 0
    property int clickY: 0
    // Cursor hiding is temporarily disabled: toggling cursor:invisible through
    // hl.config on every click caused DRM cursor-plane churn and destabilized
    // the compositor on this host. Keep it behind a flag until a safe method is
    // available; clicks must still work even when the cursor is visible.
    property bool hideCursorDuringInjection: false
    property int passX: 0
    property int passY: 0
    property int passRadius: 0

    property string injectExtra: '"$W" pointer click left'
    property string injectButton: "left"

    function setInjectClick(button: string): void {
        injectButton = button || "left";
        if (injectButton === "right")
            injectExtra = '"$W" pointer click right';
        else if (injectButton === "middle")
            injectExtra = '"$W" pointer click middle';
        else
            injectExtra = '"$W" pointer click left';
    }

    function setInjectScroll(dx: int, dy: int): void {
        injectButton = "scroll";
        // wlrctl pointer scroll takes Y [X]; use discrete steps.
        injectExtra = '"$W" pointer scroll ' + dy + ' ' + dx;
    }
    property bool warnedMissingWlrctl: false

    function realRectFor(cellData: var, address: string): var {
        if (!plan || !cellData || !address)
            return null;
        // The plan can briefly outlive a window that was just closed. Never
        // aim an injected click at an app that no longer exists, otherwise the
        // click lands on whatever unrelated window is underneath.
        if (!root.toplevelFor(address))
            return null;
        const p = plan;
        let list;
        if (cellData.addresses.length > 1) {
            list = Spatial.computeDwindleRects(cellData.addresses, p.screenX, p.screenY, p.screenW, p.screenH, p.gap, cellData.gx, cellData.gy);
        } else {
            list = [{
                    address: cellData.addresses[0],
                    x: p.screenX,
                    y: p.screenY,
                    width: p.screenW,
                    height: p.screenH
                }];
        }
        for (let i = 0; i < list.length; i++) {
            if (list[i].address === address)
                return list[i];
        }
        return list.length > 0 ? list[0] : null;
    }

    function previewAt(cellData: var, localX: real, localY: real): var {
        const wins = cellData.windows || [];
        for (let i = 0; i < wins.length; i++) {
            const w = wins[i];
            if (localX >= w.x && localX < w.x + w.width && localY >= w.y && localY < w.y + w.height)
                return w;
        }
        return null;
    }

    /**
     * App address that close/move actions should use for a cell. A Float Place
     * can hold several windows, so prefer the one that is currently active.
     */
    function preferredAddrFor(cellData: var): string {
        if (!cellData || !cellData.addresses || cellData.addresses.length === 0)
            return "";
        if (cellData.addresses.indexOf(LayoutState.activeAddr) !== -1)
            return LayoutState.activeAddr;
        return cellData.addresses[0] || "";
    }

    /**
     * Cell occupying a fixed grid position, or null for an empty slot.
     * Empty slots are drawn as wallpaper so leftover windows never show
     * through when fewer than four apps are available.
     */
    function cellAt(col: int, row: int): var {
        if (!plan)
            return null;
        for (let i = 0; i < plan.cells.length; i++) {
            if (plan.cells[i].col === col && plan.cells[i].row === row)
                return plan.cells[i];
        }
        return null;
    }

    function syncSelectedAddr(): void {
        const cellData = (plan && plan.cells[root.selectedIndex]) ? plan.cells[root.selectedIndex] : null;
        LayoutState.overviewSelectedAddr = cellData ? root.preferredAddrFor(cellData) : "";
    }

    /**
     * Pre-arm the click-through cutout while the pointer is over a cell.
     *
     * Hovering only prepares the input region and highlights the acting app for
     * Super+C / Super+Ctrl+arrows. It must not raise the app or change which
     * window gets focused when the overview closes.
     */
    function armCell(cellData: var, cellScreenX: real, cellScreenY: real, localX: real, localY: real): void {
        if (!plan || !cellData || injecting)
            return;
        const preview = previewAt(cellData, localX, localY);
        if (!preview)
            return;
        if (!root.toplevelFor(preview.address))
            return;
        hoverAddr = preview.address;
        LayoutState.overviewSelectedAddr = preview.address;
        if (useWindowMoveInjection) {
            // The cutout is opened only after the app has been moved under the
            // stationary pointer. Opening it on hover would steal pointer focus
            // from the overview as soon as the cursor entered a preview.
            passRadius = 0;
            maskReady = false;
            return;
        }
        const real = realRectFor(cellData, preview.address);
        if (!real)
            return;
        const u = Math.max(0, Math.min(0.999, (localX - preview.x) / Math.max(1, preview.width)));
        const v = Math.max(0, Math.min(0.999, (localY - preview.y) / Math.max(1, preview.height)));
        const targetX = Math.round(real.x + u * real.width);
        const targetY = Math.round(real.y + v * real.height);
        // A 12x12 cutout tolerates a few pixels of pointer movement between the
        // last hover update and the forwarded press.
        const changed = preview.address !== hoverAddr || Math.abs(passX - targetX) > passRadius || Math.abs(passY - targetY) > passRadius;
        passX = targetX;
        passY = targetY;
        passRadius = 6;
        hoverAddr = preview.address;
        if (changed) {
            maskReady = false;
            armTimer.restart();
        }
    }

    function moveAppTo(addr: string, x: int, y: int): void {
        if (!addr)
            return;
        if (Hypr.usingLua)
            Hypr.dispatch('hl.dsp.window.move({ window = "address:' + addr + '", x = ' + x + ', y = ' + y + ' })');
        else
            Hypr.dispatch('movewindowpixel exact ' + x + ' ' + y + ',address:' + addr);
    }

    function restoreMovedApp(): void {
        if (!moveActive)
            return;
        const addr = moveAddr;
        moveActive = false;
        moveAddr = "";
        moveAppTo(addr, restoreX, restoreY);
    }

    function startClick(): void {
        if (!injecting)
            return;
        injectProc.command = ["sh", "-c", injectionCommand()];
        injectProc.running = true;
    }

    /**
     * Click-through by moving the app, not the pointer.
     *
     * The cursor stays exactly where the user left it. The real app is shifted
     * so the clicked local point in the preview is under the stationary cursor;
     * a 12x12 input cutout is then opened at the cursor, the click is injected
     * there, and the app is shifted back. This avoids both the visible cursor
     * warp and runtime cursor hiding.
     */
    function beginMoveInjection(preview: var, real: var, sourceX: int, sourceY: int, targetX: int, targetY: int): void {
        // Restore to the layout rect, not to toplevel.lastIpcObject.at. The IPC
        // object can lag one move behind after a previous click, which made the
        // next injection start from the old off-screen coordinate and left the
        // app parked there.
        const oldX = Math.round(real.x);
        const oldY = Math.round(real.y);

        injectAddr = preview.address;
        clickX = sourceX;
        clickY = sourceY;
        maskReady = false;
        passRadius = 0;
        moveAddr = preview.address;
        restoreX = oldX;
        restoreY = oldY;
        moveActive = true;
        previewsFrozen = true;
        injecting = true;
        keyboardToApp = true;

        // Raise first, then park the clicked local point under the cursor. The
        // app stays hidden behind the still-full-screen overview input mask, so
        // no other window can take pointer focus while it moves.
        LayoutState.raiseOverviewApp(Hypr.activeWsId, preview.address);
        moveAppTo(moveAddr, oldX + (sourceX - targetX), oldY + (sourceY - targetY));
        moveTimer.interval = 20;
        moveTimer.restart();
    }

    function interactScroll(cellData: var, cellScreenX: real, cellScreenY: real, localX: real, localY: real, angleDx: int, angleDy: int): void {
        if (!plan || !cellData || injecting)
            return;
        const preview = previewAt(cellData, localX, localY);
        if (!preview)
            return;
        if (!root.toplevelFor(preview.address))
            return;
        const real = realRectFor(cellData, preview.address);
        if (!real)
            return;

        const u = Math.max(0, Math.min(0.999, (localX - preview.x) / Math.max(1, preview.width)));
        const v = Math.max(0, Math.min(0.999, (localY - preview.y) / Math.max(1, preview.height)));
        const targetX = Math.round(real.x + u * real.width);
        const targetY = Math.round(real.y + v * real.height);
        const sourceX = Math.round(cellScreenX + localX);
        const sourceY = Math.round(cellScreenY + localY);

        const stepY = angleDy === 0 ? 0 : -Math.sign(angleDy) * Math.max(1, Math.round(Math.abs(angleDy) / 120));
        const stepX = angleDx === 0 ? 0 : Math.sign(angleDx) * Math.max(1, Math.round(Math.abs(angleDx) / 120));
        if (stepX === 0 && stepY === 0)
            return;

        setInjectScroll(stepX, stepY);
        if (useWindowMoveInjection) {
            beginMoveInjection(preview, real, sourceX, sourceY, targetX, targetY);
        }
    }

    /**
     * Forward a pointer event from a scaled preview cell to the real app.
     *
     * cellScreenX/Y is the cell origin in monitor coordinates, localX/Y is the
     * pointer position inside the cell. The preview rect is mapped onto the
     * full-size app rect. The old path raises the app and warps the cursor to
     * the mapped point; the preferred path moves the app instead.
     */
    function interactCell(cellData: var, cellScreenX: real, cellScreenY: real, localX: real, localY: real, button: string): void {
        if (!plan || !cellData || injecting)
            return;
        const preview = previewAt(cellData, localX, localY);
        if (!preview)
            return;
        if (!root.toplevelFor(preview.address))
            return;
        const real = realRectFor(cellData, preview.address);
        if (!real)
            return;

        const u = Math.max(0, Math.min(0.999, (localX - preview.x) / Math.max(1, preview.width)));
        const v = Math.max(0, Math.min(0.999, (localY - preview.y) / Math.max(1, preview.height)));
        const targetX = Math.round(real.x + u * real.width);
        const targetY = Math.round(real.y + v * real.height);
        const sourceX = Math.round(cellScreenX + localX);
        const sourceY = Math.round(cellScreenY + localY);

        setInjectClick(button);
        if (useWindowMoveInjection) {
            beginMoveInjection(preview, real, sourceX, sourceY, targetX, targetY);
            return;
        }

        const coversTarget = hoverAddr === preview.address && passRadius > 0 && Math.abs(passX - targetX) <= passRadius && Math.abs(passY - targetY) <= passRadius;
        const armed = coversTarget && maskReady;
        injectAddr = preview.address;
        setInjectClick(button);
        injectDx = targetX - sourceX;
        injectDy = targetY - sourceY;
        passX = targetX;
        passY = targetY;
        passRadius = 6;
        hoverAddr = preview.address;
        if (!coversTarget) {
            maskReady = false;
            armTimer.restart();
        }
        injecting = true;

        // Release the keyboard grab and raise the app; the forwarded click
        // focuses it natively without warping the cursor to its center.
        keyboardToApp = true;
        LayoutState.raiseOverviewApp(Hypr.activeWsId, preview.address);
        // If the cutout is already applied, only a frame is needed. Otherwise
        // wait for the input region/raise to reach the compositor.
        injectTimer.interval = armed ? 20 : 55;
        injectTimer.restart();
    }

    function clearInjection(): void {
        hoverAddr = "";
        injectAddr = "";
        maskReady = false;
        passRadius = 0;
        injectTimer.stop();
        armTimer.stop();
        moveTimer.stop();
        maskTimer.stop();
        if (useWindowMoveInjection) {
            // If the click process is already running, let onExited finish the
            // click and restore the app. Otherwise undo the parked position now.
            if (moveActive && !injectProc.running)
                restoreMovedApp();
            if (!injectProc.running && !cleanupTimer.running) {
                previewsFrozen = false;
                injecting = false;
            }
            return;
        }
        injecting = false;
        // Do not kill an in-flight warp: it only takes a few milliseconds and
        // stopping it halfway would leave the cursor warped into the app.
    }

    function cursorVisibilityCommand(visible: bool): string {
        if (Hypr.usingLua)
            return "hyprctl eval 'hl.config({ cursor = { invisible = " + visible + " } })' >/dev/null 2>&1";
        return "hyprctl keyword cursor:invisible " + visible + " >/dev/null 2>&1";
    }

    function raiseCommand(): string {
        if (!injectAddr)
            return "";
        if (Hypr.usingLua)
            return "hyprctl dispatch 'hl.dsp.window.alter_zorder({ window = \"address:" + injectAddr + "\", mode = \"top\" })' >/dev/null 2>&1";
        return "hyprctl dispatch 'alterzorder top,address:" + injectAddr + "' >/dev/null 2>&1";
    }

    function injectionCommand(): string {
        // Prefer wlrctl from PATH, then the per-user install location.
        const resolve = 'W="$(command -v wlrctl 2>/dev/null || echo "$HOME/.local/bin/wlrctl")"; ';
        // Move-window path: the app is already parked under the stationary
        // pointer and the cutout is already open, so only the click is needed.
        if (useWindowMoveInjection) {
            const raise = raiseCommand();
            const raiseStep = raise ? raise + '; sleep 0.005; ' : '';
            // A stationary cursor does not refresh pointer coordinates when the
            // window moves underneath it. Nudge one pixel and back so the app
            // receives the new local coordinates, then click. The net cursor
            // movement is zero and is not perceptible.
            const nudge = '"$W" pointer move 1 0; "$W" pointer move -1 0; sleep 0.01; ';
            // Give the compositor a frame to deliver the press/release before
            // the cleanup timer restores the app position.
            return raiseStep + resolve + nudge + injectExtra + '; sleep 0.02';
        }
        // The pointer is still at the preview cell (nothing focuses or warps it
        // before this runs), so a fixed offset is exact and avoids extra probes.
        const forward = '"$W" pointer move ' + injectDx + ' ' + injectDy + '; ';
        const action = injectExtra + '; ';
        const back = '"$W" pointer move ' + (-injectDx) + ' ' + (-injectDy);
        // Raise the clicked app in the same serialized command, right before
        // the warp. Waiting on hover alone is racy: a fast hover+click could
        // reach the compositor before the raise and hit whichever app was on
        // top, which looked like the click snapping to a random window.
        const raise = raiseCommand();
        const raiseStep = raise ? raise + '; sleep 0.005; ' : '';
        // Hide the hardware cursor for the few milliseconds it spends at the
        // mapped app coordinate, then always restore it (even on error).
        // With the Lua config the runtime keyword is rejected, so set the
        // config through hl.config instead. This is disabled by default because
        // repeated hl.config writes are unsafe on this host.
        const hide = hideCursorDuringInjection ? cursorVisibilityCommand(true) + '; ' : '';
        const show = hideCursorDuringInjection ? cursorVisibilityCommand(false) : '';
        const trap = hideCursorDuringInjection ? 'trap "' + show + '" EXIT; ' : '';
        return trap + raiseStep + hide + resolve + forward + 'sleep 0.005; ' + action + 'sleep 0.005; ' + back;
    }

    function activeCellIndex(): int {
        if (!plan)
            return 0;
        const addr = LayoutState.activeAddr;
        for (let i = 0; i < plan.cells.length; i++) {
            if (plan.cells[i].addresses.indexOf(addr) !== -1)
                return i;
        }
        return 0;
    }

    function toplevelFor(address: string): var {
        const list = Hypr.toplevels.values;
        for (let i = 0; i < list.length; i++) {
            const t = list[i];
            if (t.lastIpcObject && t.lastIpcObject.address === address && t.workspace && t.workspace.id === Hypr.activeWsId)
                return t;
        }
        return null;
    }

    function cellTitle(cell: var): string {
        if (!cell || !cell.addresses || cell.addresses.length === 0)
            return "";
        const t = toplevelFor(cell.addresses[0]);
        if (!t || !t.lastIpcObject)
            return "";
        return t.lastIpcObject.title || t.lastIpcObject.class || "";
    }

    function moveSelection(dx: int, dy: int): void {
        if (!plan || plan.cells.length === 0)
            return;
        const cur = plan.cells[selectedIndex];
        if (!cur)
            return;
        const targetCol = Math.max(0, Math.min(plan.cols - 1, cur.col + dx));
        const targetRow = Math.max(0, Math.min(plan.rows - 1, cur.row + dy));
        for (let i = 0; i < plan.cells.length; i++) {
            if (plan.cells[i].col === targetCol && plan.cells[i].row === targetRow) {
                selectedIndex = i;
                return;
            }
        }
    }

    function activateCell(index: int): void {
        if (!plan || index < 0 || index >= plan.cells.length)
            return;
        const cell = plan.cells[index];
        if (!cell.addresses || cell.addresses.length === 0)
            return;
        const addr = cell.addresses.indexOf(LayoutState.activeAddr) !== -1 ? LayoutState.activeAddr : cell.addresses[0];
        LayoutState.focusOverviewWindow(Hypr.activeWsId, addr);
    }

    onPlanChanged: {
        if (root.injectAddr && !root.toplevelFor(root.injectAddr))
            root.clearInjection();
        if (root.keyboardToApp && LayoutState.overviewFocusAddr && !root.toplevelFor(LayoutState.overviewFocusAddr))
            root.keyboardToApp = false;

        if (!plan || plan.cells.length === 0) {
            LayoutState.overviewSelectedAddr = "";
            return;
        }

        // Keep the keyboard selection on the same app across a reflow (for
        // example after Super+C closed another window). Only fall back to the
        // active cell when the previously selected app is no longer visible.
        let idx = -1;
        const keep = LayoutState.overviewSelectedAddr;
        if (keep) {
            for (let i = 0; i < plan.cells.length; i++) {
                if (plan.cells[i].addresses.indexOf(keep) !== -1) {
                    idx = i;
                    break;
                }
            }
        }
        if (idx === -1)
            idx = root.activeCellIndex();
        if (idx >= 0 && idx < plan.cells.length)
            root.selectedIndex = idx;
        root.syncSelectedAddr();
    }

    onSelectedIndexChanged: root.syncSelectedAddr()

    Timer {
        id: armTimer

        // Hover updates the cutout coordinates immediately, but the mask is
        // only safe to click through once the compositor has applied it.
        interval: 20
        repeat: false
        onTriggered: root.maskReady = true
    }

    Timer {
        id: injectTimer

        // Just enough time for the input-region cutout and the raise to apply.
        interval: 45
        repeat: false
        onTriggered: root.startClick()
    }

    Timer {
        id: moveTimer

        // Let the compositor apply the app move while the overview mask is
        // still fully opaque. Only then is it safe to open the cutout.
        interval: 20
        repeat: false
        onTriggered: {
            if (!root.moveActive || !root.injecting)
                return;
            root.passX = root.clickX;
            root.passY = root.clickY;
            root.passRadius = 6;
            root.maskReady = false;
            maskTimer.restart();
        }
    }

    Timer {
        id: maskTimer

        // Wait for the layer input region to commit before injecting the click.
        interval: 20
        repeat: false
        onTriggered: {
            if (!root.moveActive || !root.injecting)
                return;
            root.maskReady = true;
            root.startClick();
        }
    }

    Timer {
        id: cleanupTimer

        // The click command sleeps briefly after sending the button events so
        // the compositor can deliver them before the app is moved back.
        interval: 16
        repeat: false
        onTriggered: {
            root.restoreMovedApp();
            root.previewsFrozen = false;
            root.injecting = false;
        }
    }

    Process {
        id: injectProc

        onExited: (exitCode, exitStatus) => {
            if (root.useWindowMoveInjection) {
                // Close the cutout immediately, then restore the app after a
                // frame. onExited runs for failures too, so a missing wlrctl or
                // a segfault cannot leave the app parked off-screen.
                root.passRadius = 0;
                root.maskReady = false;
                if (root.moveActive)
                    cleanupTimer.restart();
                else {
                    root.previewsFrozen = false;
                    root.injecting = false;
                }
            } else {
                root.injecting = false;
                // Keep the cutout armed at the last target so repeated clicks in
                // the same spot stay on the fast path. It is cleared on pointer
                // exit or when the overview deactivates.
                if (root.overviewActive && root.passRadius > 0)
                    root.maskReady = true;
            }
            if (exitCode !== 0 && root.overviewActive && !root.warnedMissingWlrctl) {
                root.warnedMissingWlrctl = true;
                Toaster.toast("Overview Interaction", "Click-through needs wlrctl. Install it or place it in ~/.local/bin.", "error");
            }
        }
    }

    // One persistent surface per screen. Keeping every surface mapped from
    // startup preserves the Top-layer stacking order: the shell "drawers"
    // surface (bar + side panels) is created after this one, so it stays on
    // top of the overview.
    Variants {
        model: Screens.screens

        StyledWindow {
            id: win

            required property ShellScreen modelData

            readonly property bool onFocusedScreen: !!Hypr.focusedMonitor && Hypr.focusedMonitor.name === modelData.name
            readonly property bool active: root.overviewActive && onFocusedScreen && root.plan !== null && root.plan.cells.length > 0

            screen: modelData
            name: "layout-overview"
            WlrLayershell.exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.keyboardFocus: active ? (root.keyboardToApp ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive) : WlrKeyboardFocus.None

            anchors.top: true
            anchors.bottom: true
            anchors.left: true
            anchors.right: true
            color: "transparent"

            // Only the active overview accepts pointer input. When closed the
            // mask is empty, so the persistent surface is completely inert.
            // While interacting, a small cutout at the mapped app coordinate
            // lets the synthetic click reach the real window underneath.
            mask: Region {
                id: inputMask

                x: 0
                y: 0
                width: win.active ? win.width : 0
                height: win.active ? win.height : 0

                Region {
                    id: inputCutout

                    x: root.passRadius > 0 ? root.passX - root.passRadius : 0
                    y: root.passRadius > 0 ? root.passY - root.passRadius : 0
                    width: root.passRadius > 0 ? root.passRadius * 2 : 0
                    height: root.passRadius > 0 ? root.passRadius * 2 : 0
                    intersection: Intersection.Subtract
                }
            }

            onActiveChanged: {
                root.clearInjection();
                root.keyboardToApp = false;
                if (active) {
                    root.selectedIndex = root.activeCellIndex();
                    root.syncSelectedAddr();
                    Qt.callLater(keys.forceActiveFocus);
                }
                // Quickshell does not always push a Region update when only the
                // root geometry changes (e.g. the window was created closed and
                // then the overview opens). Force the new input mask out.
                Qt.callLater(() => inputMask.changed());
            }

            Connections {
                target: root

                function onPassRadiusChanged() {
                    inputCutout.changed();
                    inputMask.changed();
                }

                function onPassXChanged() {
                    inputCutout.changed();
                }

                function onPassYChanged() {
                    inputCutout.changed();
                }
            }

            Item {
                id: content

                anchors.fill: parent
                visible: win.active

                Item {
                    id: keys

                    anchors.fill: parent
                    focus: true

                    Keys.onEscapePressed: LayoutState.closeOverview(Hypr.activeWsId)
                    Keys.onReturnPressed: root.activateCell(root.selectedIndex)
                    Keys.onEnterPressed: root.activateCell(root.selectedIndex)
                    Keys.onSpacePressed: root.activateCell(root.selectedIndex)
                    Keys.onLeftPressed: root.moveSelection(-1, 0)
                    Keys.onRightPressed: root.moveSelection(1, 0)
                    Keys.onUpPressed: root.moveSelection(0, -1)
                    Keys.onDownPressed: root.moveSelection(0, 1)

                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_H) {
                            root.moveSelection(-1, 0);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_L) {
                            root.moveSelection(1, 0);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_K) {
                            root.moveSelection(0, -1);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_J) {
                            root.moveSelection(0, 1);
                            event.accepted = true;
                        }
                    }
                }

                // Wallpaper backdrop. Drawing the actual wallpaper (instead of
                // relying on the desktop behind the overlay) keeps the stacked
                // full-size apps hidden and makes empty overview slots show the
                // real wallpaper rather than whatever window is underneath.
                Item {
                    id: wallpaperBackdrop

                    anchors.fill: parent

                    Rectangle {
                        anchors.fill: parent
                        color: "#0b0d10"
                    }

                    CachingImage {
                        anchors.fill: parent
                        path: Wallpapers.current
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: LayoutState.closeOverview(Hypr.activeWsId)
                    }
                }

                // Empty 2x2 slots: transparent so the wallpaper shows through.
                Repeater {
                    model: win.active && root.plan ? root.plan.cols * root.plan.rows : 0

                    delegate: Item {
                        id: emptySlot

                        required property int index

                        readonly property var planRef: root.plan
                        readonly property int planCols: planRef ? planRef.cols : 2
                        readonly property int col: index % planCols
                        readonly property int row: Math.floor(index / planCols)
                        readonly property bool occupied: root.cellAt(col, row) !== null

                        x: planRef ? planRef.baseX + col * planRef.cellW : 0
                        y: planRef ? planRef.baseY + row * planRef.cellH : 0
                        width: planRef ? planRef.cellW : 0
                        height: planRef ? planRef.cellH : 0
                        visible: !occupied

                        // Absorb pointer events on empty slots so clicking an
                        // empty cell does not close the overview or hit a
                        // background window.
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.AllButtons

                            onEntered: {
                                if (!root.injecting) {
                                    root.hoverAddr = "";
                                    root.maskReady = false;
                                    root.passRadius = 0;
                                }
                            }
                            onClicked: mouse => mouse.accepted = true
                            onWheel: wheel => wheel.accepted = true
                        }
                    }
                }

                Repeater {
                    model: win.active && root.plan ? root.plan.cells : []

                    delegate: StyledClippingRect {
                        id: cell

                        required property var modelData
                        required property int index

                        readonly property var planRef: root.plan
                        readonly property int col: modelData.col
                        readonly property int row: modelData.row
                        readonly property bool selected: index === root.selectedIndex
                        readonly property bool isFloatPlace: modelData.addresses.length > 1

                        x: planRef ? planRef.baseX + col * planRef.cellW : 0
                        y: planRef ? planRef.baseY + row * planRef.cellH : 0
                        width: planRef ? planRef.cellW : 0
                        height: planRef ? planRef.cellH : 0
                        radius: 0
                        color: "#1b1d20"

                        // Live previews, scaled from the full-size app capture.
                        Repeater {
                            model: cell.modelData.windows

                            delegate: Item {
                                id: preview

                                required property var modelData

                                x: modelData.x
                                y: modelData.y
                                width: modelData.width
                                height: modelData.height
                                clip: true

                                ScreencopyView {
                                    anchors.fill: parent
                                    captureSource: root.toplevelFor(preview.modelData.address)?.wayland ?? null // qmllint disable unresolved-type
                                    live: !root.previewsFrozen
                                    constraintSize.width: preview.width
                                    constraintSize.height: preview.height
                                }
                            }
                        }

                        // Grid/selection border above previews.
                        Rectangle {
                            anchors.fill: parent
                            radius: 0
                            color: "transparent"
                            border.width: cell.selected ? 2 : 1
                            border.color: "#ffffff"
                            z: 10

                            Behavior on border.width {
                                NumberAnimation {
                                    duration: 120
                                }
                            }
                        }



                        // Float Place badge makes a multi-window cell obvious.
                        Rectangle {
                            visible: cell.isFloatPlace
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.margins: 10
                            height: 20
                            width: floatLabel.implicitWidth + 14
                            radius: 0
                            color: "#cc0b0d0f"
                            border.width: 1
                            border.color: "#ffffff"

                            StyledText {
                                id: floatLabel

                                anchors.centerIn: parent
                                text: "FLOAT PLACE"
                                font.pixelSize: 9
                                font.weight: Font.Bold
                                color: "#ffffff"
                            }
                        }

                        MouseArea {
                            id: mouse

                            anchors.fill: parent
                            z: 100
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                            cursorShape: Qt.PointingHandCursor

                            onEntered: {
                                root.selectedIndex = cell.index;
                                root.armCell(cell.modelData, cell.x, cell.y, mouse.mouseX, mouse.mouseY);
                            }
                            onPositionChanged: point => root.armCell(cell.modelData, cell.x, cell.y, point.x, point.y)
                            onExited: {
                                if (!root.injecting) {
                                    root.hoverAddr = "";
                                    root.maskReady = false;
                                    root.passRadius = 0;
                                }
                            }
                            onWheel: wheel => {
                                root.selectedIndex = cell.index;
                                root.interactScroll(cell.modelData, cell.x, cell.y, wheel.x, wheel.y, wheel.angleDelta.x, wheel.angleDelta.y);
                                wheel.accepted = true;
                            }
                            onClicked: ev => {
                                root.selectedIndex = cell.index;
                                const preview = root.previewAt(cell.modelData, ev.x, ev.y);
                                if ((ev.modifiers & Qt.ShiftModifier) && preview) {
                                    root.clearInjection();
                                    // Shift+click opens the app at 100% and leaves
                                    // the overview, instead of forwarding the click.
                                    LayoutState.focusOverviewWindow(Hypr.activeWsId, preview.address, "full");
                                    return;
                                }
                                const button = ev.button === Qt.RightButton ? "right" : (ev.button === Qt.MiddleButton ? "middle" : "left");
                                root.interactCell(cell.modelData, cell.x, cell.y, ev.x, ev.y, button);
                            }
                        }
                    }
                }
            }
        }
    }
}
