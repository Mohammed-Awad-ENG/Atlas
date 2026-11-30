pragma ComponentBehavior: Bound

// ============================================================================
// Original Author & Creator: Mohammed Awad (https://github.com/Mohammed-Awad-ENG)
// Free to use, fork, and adapt with author attribution.
// ============================================================================

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import Caelestia.Config
import qs.components
import qs.components.containers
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
        return Spatial.overviewPlan(LayoutState.activeCoords, LayoutState.activeAddr, Hypr.focusedMonitor, LayoutState.gaps);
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
    property int passX: 0
    property int passY: 0
    property int passRadius: 0

    readonly property string injectExtra: injectButton === "right" ? '"$W" pointer click right' : (injectButton === "middle" ? '"$W" pointer click middle' : '"$W" pointer click left')
    property string injectButton: "left"
    property bool warnedMissingWlrctl: false

    function realRectFor(cellData: var, address: string): var {
        if (!plan || !cellData)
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
     * Pre-arm the click-through cutout while the pointer is over a cell.
     *
     * Doing this on hover means the input region and z-order are already ready
     * when the user presses, so the forwarded click can fire immediately.
     */
    function armCell(cellData: var, cellScreenX: real, cellScreenY: real, localX: real, localY: real): void {
        if (!plan || !cellData || injecting)
            return;
        const preview = previewAt(cellData, localX, localY);
        if (!preview)
            return;
        const real = realRectFor(cellData, preview.address);
        if (!real)
            return;
        const u = Math.max(0, Math.min(0.999, (localX - preview.x) / Math.max(1, preview.width)));
        const v = Math.max(0, Math.min(0.999, (localY - preview.y) / Math.max(1, preview.height)));
        passX = Math.round(real.x + u * real.width);
        passY = Math.round(real.y + v * real.height);
        // A 12x12 cutout tolerates a few pixels of pointer movement between the
        // last hover update and the forwarded press.
        passRadius = 6;
        if (preview.address !== hoverAddr) {
            hoverAddr = preview.address;
            LayoutState.raiseOverviewApp(Hypr.activeWsId, preview.address);
        }
    }

    /**
     * Forward a pointer event from a scaled preview cell to the real app.
     *
     * cellScreenX/Y is the cell origin in monitor coordinates, localX/Y is the
     * pointer position inside the cell. The preview rect is mapped onto the
     * full-size app rect, the app is raised, then the cursor is warped to the
     * mapped point for the click and warped back afterwards.
     */
    function interactCell(cellData: var, cellScreenX: real, cellScreenY: real, localX: real, localY: real, button: string): void {
        if (!plan || !cellData || injecting)
            return;
        const preview = previewAt(cellData, localX, localY);
        if (!preview)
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

        const armed = hoverAddr === preview.address && passRadius > 0 && Math.abs(passX - targetX) <= passRadius && Math.abs(passY - targetY) <= passRadius;
        injectButton = button || "left";
        injectDx = targetX - sourceX;
        injectDy = targetY - sourceY;
        passX = targetX;
        passY = targetY;
        passRadius = 6;
        injecting = true;

        // Release the keyboard grab and raise the app; the forwarded click
        // focuses it natively without warping the cursor to its center.
        keyboardToApp = true;
        if (!armed) {
            hoverAddr = preview.address;
            LayoutState.raiseOverviewApp(Hypr.activeWsId, preview.address);
        }
        // If hover already armed the cutout, only a frame is needed for the
        // press to reach the app. Otherwise wait for the region/raise to apply.
        injectTimer.interval = armed ? 16 : 55;
        injectTimer.restart();
    }

    function clearInjection(): void {
        injecting = false;
        hoverAddr = "";
        passRadius = 0;
        injectTimer.stop();
        // Do not kill an in-flight injection: it only takes a few milliseconds
        // and stopping it halfway would leave the cursor warped into the app.
    }

    function cursorVisibilityCommand(visible: bool): string {
        if (Hypr.usingLua)
            return "hyprctl eval 'hl.config({ cursor = { invisible = " + visible + " } })' >/dev/null 2>&1";
        return "hyprctl keyword cursor:invisible " + visible + " >/dev/null 2>&1";
    }

    function injectionCommand(): string {
        // Prefer wlrctl from PATH, then the per-user install location.
        const resolve = 'W="$(command -v wlrctl 2>/dev/null || echo "$HOME/.local/bin/wlrctl")"; ';
        // The pointer is still at the preview cell (nothing focuses or warps it
        // before this runs), so a fixed offset is exact and avoids extra probes.
        const forward = '"$W" pointer move ' + injectDx + ' ' + injectDy + '; ';
        const action = injectExtra + '; ';
        const back = '"$W" pointer move ' + (-injectDx) + ' ' + (-injectDy);
        // Hide the hardware cursor for the few milliseconds it spends at the
        // mapped app coordinate, then always restore it (even on error).
        // With the Lua config the runtime keyword is rejected, so set the
        // config through hl.config instead.
        const hide = cursorVisibilityCommand(true) + '; ';
        const show = cursorVisibilityCommand(false);
        return 'trap "' + show + '" EXIT; ' + hide + resolve + forward + 'sleep 0.005; ' + action + 'sleep 0.005; ' + back;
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
        if (plan && plan.cells.length > 0)
            selectedIndex = activeCellIndex();
    }

    Timer {
        id: injectTimer

        // Just enough time for the input-region cutout and the raise to apply.
        interval: 45
        repeat: false
        onTriggered: {
            if (!root.injecting)
                return;
            injectProc.command = ["sh", "-c", root.injectionCommand()];
            injectProc.running = true;
        }
    }

    Process {
        id: injectProc

        onExited: (exitCode, exitStatus) => {
            root.injecting = false;
            // Keep the cutout armed at the last target so repeated clicks in the
            // same spot stay on the fast path. It is cleared on pointer exit or
            // when the overview deactivates.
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
                x: 0
                y: 0
                width: win.active ? win.width : 0
                height: win.active ? win.height : 0

                Region {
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
                    Qt.callLater(keys.forceActiveFocus);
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

                // Opaque backdrop: the stacked live windows must not show through.
                Rectangle {
                    anchors.fill: parent
                    color: "#e6080a0c"

                    MouseArea {
                        anchors.fill: parent
                        onClicked: LayoutState.closeOverview(Hypr.activeWsId)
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

                        x: planRef ? planRef.baseX + col * (planRef.cellW + planRef.gap) : 0
                        y: planRef ? planRef.baseY + row * (planRef.cellH + planRef.gap) : 0
                        width: planRef ? planRef.cellW : 0
                        height: planRef ? planRef.cellH : 0
                        radius: 14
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
                                    live: true
                                    constraintSize.width: preview.width
                                    constraintSize.height: preview.height
                                }
                            }
                        }

                        // Subtle primary wash so the cell under the pointer is
                        // unmistakably the one that will receive the click.
                        Rectangle {
                            anchors.fill: parent
                            radius: cell.radius
                            color: Colours.palette.m3primary
                            opacity: mouse.containsMouse ? 0.07 : 0

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 100
                                }
                            }
                        }

                        // Border sits above the previews so the selection is visible.
                        Rectangle {
                            anchors.fill: parent
                            radius: cell.radius
                            color: "transparent"
                            border.width: cell.selected ? 3 : 1
                            border.color: cell.selected ? Colours.palette.m3primary : Colours.palette.m3outlineVariant

                            Behavior on border.width {
                                NumberAnimation {
                                    duration: 120
                                }
                            }
                        }

                        // Explicit hint because the preview is a live capture and
                        // clicks are forwarded rather than handled by the app
                        // surface directly.
                        Rectangle {
                            visible: mouse.containsMouse
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.margins: 10
                            height: 20
                            width: hintLabel.implicitWidth + 14
                            radius: 10
                            color: "#cc0b0d0f"
                            border.width: 1
                            border.color: Colours.palette.m3primary

                            StyledText {
                                id: hintLabel

                                anchors.centerIn: parent
                                text: "CLICK TO INTERACT"
                                font.pixelSize: 9
                                font.weight: Font.Bold
                                color: Colours.palette.m3primary
                            }
                        }

                        // Hover strip with the app title.
                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.margins: 10
                            height: 26
                            radius: 8
                            color: "#b30b0d0f"
                            opacity: cell.selected || mouse.containsMouse ? 1 : 0

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 120
                                }
                            }

                            StyledText {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                verticalAlignment: Text.AlignVCenter
                                text: root.cellTitle(cell.modelData)
                                font.pixelSize: 12
                                color: "#e8e8e8"
                                elide: Text.ElideRight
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
                            radius: 10
                            color: "#cc0b0d0f"
                            border.width: 1
                            border.color: Colours.palette.m3primary

                            StyledText {
                                id: floatLabel

                                anchors.centerIn: parent
                                text: "FLOAT PLACE"
                                font.pixelSize: 9
                                font.weight: Font.Bold
                                color: Colours.palette.m3primary
                            }
                        }

                        MouseArea {
                            id: mouse

                            anchors.fill: parent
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
                                    root.passRadius = 0;
                                }
                            }
                            onPressed: mouse => {
                                root.selectedIndex = cell.index;
                                const button = mouse.button === Qt.RightButton ? "right" : (mouse.button === Qt.MiddleButton ? "middle" : "left");
                                root.interactCell(cell.modelData, cell.x, cell.y, mouse.x, mouse.y, button);
                            }
                        }
                    }
                }
            }
        }
    }
}
