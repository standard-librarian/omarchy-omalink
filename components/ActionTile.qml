import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Tactile action tile used in OmaLink's quick-actions grid.
BorderSurface {
  id: root

  property string iconText: ""
  property string label: ""
  property string subtitle: ""
  property bool busy: false
  property bool highlighted: false
  property bool urgentTone: false
  property color foreground: Commons.Color.popups.text
  property color accent: Commons.Color.accent

  signal clicked()

  readonly property bool hot: mouseArea.containsMouse && enabled
  readonly property bool pressed: mouseArea.pressed && enabled
  readonly property color toneColor: urgentTone ? Commons.Color.urgent : (highlighted ? accent : foreground)

  implicitHeight: Style.space(62)
  radius: Style.cornerRadius
  opacity: enabled ? 1.0 : 0.45

  color: pressed ? Style.pressedFillFor(toneColor, accent)
    : hot        ? Style.hoverFillFor(toneColor, accent)
    : highlighted ? Util.alpha(accent, 0.14)
    : Style.normalFillFor(foreground, accent)

  borderSpec: highlighted
    ? Border.flat(Util.alpha(accent, 0.72), Math.max(1, Style.normalBorderWidth))
    : Border.controlSpec(hot ? "hover-cursor" : "normal", toneColor, accent)

  Behavior on color {
    ColorAnimation {
      duration: Style.duration(140)
    }
  }

  scale: pressed ? 0.96 : (hot ? 1.01 : 1.0)
  Behavior on scale {
    NumberAnimation {
      duration: Style.duration(160)
      easing.type: Easing.Bezier
      easing.bezierCurve: Style.easeOut
    }
  }

  ColumnLayout {
    anchors.fill: parent
    anchors.margins: Style.spacing.md
    spacing: Style.spacing.xxs

    Text {
      id: glyph
      Layout.alignment: Qt.AlignHCenter
      textFormat: Text.PlainText
      text: root.busy ? "󰑐" : root.iconText
      color: root.highlighted || root.hot ? root.accent : root.toneColor
      font.family: Style.font.family
      font.pixelSize: Style.font.iconLarge
      transformOrigin: Item.Center

      RotationAnimation on rotation {
        from: 0
        to: 360
        duration: Style.duration(900)
        loops: Animation.Infinite
        running: root.busy && root.visible && !Style.reduceMotion
        onRunningChanged: {
          if (!running) glyph.rotation = 0
        }
      }
    }

    Text {
      Layout.fillWidth: true
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.PlainText
      text: root.label
      color: root.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
      font.bold: root.highlighted
      elide: Text.ElideRight
    }

    Text {
      visible: root.subtitle !== ""
      Layout.fillWidth: true
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.PlainText
      text: root.subtitle
      color: Commons.Color.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
    onClicked: {
      if (root.enabled && !root.busy) root.clicked()
    }
  }
}
