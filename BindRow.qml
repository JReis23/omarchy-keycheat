import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Binds.js" as Binds

// One keybinding row: description on the left, tactile keycap pill on the right,
// with subtle hover/selection surfaces, conflict badge, copy confirmation, and
// favourite star. Hovering wraps long text instead of eliding it.
Item {
  id: row

  property var bind: null
  property string query: ""
  // The keyboard cursor is on this row. `copied` is the short confirmation
  // after Enter or a row click put the binding on the clipboard.
  property bool selected: false
  property bool copied: false
  property string copiedLabel: ""
  // A favourite shows its star all the time; any other row shows an outline
  // while hovered or selected. Clicking it only asks: the service owns the list.
  property bool favourite: false
  property string favouriteLabel: ""
  signal favouriteToggled()
  signal activated()
  readonly property bool starVisible: row.favourite || row.hovered || row.selected
  // Descriptions that share this row's combo, when there is more than one. The
  // panel computes them over the whole listing, so filtering the list never
  // hides a conflict.
  property var conflictDescriptions: []
  property string conflictHint: ""
  readonly property int conflictCount: row.conflictDescriptions
    ? row.conflictDescriptions.length : 0

  property bool hovered: false

  readonly property int padX: Style.spacing.md
  readonly property int padY: Style.spacing.xs
  readonly property int capRadius: Math.max(Style.space(4), Math.min(Style.cornerRadius, Style.space(6)))
  readonly property int starSlotWidth: Style.space(18)
  readonly property int maxKeyWidth: Math.max(Style.space(64), Math.round(width * 0.44))
  readonly property int minRowHeight: Math.round(Style.fontPx(0.92) * 1.4) + padY * 2 + Style.space(4)

  height: Math.max(
    minRowHeight,
    description.implicitHeight + padY * 2,
    keyCap.height + padY * 2
  )

  Accessible.role: Accessible.ListItem
  Accessible.name: row.bind
    ? String(row.bind.key) + " — " + String(row.bind.description) : ""
  Accessible.selected: row.selected
  Accessible.description: row.conflictHint

  HoverHandler {
    onHoveredChanged: row.hovered = hovered
  }

  // Soft interactive surface for hover and keyboard selection.
  Rectangle {
    id: surface
    anchors.fill: parent
    radius: Math.max(Style.space(4), Style.cornerRadius)
    color: row.selected
      ? Util.alpha(Commons.Color.accent, 0.14)
      : (row.hovered ? Style.hoverFill : "transparent")
    border.width: row.selected ? Style.normalBorderWidth : 0
    border.color: row.selected ? Util.alpha(Commons.Color.accent, 0.34) : "transparent"

    Behavior on color {
      ColorAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic }
    }
  }

  // Crisp leading accent bar on the keyboard-selected row.
  Rectangle {
    id: cursorBar
    visible: row.selected
    anchors.left: parent.left
    anchors.leftMargin: Style.space(2)
    anchors.verticalCenter: parent.verticalCenter
    width: Style.space(2)
    height: Math.max(Style.space(12), parent.height - Style.spacing.md * 2)
    radius: width / 2
    color: Commons.Color.accent
  }

  // Clicking anywhere on the row (outside the star) selects and copies it.
  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: row.activated()
  }

  // Action description on the left, taking all remaining space so long labels
  // stay readable instead of getting squeezed behind a fixed key column.
  Text {
    id: description
    anchors.left: parent.left
    anchors.leftMargin: row.padX + Style.space(2)
    anchors.right: conflictBadge.visible ? conflictBadge.left : keyCap.left
    anchors.rightMargin: Style.spacing.md
    anchors.verticalCenter: parent.verticalCenter
    textFormat: Text.StyledText
    text: row.bind ? Binds.highlight(row.bind.description, row.query, "<b>", "</b>") : ""
    color: row.selected ? Commons.Color.foreground : Util.alpha(Commons.Color.foreground, 0.92)
    font.family: Style.fontFamily
    font.pixelSize: Style.fontPx(0.92)
    wrapMode: row.hovered ? Text.Wrap : Text.NoWrap
    elide: row.hovered ? Text.ElideNone : Text.ElideRight
  }

  // A combo bound twice runs only one of its descriptions when pressed. Rendered
  // as a compact tinted warning pill right beside the keycap.
  Rectangle {
    id: conflictBadge
    visible: row.conflictCount > 1 && !row.copied
    anchors.right: keyCap.left
    anchors.rightMargin: Style.spacing.sm
    anchors.verticalCenter: parent.verticalCenter
    width: conflictRow.implicitWidth + Style.spacing.sm * 2
    height: conflictRow.implicitHeight + Style.spacing.xxs * 2
    radius: Math.max(Style.space(3), row.capRadius - 1)
    color: Util.alpha(Commons.Color.urgent, 0.16)
    border.width: Style.spacing.hairline
    border.color: Util.alpha(Commons.Color.urgent, 0.42)

    Row {
      id: conflictRow
      anchors.centerIn: parent
      spacing: Style.spacing.xxs

      Text {
        textFormat: Text.PlainText
        text: "󰀦"
        color: Commons.Color.urgent
        font.family: Style.fontFamily
        font.pixelSize: Style.fontPx(0.72)
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        textFormat: Text.PlainText
        text: row.conflictCount + "×"
        color: Commons.Color.urgent
        font.family: Style.fontFamily
        font.pixelSize: Style.fontPx(0.72)
        font.bold: true
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  TextMetrics {
    id: keyMetrics
    font: keyText.font
    text: row.bind ? String(row.bind.key) : ""
  }

  // Tactile keycap pill on the right. Switches cleanly into a checkmarked
  // "Copied" confirmation pill for 1.4s when copied so nothing jumps around.
  Rectangle {
    id: keyCap
    anchors.right: starSlot.left
    anchors.rightMargin: Style.spacing.xs
    anchors.verticalCenter: parent.verticalCenter
    width: row.copied
      ? Math.min(row.maxKeyWidth, copiedRow.implicitWidth + Style.spacing.md * 2)
      : Math.min(
          row.maxKeyWidth,
          Math.max(Style.space(26), Math.ceil(keyMetrics.advanceWidth) + Style.spacing.md * 2)
        )
    height: row.copied
      ? copiedRow.implicitHeight + Style.spacing.xs * 2 + Style.space(2)
      : Math.ceil(keyText.contentHeight) + Style.spacing.xs * 2 + Style.space(2)
    radius: row.capRadius
    color: row.copied
      ? Commons.Color.accent
      : (row.selected
        ? Util.alpha(Commons.Color.accent, 0.22)
        : Util.alpha(Commons.Color.accent, 0.11))
    border.width: Style.spacing.hairline
    border.color: row.copied
      ? Commons.Color.accent
      : (row.selected || row.hovered
        ? Util.alpha(Commons.Color.accent, 0.52)
        : Util.alpha(Commons.Color.accent, 0.28))
    clip: true

    Behavior on color {
      ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
    }
    Behavior on border.color {
      ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
    }

    // Subtle bottom keycap bevel lip for tactile depth.
    Rectangle {
      visible: !row.copied
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: Style.space(2)
      color: Util.alpha(Commons.Color.accent, row.selected ? 0.34 : 0.2)
    }

    Text {
      id: keyText
      visible: !row.copied
      anchors.verticalCenter: parent.verticalCenter
      anchors.verticalCenterOffset: -0.5
      anchors.horizontalCenter: parent.horizontalCenter
      width: Math.max(1, parent.width - Style.spacing.md * 2)
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.StyledText
      text: row.bind ? Binds.highlight(row.bind.key, row.query, "<u>", "</u>") : ""
      color: Commons.Color.accent
      font.family: Style.fontFamily
      font.pixelSize: Style.fontPx(0.84)
      font.bold: true
      font.letterSpacing: 0.3
      wrapMode: row.hovered ? Text.Wrap : Text.NoWrap
      elide: row.hovered ? Text.ElideNone : Text.ElideRight
    }

    Row {
      id: copiedRow
      visible: row.copied
      anchors.centerIn: parent
      spacing: Style.spacing.xs

      Text {
        textFormat: Text.PlainText
        text: "󰄬"
        color: Commons.Color.background
        font.family: Style.fontFamily
        font.pixelSize: Style.fontPx(0.82)
        font.bold: true
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        textFormat: Text.PlainText
        text: row.copiedLabel
        color: Commons.Color.background
        font.family: Style.fontFamily
        font.pixelSize: Style.fontPx(0.8)
        font.bold: true
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  // Fixed trailing slot for the favourite star so hovering a row never shifts
  // the keycap horizontally.
  Item {
    id: starSlot
    anchors.right: parent.right
    anchors.rightMargin: Style.spacing.xs
    anchors.verticalCenter: parent.verticalCenter
    width: row.starSlotWidth
    height: parent.height

    Text {
      id: star
      anchors.centerIn: parent
      opacity: row.starVisible ? 1 : 0
      textFormat: Text.PlainText
      text: row.favourite ? "󰓎" : "󰓒"
      color: row.favourite
        ? Commons.Color.accent
        : (starMouse.containsMouse ? Commons.Color.foreground : Commons.Color.muted)
      font.family: Style.fontFamily
      font.pixelSize: Style.fontPx(0.92)

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic }
      }

      Accessible.role: Accessible.Button
      Accessible.name: row.favouriteLabel
    }

    MouseArea {
      id: starMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: row.favouriteToggled()
    }
  }

  // Only the few conflicting rows carry a tooltip; a Loader keeps the other
  // 250 rows from instantiating a popup each.
  Loader {
    active: row.conflictCount > 1

    sourceComponent: PanelToolTip {
      visible: row.hovered
      text: row.conflictHint
      fontFamily: Style.font.family
    }
  }
}
