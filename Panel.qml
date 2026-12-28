import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Binds.js" as Binds

// One screen's cheat sheet: a layer surface pinned to the right edge that stays
// mapped and only slides its card off-screen, so revealing it never waits on a
// new surface. While it is hidden the input region is just the edge strip, so
// clicks and scrolls reach the windows underneath.
PanelWindow {
  id: window

  property var plugin: null

  // Declared before anything that reads a label, so every binding below sees it.
  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  color: "transparent"
  WlrLayershell.namespace: "jr-keycheat"
  WlrLayershell.layer: WlrLayer.Top
  // The keyboard is only taken while a search is being typed in, and handed
  // back as soon as the field loses it. `OnDemand` paired with `focusGrab`
  // lets the panel grab keyboard focus on request (even when opened via
  // SUPER + F1 with the pointer elsewhere) while letting any click outside
  // the panel clear the grab and return focus to another window.
  WlrLayershell.keyboardFocus: window.searchFocused
    ? WlrKeyboardFocus.OnDemand
    : WlrKeyboardFocus.None
  // While hidden the surface reserves nothing and the card is off-screen, so
  // tiled windows keep their full width. While pinned it reserves its own width
  // on this screen only, so the tiling layout makes room instead of being
  // covered.
  exclusionMode: ExclusionMode.Normal
  exclusiveZone: window.pinned ? window.width : 0

  anchors {
    top: true
    bottom: true
    left: window.side === "left"
    right: window.side !== "left"
  }

  implicitWidth: window.plugin ? window.plugin.panelWidth : 360
  implicitHeight: 0

  readonly property int edgeDepth: window.plugin
    ? window.plugin.panelEdgeWidth
    : Style.space(8)
  // Hyprland leaves `gaps_out + border_size` between a tiled window and the
  // screen edge. The card keeps the same inset on its outer side and on the top
  // and bottom, so its outline lines up with the windows. On the inner side it
  // is flush with the space the exclusive zone reserved, which leaves the usual
  // gap between the card and the neighbouring window.
  readonly property int frameInset: Style.gapsOut * 2
    + (window.plugin ? window.plugin.borderSize : 2)
  // The pin belongs to the screen this surface is on; `screen` is set by the
  // delegate in Service.qml and can be null for a moment while it is created.
  readonly property string screenName: window.screen ? String(window.screen.name || "") : ""
  // Which side of its screen this panel sits on. Two side-by-side monitors open
  // outwards, one on each side, and a screen with neighbours on both sides has
  // no hover strip at all — the desktop edges are the only ones that reveal, so
  // crossing between monitors does not make the panel flicker.
  readonly property var screenLayout: window.plugin && window.plugin.screenLayout
    ? window.plugin.screenLayout[window.screenName] : null
  readonly property string side: window.screenLayout ? window.screenLayout.side : "right"
  readonly property bool hoverEdge: window.screenLayout ? window.screenLayout.hover : true
  readonly property bool pinned: window.plugin ? window.plugin.isPinned(window.screenName) : false
  readonly property bool loaded: window.plugin ? window.plugin.loaded : false

  property bool hoverRevealed: false
  readonly property bool revealed: window.hoverRevealed || window.pinned

  // Search state. The query lives here so the list can filter without touching
  // the shared bindings the service parsed.
  property string query: ""
  // Flat index into the filtered rows, shared by all sections. It clamps at the
  // ends instead of wrapping, and is only -1 when there is nothing to select.
  property int cursor: 0
  // Flat index of the row that was just copied, or -1. Cleared by `copyTimer`.
  property int copiedAt: -1
  property bool searchFocused: false
  // Which listing the panel shows: the compositor's bindings, tmux's or
  // Neovim's. All three are key/description listings and render the same way.
  // Kept in one place so the pills and the keyboard shortcut cannot drift apart.
  property string tab: "omarchy"
  // Tmux earns a pill when its read produced rows. Neovim earns a pill when
  // `nvim` is on PATH, and only runs its headless dump on demand when the user
  // selects the Neovim tab.
  readonly property bool tmuxAvailable: window.plugin ? !window.plugin.tmuxFailed : true
  readonly property bool nvimAvailable: window.plugin ? window.plugin.nvimInstalled : false
  readonly property var tabs: {
    var list = [{ id: "omarchy", icon: "󰕰", label: strings.t("tab.omarchy") }]
    if (window.tmuxAvailable) list.push({ id: "tmux", icon: "", label: strings.t("tab.tmux") })
    if (window.nvimAvailable) list.push({ id: "nvim", icon: "", label: strings.t("tab.nvim") })
    return list
  }
  // Number of times the focus nudge below has fired, so a panel that cannot
  // get the keyboard gives up instead of retrying forever.
  property int focusAttempts: 0
  readonly property var activeSections: {
    if (!window.plugin) return []
    if (window.tab === "tmux") return window.plugin.tmuxSections
    if (window.tab === "nvim") return window.plugin.nvimSections
    return window.plugin.sections
  }
  readonly property bool activeLoaded: window.plugin
    ? (window.tab === "tmux" ? window.plugin.tmuxLoaded
      : window.tab === "nvim" ? window.plugin.nvimLoaded
      : window.plugin.loaded)
    : false
  // What the empty state says: the listing's own failure message once its read
  // finished, or that it is still being read.
  readonly property string emptyMessage: {
    if (!window.plugin) return ""
    var failed = window.tab === "tmux" ? window.plugin.tmuxFailed
      : window.tab === "nvim" ? window.plugin.nvimFailed
      : window.plugin.failed
    if (!failed) return strings.t("panel.loading")
    if (window.tab === "tmux") return strings.t("panel.tmuxMissing")
    if (window.tab === "nvim") return strings.t("panel.nvimMissing")
    return strings.t("panel.empty")
  }
  // The ids the user marked in this listing, and the rows they mark. The marked
  // rows also stay in their own group below: a favourite is a shortcut, not a
  // move.
  readonly property var favouriteIds: window.plugin && window.plugin.favourites
    ? (window.plugin.favourites[window.tab] || []) : []
  readonly property var favouriteMarks: Binds.favouriteSet(window.activeSections, window.favouriteIds)
  readonly property var listSections: Binds.rank(window.activeSections, window.query)
  readonly property var favouriteRows:
    Binds.favouriteItems(window.activeSections, window.favouriteIds, window.query)
  // The favourites come first, in the listing's order whatever the query is.
  readonly property var visibleSections: window.favouriteRows.length > 0
    ? [{ mods: "", favourites: true, items: window.favouriteRows }].concat(window.listSections)
    : window.listSections
  // `matchCount` is what the query found in the listing and feeds the "x of y"
  // label; `rowCount` is every row on screen, favourites included, and bounds
  // the cursor.
  readonly property int matchCount: Binds.count(window.listSections)
  readonly property int rowCount: Binds.count(window.visibleSections)
  readonly property int totalCount: Binds.count(window.activeSections)
  // Where each section's rows start in the flat cursor index, so a row delegate
  // knows whether it is the selected one.
  readonly property var rowStart: {
    var starts = []
    var total = 0
    for (var s = 0; s < window.visibleSections.length; s++) {
      starts.push(total)
      total += window.visibleSections[s].items.length
    }
    return starts
  }
  // Combos bound to more than one description. Computed over the whole tab, not
  // the filtered view, so a badge does not disappear while a query is typed.
  readonly property var conflicts: Binds.conflicts(window.activeSections)
  // One row plus the gap between rows, so PageUp/PageDown moves a screenful.
  readonly property int rowStep: Math.round(Style.fontPx(0.92) * 1.4)
    + Style.spacing.xs * 2 + Style.space(4) + Style.spacing.xxs

  onTabChanged: {
    window.resetCursor()
    if (window.tab === "nvim" && window.plugin) window.plugin.ensureNvimLoaded()
  }
  // A listing that disappears while the panel is open must not leave it on a tab
  // that no longer exists.
  onTabsChanged: {
    var ids = window.tabs.map(function(tab) { return tab.id })
    if (ids.indexOf(window.tab) === -1) window.tab = "omarchy"
  }

  // Tell the service which panel holds the keyboard, so a SUPER + arrow only
  // takes the detour below when there is a search to let go of.
  onSearchFocusedChanged: {
    if (!window.plugin) return
    if (window.searchFocused) window.plugin.searchingScreen = window.screenName
    else if (window.plugin.searchingScreen === window.screenName)
      window.plugin.searchingScreen = ""
  }

  // A monitor unplugged mid-search takes its panel with it without the change
  // above firing, which would leave `leave` dispatching a second focus move on
  // every SUPER + arrow. `screen` may already be gone here, so this checks the
  // panel's own state rather than its name.
  Component.onDestruction: {
    if (window.plugin && window.searchFocused) window.plugin.searchingScreen = ""
  }

  // Clicking anywhere in the field starts a search; the surface only becomes
  // keyboard-interactive from this point on.
  function startSearch() {
    window.focusAttempts = 0
    window.searchFocused = true
    searchInput.forceActiveFocus()
  }

  // Give the keyboard back without forgetting what was typed: the panel can
  // hide and be re-revealed with the same filter still applied.
  function releaseSearchFocus() {
    searchInput.focus = false
    window.searchFocused = false
  }

  // Flat index -> row item. The rows live in per-section Repeaters, so the one
  // that owns the index is found by walking the section lengths; there is no
  // second model of the geometry to keep in sync.
  function rowAt(index) {
    if (index < 0) return null
    var remaining = index
    for (var s = 0; s < sectionRepeater.count; s++) {
      var section = sectionRepeater.itemAt(s)
      if (!section || !section.rowItems) continue
      var count = section.modelData.items.length
      if (remaining < count) return section.rowItems.itemAt(remaining)
      remaining -= count
    }
    return null
  }

  // Keep the selected row inside the viewport. Only scrolls when it is out of
  // view, so moving one row does not recentre the list under the pointer.
  function scrollCursorIntoView() {
    var row = window.rowAt(window.cursor)
    if (!row) return
    var y = row.mapToItem(bindColumn, 0, 0).y
    var maxY = Math.max(0, list.contentHeight - list.height)
    if (y < list.contentY) list.contentY = Math.max(0, y)
    else if (y + row.height > list.contentY + list.height)
      list.contentY = Math.min(maxY, y + row.height - list.height)
  }

  // Move the cursor by `delta` rows. `Binds.moveCursor` clamps, so the ends of
  // the list do not wrap.
  function moveCursor(delta) {
    if (window.rowCount === 0) return
    window.cursor = Binds.moveCursor(window.cursor, delta, window.rowCount)
    window.scrollCursorIntoView()
  }

  // Put the selected binding on the clipboard. The combo alone is what gets
  // pasted back into a config or a terminal, so the description stays behind;
  // Neovim rows carry their own raw keys beside the label the panel shows.
  function copyCursor() {
    if (!window.plugin || window.rowCount === 0) return
    var row = window.rowAt(window.cursor)
    if (!row || !row.bind) return
    window.plugin.copy(row.bind.copy ? String(row.bind.copy) : Binds.combo(row.bind))
    window.copiedAt = window.cursor
    copyTimer.restart()
  }

  // Clicking a row moves the cursor to it and copies its binding immediately.
  function activateRow(flatIndex) {
    if (flatIndex < 0 || flatIndex >= window.rowCount) return
    window.cursor = flatIndex
    window.copyCursor()
  }

  // Mark or unmark a row. The service writes the file; the panel keeps the
  // cursor on the same binding, since a favourite appearing or leaving the top
  // section shifts every row below it.
  function toggleFavourite(bind) {
    if (!window.plugin || !bind) return
    var before = window.favouriteRows.length
    window.plugin.toggleFavourite(window.tab, bind)
    var shift = window.favouriteRows.length - before
    // A cursor inside the favourites section stays on its line; one below it
    // moves with the rows.
    if (window.cursor >= before) window.cursor = Math.max(0, window.cursor + shift)
    window.cursor = Math.min(window.cursor, Math.max(0, window.rowCount - 1))
    window.copiedAt = -1
  }

  function toggleFavouriteAtCursor() {
    var row = window.rowAt(window.cursor)
    if (row && row.bind) window.toggleFavourite(row.bind)
  }

  // A new query or tab starts the cursor at the top again, and forgets any
  // "Copied" label left over from the previous listing.
  function resetCursor() {
    list.contentY = 0
    window.cursor = 0
    window.copiedAt = -1
  }

  // Tab and Shift + Tab cycle the listings without leaving the field, so
  // typing a query and switching source never needs the pointer.
  function switchTab(step) {
    var ids = window.tabs.map(function(tab) { return tab.id })
    var index = ids.indexOf(window.tab)
    if (index === -1) index = 0
    window.tab = ids[(index + step + ids.length) % ids.length]
  }

  // Every description that shares a row's combo. Empty for a conflict-free row.
  function conflictDescriptions(bind) {
    if (!bind) return []
    return window.conflicts[Binds.combo(bind)] || []
  }

  // The tooltip: the count, then every description that shares the combo. Kept
  // in one string so each row needs no translations object of its own.
  function conflictHint(bind) {
    var descriptions = window.conflictDescriptions(bind)
    if (descriptions.length < 2) return ""
    return strings.t("row.conflict").arg(descriptions.length) + "\n"
      + descriptions.join(" · ")
  }

  onQueryChanged: window.resetCursor()
  onMatchCountChanged: {
    // A shorter listing (a narrower query, a reload) must not leave the cursor
    // past the last row.
    var last = Math.max(0, window.rowCount - 1)
    if (window.cursor > last) window.cursor = last
    if (window.copiedAt >= window.rowCount) window.copiedAt = -1
  }
  onRevealedChanged: if (!window.revealed) window.releaseSearchFocus()

  // A keybind asks the panel on the focused screen to open with the field
  // ready, so the whole sheet is reachable without the pointer.
  Connections {
    target: window.plugin

    function onSearchRequestChanged() {
      if (!window.plugin || window.plugin.searchScreen !== window.screenName) return
      // The same keybind closes the search: an unpinned panel slides away, a
      // pinned one only gives the keyboard back and stays where it was pinned.
      // Unpinning is the pin keybind's job, or the Hide button's.
      if (window.searchFocused) {
        window.hoverRevealed = false
        window.releaseSearchFocus()
        return
      }
      window.hoverRevealed = true
      if (window.plugin) window.plugin.ensureLoaded(window.tab)
      window.startSearch()
    }

    // Another window took the focus: stop holding the keyboard, and let an
    // unpinned panel slide away if the pointer is not keeping it open. A pinned
    // one stays, which is what pinning is for.
    function onBlurRequestChanged() {
      if (!window.searchFocused) return
      window.releaseSearchFocus()
      hideTimer.restart()
    }

    // A SUPER + arrow bind asks the searching panel to let the compositor move
    // focus. `Exclusive` is what blocks the move, so the keyboard goes back
    // first; the service dispatches the focus change right after.
    function onLeaveRequestChanged() {
      if (!window.searchFocused) return
      window.releaseSearchFocus()
      if (!window.pinned) window.hoverRevealed = false
    }
  }

  // Keep keyboard focus on this panel while searching even when the pointer is
  // over another window (e.g. opened via SUPER + F1), and drop it immediately
  // when the user clicks anywhere outside the panel.
  HyprlandFocusGrab {
    id: focusGrab
    active: window.searchFocused
    windows: [window]
    onCleared: {
      if (!window.searchFocused) return
      window.releaseSearchFocus()
      if (!bodyHover.hovered && !edgeHover.hovered && !window.pinned)
        window.hoverRevealed = false
    }
  }

  mask: Region {
    item: window.revealed ? body : null
    Region { item: window.hoverEdge ? edgeTrigger : null }
  }

  // The strip that brings the panel back. It is the whole input region while
  // the panel is hidden, so everything else falls through to the windows below.
  // Only the outside edges of the desktop get one: a screen sandwiched between
  // two others must not grab the pointer as it crosses.
  Item {
    id: edgeTrigger
    visible: window.hoverEdge
    x: window.side === "left" ? 0 : window.width - width
    y: 0
    width: window.edgeDepth
    height: window.height

    HoverHandler {
      id: edgeHover
      onHoveredChanged: {
        if (hovered) {
          window.hoverRevealed = true
          if (window.plugin) window.plugin.ensureLoaded(window.tab)
        } else {
          hideTimer.restart()
        }
      }
    }
  }

  // A refined accent handle at the edge, so the panel is discoverable while hidden.
  Rectangle {
    id: edgeTab
    anchors.left: window.side === "left" ? parent.left : undefined
    anchors.right: window.side === "left" ? undefined : parent.right
    anchors.verticalCenter: parent.verticalCenter
    visible: window.hoverEdge
    width: Style.space(4)
    height: Math.round(window.height * 0.16)
    radius: width / 2
    color: Commons.Color.accent
    opacity: window.revealed ? 0 : 0.62

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
    }
  }

  Item {
    id: body
    width: window.width
    height: window.height
    x: window.revealed ? 0 : (window.side === "left" ? -window.width : window.width)

    Behavior on x {
      NumberAnimation {
        duration: window.revealed ? Style.duration(180) : Style.duration(120)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    HoverHandler {
      id: bodyHover
      onHoveredChanged: if (!hovered) hideTimer.restart()
    }

    Rectangle {
      id: card
      readonly property color surfaceBg: Util.alpha(
        Commons.Color.background,
        window.plugin ? window.plugin.panelOpacity : 0.94
      )

      anchors.fill: parent
      anchors.leftMargin: window.side === "left" ? window.frameInset : 0
      anchors.topMargin: window.frameInset
      anchors.rightMargin: window.side === "left" ? 0 : window.frameInset
      anchors.bottomMargin: window.frameInset
      radius: Style.cornerRadius
      color: card.surfaceBg
      border.width: Style.normalBorderWidth
      border.color: Commons.Color.popups.border
      clip: true

      // Soft ambient header wash that grounds the top chrome in the theme accent.
      Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: card.border.width
        height: Style.space(120)
        radius: Math.max(0, card.radius - card.border.width)
        gradient: Gradient {
          GradientStop { position: 0.0; color: Util.alpha(Commons.Color.accent, 0.09) }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }

      // Crisp accent sheen along the top inner edge, fading smoothly at the corners.
      Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: card.radius
        anchors.rightMargin: card.radius
        height: Style.space(2)
        gradient: Gradient {
          orientation: Gradient.Horizontal
          GradientStop { position: 0.0; color: "transparent" }
          GradientStop { position: 0.25; color: Util.alpha(Commons.Color.accent, 0.55) }
          GradientStop { position: 0.75; color: Util.alpha(Commons.Color.accent, 0.55) }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }

      // Header: keyboard emblem + title on the left, Pin & Close controls on the right.
      Item {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Style.spacing.xxl
        anchors.topMargin: Style.spacing.xxl + Style.space(2)
        anchors.bottomMargin: 0
        height: Style.spacing.controlHeight

        Row {
          id: titleGroup
          anchors.left: parent.left
          anchors.right: headerActions.left
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.md

          Rectangle {
            id: emblem
            width: Style.spacing.controlHeight
            height: Style.spacing.controlHeight
            radius: Math.max(Style.space(5), Style.cornerRadius)
            color: Util.alpha(Commons.Color.accent, 0.14)
            border.width: Style.spacing.hairline
            border.color: Util.alpha(Commons.Color.accent, 0.34)
            anchors.verticalCenter: parent.verticalCenter

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: "󰌌"
              color: Commons.Color.accent
              font.family: Style.fontFamily
              font.pixelSize: Style.font.icon
            }
          }

          Text {
            id: title
            width: Math.max(0, titleGroup.width - emblem.width - titleGroup.spacing)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("panel.title")
            color: Commons.Color.foreground
            font.family: Style.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
          }
        }

        Row {
          id: headerActions
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          Rectangle {
            id: pinButton
            width: pinRow.implicitWidth + Style.spacing.md * 2
            height: Style.spacing.controlHeight
            radius: Math.max(Style.space(5), Style.cornerRadius)
            color: window.pinned
              ? Util.alpha(Commons.Color.accent, pinArea.containsMouse ? 0.24 : 0.16)
              : (pinArea.containsMouse ? Style.hoverFill : Style.normalFill)
            border.width: Style.normalBorderWidth
            border.color: window.pinned
              ? Util.alpha(Commons.Color.accent, 0.5)
              : (pinArea.containsMouse ? Style.hoverBorderColor : Style.normalBorderColor)
            Accessible.role: Accessible.Button
            Accessible.name: pinLabel.text
            Accessible.onPressAction: if (window.plugin) window.plugin.toggleFor(window.screenName)

            Behavior on color {
              ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
            }

            Row {
              id: pinRow
              anchors.centerIn: parent
              spacing: Style.spacing.xs

              Text {
                textFormat: Text.PlainText
                text: window.pinned ? "󰐄" : "󰐃"
                color: window.pinned ? Commons.Color.accent : Commons.Color.muted
                font.family: Style.fontFamily
                font.pixelSize: Style.fontPx(0.92)
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                id: pinLabel
                textFormat: Text.PlainText
                text: window.pinned ? strings.t("panel.unpin") : strings.t("panel.pin")
                color: window.pinned ? Commons.Color.accent : Commons.Color.foreground
                font.family: Style.fontFamily
                font.pixelSize: Style.fontPx(0.86)
                font.bold: window.pinned
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            MouseArea {
              id: pinArea
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: if (window.plugin) window.plugin.toggleFor(window.screenName)
            }
          }

          Rectangle {
            id: closeButton
            visible: window.pinned
            width: Style.spacing.controlHeight
            height: Style.spacing.controlHeight
            radius: Math.max(Style.space(5), Style.cornerRadius)
            color: closeArea.containsMouse ? Style.hoverFill : Style.normalFill
            border.width: Style.normalBorderWidth
            border.color: closeArea.containsMouse ? Style.hoverBorderColor : Style.normalBorderColor
            Accessible.role: Accessible.Button
            Accessible.name: strings.t("panel.close")
            Accessible.onPressAction: {
              window.hoverRevealed = false
              if (window.plugin) window.plugin.setPinnedFor(window.screenName, false)
            }

            Behavior on color {
              ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
            }

            Text {
              id: closeIcon
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: "󰅖"
              color: closeArea.containsMouse ? Commons.Color.foreground : Commons.Color.muted
              font.family: Style.fontFamily
              font.pixelSize: Style.fontPx(0.96)
            }

            MouseArea {
              id: closeArea
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                window.hoverRevealed = false
                if (window.plugin) window.plugin.setPinnedFor(window.screenName, false)
              }
            }

            PanelToolTip {
              visible: closeArea.containsMouse
              text: strings.t("panel.close")
              fontFamily: Style.font.family
            }
          }
        }
      }

      // Search input with leading lens icon, live result count pill, and clear button.
      Rectangle {
        id: searchBox
        anchors.top: header.bottom
        anchors.topMargin: Style.spacing.lg
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Style.spacing.xxl
        anchors.rightMargin: Style.spacing.xxl
        height: Math.round(Style.spacing.controlHeight * 1.14)
        radius: Math.max(Style.space(5), Style.cornerRadius)
        color: searchInput.activeFocus
          ? Util.alpha(Commons.Color.accent, 0.07)
          : Style.normalFill
        border.width: Style.normalBorderWidth
        border.color: searchInput.activeFocus ? Commons.Color.accent : Style.normalBorderColor

        Behavior on color {
          ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }
        Behavior on border.color {
          ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }

        Text {
          id: searchIcon
          anchors.left: parent.left
          anchors.leftMargin: Style.spacing.md + Style.space(2)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "󰍉"
          color: searchInput.activeFocus ? Commons.Color.accent : Commons.Color.muted
          font.family: Style.fontFamily
          font.pixelSize: Style.fontPx(1.0)
        }

        Text {
          anchors.left: searchIcon.right
          anchors.leftMargin: Style.spacing.md
          anchors.right: searchTrailing.left
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: parent.verticalCenter
          visible: searchInput.text === ""
          textFormat: Text.PlainText
          text: strings.t("panel.search")
          color: Commons.Color.muted
          font.family: Style.fontFamily
          font.pixelSize: Style.fontPx(0.92)
          elide: Text.ElideRight
        }

        TextInput {
          id: searchInput
          Accessible.role: Accessible.EditableText
          Accessible.name: strings.t("panel.search")
          anchors.left: searchIcon.right
          anchors.leftMargin: Style.spacing.md
          anchors.right: searchTrailing.left
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: parent.verticalCenter
          color: Commons.Color.foreground
          selectionColor: Commons.Color.accent
          selectedTextColor: Commons.Color.background
          font.family: Style.fontFamily
          font.pixelSize: Style.fontPx(0.92)
          clip: true
          selectByMouse: true
          // Handle navigation before the field's own key handling: a single-line
          // TextInput would otherwise swallow Home/End and Tab.
          Keys.priority: Keys.BeforeItem
          onTextChanged: window.query = text
          onActiveFocusChanged: {
            if (activeFocus) return
            window.searchFocused = false
            // A click elsewhere dropped the keyboard: let the panel go away if
            // the pointer is not keeping it open.
            if (!bodyHover.hovered && !edgeHover.hovered && !window.pinned)
              window.hoverRevealed = false
          }
          Keys.onEscapePressed: {
            if (searchInput.text !== "") searchInput.text = ""
            else if (!window.pinned) window.hoverRevealed = false
            else window.releaseSearchFocus()
          }
          Keys.onPressed: function(event) {
            switch (event.key) {
            case Qt.Key_Down:
              window.moveCursor(1)
              event.accepted = true
              break
            case Qt.Key_Up:
              window.moveCursor(-1)
              event.accepted = true
              break
            case Qt.Key_PageDown:
              window.moveCursor(Binds.pageStep(window.rowStep, list.height))
              event.accepted = true
              break
            case Qt.Key_PageUp:
              window.moveCursor(-Binds.pageStep(window.rowStep, list.height))
              event.accepted = true
              break
            case Qt.Key_Home:
              window.cursor = 0
              window.scrollCursorIntoView()
              event.accepted = true
              break
            case Qt.Key_End:
              window.cursor = Math.max(0, window.rowCount - 1)
              window.scrollCursorIntoView()
              event.accepted = true
              break
            case Qt.Key_Return:
            case Qt.Key_Enter:
              window.copyCursor()
              event.accepted = true
              break
            case Qt.Key_D:
              // Ctrl + D, like a browser's bookmark key; a bare D is typing.
              if (!(event.modifiers & Qt.ControlModifier)) break
              window.toggleFavouriteAtCursor()
              event.accepted = true
              break
            case Qt.Key_Tab:
              window.switchTab(1)
              event.accepted = true
              break
            case Qt.Key_Backtab:
              window.switchTab(-1)
              event.accepted = true
              break
            }
          }
        }

        // Above the input, so a click anywhere in the box (the text line
        // included) asks for the keyboard first. The press is then passed on, so
        // the input still places the cursor and selects with the mouse. Below
        // the trailing controls, which keep their own clicks.
        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.IBeamCursor
          onPressed: function(mouse) {
            window.startSearch()
            mouse.accepted = false
          }
        }

        Row {
          id: searchTrailing
          anchors.right: parent.right
          anchors.rightMargin: Style.spacing.sm + Style.space(1)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          // Compact result counter badge inside the search field.
          Rectangle {
            id: countBadge
            visible: window.activeLoaded && window.totalCount > 0
            anchors.verticalCenter: parent.verticalCenter
            width: resultCount.implicitWidth + Style.spacing.sm * 2
            height: resultCount.implicitHeight + Style.spacing.xxs * 2
            radius: Math.max(Style.space(3), Style.cornerRadius - 1)
            color: window.query !== ""
              ? Util.alpha(Commons.Color.accent, 0.14)
              : Util.alpha(Commons.Color.foreground, 0.06)

            Text {
              id: resultCount
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: window.query !== ""
                ? strings.t("panel.results").arg(window.matchCount).arg(window.totalCount)
                : Commons.I18n.formatNumber(window.totalCount)
              color: window.query !== "" ? Commons.Color.accent : Commons.Color.muted
              font.family: Style.fontFamily
              font.pixelSize: Style.fontPx(0.76)
              font.bold: window.query !== ""
            }
          }

          Rectangle {
            id: clearButton
            visible: searchInput.text !== ""
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(20)
            height: Style.space(20)
            radius: width / 2
            color: clearArea.containsMouse ? Style.hoverFill : "transparent"

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: "󰅖"
              color: clearArea.containsMouse ? Commons.Color.foreground : Commons.Color.muted
              font.family: Style.fontFamily
              font.pixelSize: Style.fontPx(0.84)
            }

            MouseArea {
              id: clearArea
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                searchInput.text = ""
                window.startSearch()
              }
            }
          }
        }
      }

      // Segmented source switcher (Omarchy / Tmux / Neovim).
      Rectangle {
        id: tabTrack
        anchors.top: searchBox.bottom
        anchors.topMargin: Style.spacing.md
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Style.spacing.xxl
        anchors.rightMargin: Style.spacing.xxl
        height: Style.spacing.controlHeight + Style.spacing.xxs * 2
        radius: Math.max(Style.space(5), Style.cornerRadius)
        color: Style.normalFill
        border.width: Style.spacing.hairline
        border.color: Util.alpha(Commons.Color.foreground, 0.1)

        Row {
          id: tabs
          anchors.fill: parent
          anchors.margins: Style.spacing.xxs
          spacing: Style.spacing.xxs

          Repeater {
            model: window.tabs

            delegate: Rectangle {
              id: tabPill
              required property var modelData
              readonly property bool active: window.tab === modelData.id

              width: (tabs.width - tabs.spacing * Math.max(0, window.tabs.length - 1))
                / Math.max(1, window.tabs.length)
              height: tabs.height
              radius: Math.max(Style.space(3), tabTrack.radius - Style.spacing.xxs)
              color: tabPill.active
                ? Util.alpha(Commons.Color.accent, 0.17)
                : (tabMouse.containsMouse ? Style.hoverFill : "transparent")
              border.width: tabPill.active ? Style.spacing.hairline : 0
              border.color: tabPill.active ? Util.alpha(Commons.Color.accent, 0.45) : "transparent"
              Accessible.role: Accessible.PageTab
              Accessible.name: tabPill.modelData.label
              Accessible.selected: tabPill.active
              Accessible.onPressAction: window.tab = tabPill.modelData.id

              Behavior on color {
                ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
              }

              Row {
                anchors.centerIn: parent
                spacing: Style.spacing.xs

                Text {
                  visible: tabPill.width >= Style.space(82)
                  textFormat: Text.PlainText
                  text: tabPill.modelData.icon
                  color: tabPill.active
                    ? Commons.Color.accent
                    : (tabMouse.containsMouse ? Commons.Color.foreground : Commons.Color.muted)
                  font.family: Style.fontFamily
                  font.pixelSize: Style.fontPx(0.88)
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  id: tabLabel
                  textFormat: Text.PlainText
                  text: tabPill.modelData.label
                  color: tabPill.active
                    ? Commons.Color.accent
                    : (tabMouse.containsMouse ? Commons.Color.foreground : Commons.Color.muted)
                  font.family: Style.fontFamily
                  font.pixelSize: Style.fontPx(0.86)
                  font.bold: tabPill.active
                  anchors.verticalCenter: parent.verticalCenter
                }
              }

              MouseArea {
                id: tabMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  // Clicking a pill must not steal the keyboard from the search
                  // field; only give it back if it already had it.
                  var wasSearching = window.searchFocused
                  window.tab = tabPill.modelData.id
                  if (wasSearching) window.startSearch()
                }
              }
            }
          }
        }
      }

      Rectangle {
        id: rule
        anchors.top: tabTrack.bottom
        anchors.topMargin: Style.spacing.md
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Style.spacing.xxl
        anchors.rightMargin: Style.spacing.xxl
        height: Style.spacing.hairline
        color: Util.alpha(Commons.Color.foreground, 0.1)
      }

      Flickable {
        id: list
        anchors.top: rule.bottom
        anchors.topMargin: Style.spacing.xs
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footerRule.top
        anchors.leftMargin: Style.spacing.lg
        anchors.rightMargin: Style.spacing.md
        anchors.bottomMargin: Style.spacing.xs
        contentWidth: width
        contentHeight: bindColumn.height + Style.spacing.md
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
          id: bindColumn
          width: list.width - Style.spacing.md
          spacing: Style.spacing.sm
          topPadding: Style.spacing.xs

          Repeater {
            id: sectionRepeater
            model: window.visibleSections

            delegate: Column {
              id: section
              required property var modelData
              required property int index

              // The rows are Repeater-owned; exposing the Repeater lets the
              // panel find the row at a flat cursor index without mirroring
              // section heights and gaps here.
              readonly property var rowItems: rowRepeater
              readonly property bool isFavourites: section.modelData.favourites === true

              width: bindColumn.width
              spacing: Style.spacing.xxs
              topPadding: index === 0 ? 0 : Style.spacing.md

              // Section header: modifier badge pill + horizontal hairline + item count.
              Item {
                id: sectionHeader
                width: parent.width
                height: Math.max(sectionPill.height, Style.space(22))

                Rectangle {
                  id: sectionPill
                  anchors.left: parent.left
                  anchors.leftMargin: Style.spacing.xs
                  anchors.verticalCenter: parent.verticalCenter
                  width: sectionPillRow.implicitWidth + Style.spacing.md * 2
                  height: sectionPillRow.implicitHeight + Style.spacing.xs * 2
                  radius: Math.max(Style.space(4), Math.min(Style.cornerRadius, Style.space(6)))
                  color: section.isFavourites
                    ? Util.alpha(Commons.Color.accent, 0.15)
                    : Util.alpha(Commons.Color.foreground, 0.07)
                  border.width: Style.spacing.hairline
                  border.color: section.isFavourites
                    ? Util.alpha(Commons.Color.accent, 0.38)
                    : Util.alpha(Commons.Color.foreground, 0.14)

                  Row {
                    id: sectionPillRow
                    anchors.centerIn: parent
                    spacing: Style.spacing.xs

                    Text {
                      visible: section.isFavourites
                      textFormat: Text.PlainText
                      text: "󰓎"
                      color: Commons.Color.accent
                      font.family: Style.fontFamily
                      font.pixelSize: Style.fontPx(0.76)
                      anchors.verticalCenter: parent.verticalCenter
                    }

                    Rectangle {
                      visible: !section.isFavourites
                      width: Style.space(4)
                      height: Style.space(4)
                      radius: width / 2
                      color: Commons.Color.accent
                      anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                      textFormat: Text.StyledText
                      // The filter also matches a section's modifier, so the header
                      // has to show the highlight for that match to make sense.
                      text: section.isFavourites
                        ? Binds.escapeHtml(strings.t("group.favourites"))
                        : Binds.highlight(
                          section.modelData.mods === "" ? strings.t("group.none") : section.modelData.mods,
                          window.query, "<u>", "</u>")
                      color: section.isFavourites ? Commons.Color.accent : Commons.Color.foreground
                      font.family: Style.fontFamily
                      font.pixelSize: Style.fontPx(0.76)
                      font.bold: true
                      font.letterSpacing: 0.7
                      font.capitalization: Font.AllUppercase
                      anchors.verticalCenter: parent.verticalCenter
                    }
                  }
                }

                Rectangle {
                  anchors.left: sectionPill.right
                  anchors.leftMargin: Style.spacing.md
                  anchors.right: sectionCount.left
                  anchors.rightMargin: Style.spacing.md
                  anchors.verticalCenter: parent.verticalCenter
                  height: Style.spacing.hairline
                  color: section.isFavourites
                    ? Util.alpha(Commons.Color.accent, 0.22)
                    : Util.alpha(Commons.Color.foreground, 0.1)
                }

                Text {
                  id: sectionCount
                  anchors.right: parent.right
                  anchors.rightMargin: Style.spacing.xs
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: Commons.I18n.formatNumber(section.modelData.items.length)
                  color: Commons.Color.muted
                  font.family: Style.fontFamily
                  font.pixelSize: Style.fontPx(0.74)
                }
              }

              Item {
                width: 1
                height: Style.spacing.xxs
              }

              Repeater {
                id: rowRepeater
                model: section.modelData.items

                delegate: BindRow {
                  readonly property int flatIndex: window.rowStart[section.index] + index

                  width: section.width
                  bind: modelData
                  query: window.query
                  selected: window.cursor === flatIndex
                  copied: window.copiedAt === flatIndex
                  copiedLabel: strings.t("row.copied")
                  favourite: Binds.isFavourite(modelData, window.favouriteMarks)
                  favouriteLabel: Binds.isFavourite(modelData, window.favouriteMarks)
                    ? strings.t("row.unfavourite") : strings.t("row.favourite")
                  onFavouriteToggled: window.toggleFavourite(modelData)
                  onActivated: window.activateRow(flatIndex)
                  conflictDescriptions: window.conflictDescriptions(modelData)
                  conflictHint: window.conflictHint(modelData)
                }
              }
            }
          }
        }
      }

      // Soft scroll-edge fades so rows glide cleanly under the header and footer.
      Rectangle {
        anchors.top: list.top
        anchors.left: list.left
        anchors.right: list.right
        height: Style.space(18)
        opacity: list.contentY > 2 ? 1 : 0
        visible: opacity > 0
        gradient: Gradient {
          GradientStop { position: 0.0; color: card.surfaceBg }
          GradientStop { position: 1.0; color: "transparent" }
        }
        Behavior on opacity {
          NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }
      }

      Rectangle {
        readonly property real maxY: Math.max(0, list.contentHeight - list.height)
        anchors.bottom: list.bottom
        anchors.left: list.left
        anchors.right: list.right
        height: Style.space(22)
        opacity: maxY > 0 && list.contentY < maxY - 2 ? 1 : 0
        visible: opacity > 0
        gradient: Gradient {
          GradientStop { position: 0.0; color: "transparent" }
          GradientStop { position: 1.0; color: card.surfaceBg }
        }
        Behavior on opacity {
          NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }
      }

      // Thin position indicator. The wheel and the arrow keys both move the
      // list, and without this a long listing gives no sense of place.
      Rectangle {
        id: scrollThumb
        readonly property real maxY: Math.max(0, list.contentHeight - list.height)
        visible: maxY > 0
        x: list.x + list.width - width
        y: list.y + (maxY > 0 ? (list.contentY / maxY) * (list.height - height) : 0)
        width: Style.space(3)
        height: Math.max(Style.space(20),
          list.height * list.height / Math.max(list.height, list.contentHeight))
        radius: width / 2
        color: list.moving ? Commons.Color.accent : Commons.Color.muted
        opacity: list.moving ? 0.75 : 0.35

        Behavior on opacity {
          NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
        }
      }

      // Centered empty / loading state with icon medallion.
      Column {
        anchors.centerIn: parent
        width: parent.width - Style.spacing.xxl * 2
        spacing: Style.spacing.md
        visible: !window.activeLoaded || (window.query !== "" && window.matchCount === 0)

        Rectangle {
          anchors.horizontalCenter: parent.horizontalCenter
          width: Style.space(40)
          height: Style.space(40)
          radius: width / 2
          color: Util.alpha(Commons.Color.foreground, 0.06)
          border.width: Style.spacing.hairline
          border.color: Util.alpha(Commons.Color.foreground, 0.12)

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: window.activeLoaded ? "󰍉" : "󰌌"
            color: Commons.Color.muted
            font.family: Style.fontFamily
            font.pixelSize: Style.font.iconLarge
          }
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.Wrap
          text: window.activeLoaded
            ? strings.t("panel.noResults")
            : window.emptyMessage
          color: Commons.Color.muted
          font.family: Style.fontFamily
          font.pixelSize: Style.fontPx(0.92)
        }
      }

      // Whisper-quiet footer bar with keyboard hints so actions stay discoverable.
      Rectangle {
        id: footerRule
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        anchors.leftMargin: Style.spacing.xxl
        anchors.rightMargin: Style.spacing.xxl
        height: Style.spacing.hairline
        color: Util.alpha(Commons.Color.foreground, 0.1)
      }

      Item {
        id: footer
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: Style.spacing.xl
        anchors.rightMargin: Style.spacing.xl
        height: footerFlow.implicitHeight + Style.spacing.md * 2

        Flow {
          id: footerFlow
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.md

          Repeater {
            model: [
              { key: "↑↓", label: strings.t("hint.navigate") },
              { key: "↵", label: strings.t("hint.copy") },
              { key: "^D", label: strings.t("hint.favourite") },
              { key: "Tab", label: strings.t("hint.source") }
            ]

            delegate: Row {
              id: hintItem
              required property var modelData
              spacing: Style.spacing.xs

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: hintKey.implicitWidth + Style.spacing.sm * 2
                height: hintKey.implicitHeight + Style.spacing.xxs * 2
                radius: Style.space(3)
                color: Util.alpha(Commons.Color.foreground, 0.07)
                border.width: Style.spacing.hairline
                border.color: Util.alpha(Commons.Color.foreground, 0.14)

                Text {
                  id: hintKey
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: hintItem.modelData.key
                  color: Commons.Color.foreground
                  font.family: Style.fontFamily
                  font.pixelSize: Style.fontPx(0.72)
                  font.bold: true
                }
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: hintItem.modelData.label
                color: Commons.Color.muted
                font.family: Style.fontFamily
                font.pixelSize: Style.fontPx(0.74)
              }
            }
          }
        }
      }
    }
  }

  // Long enough to read, short enough not to linger on a row that is no longer
  // the one being looked at.
  Timer {
    id: copyTimer
    interval: 1400
    onTriggered: window.copiedAt = -1
  }

  Timer {
    id: hideTimer
    // Long enough to cross the gap between the edge strip and the card by
    // default; `hideDelay` replaces that guess, and 0 hides as soon as the
    // pointer leaves.
    interval: window.plugin ? window.plugin.panelHideDelay : 220
    onTriggered: {
      // Never close under someone who is typing into the search field, even
      // when the pointer is elsewhere (the keybind opens it that way).
      if (bodyHover.hovered || edgeHover.hovered || window.pinned || window.searchFocused) return
      window.hoverRevealed = false
    }
  }

  // The compositor hands the keyboard over a moment after the surface asks for
  // it, so nudge Qt until the field really has focus. `activeFocus` stops the
  // timer, and the attempt count stops it if the keyboard never arrives.
  Timer {
    interval: 40
    repeat: true
    running: window.searchFocused && !searchInput.activeFocus && window.focusAttempts < 30
    onTriggered: {
      window.focusAttempts += 1
      searchInput.forceActiveFocus()
    }
  }
}
