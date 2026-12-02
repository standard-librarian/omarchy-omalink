import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// OmaLink bar widget: compact phone status chip with direct drag-and-drop file
// beaming onto the bar icon, horizontal & vertical bar support, and PopupCard.
BarWidget {
  id: root

  readonly property var linkService: bar?.shell?.serviceFor("standard-librarian.omalink")

  // Per-widget settings from manifest.json schema
  readonly property bool showBatteryPercent: Boolean(setting("showBatteryPercent", true))
  readonly property bool autoSyncClipboard: Boolean(setting("autoSyncClipboard", true))
  readonly property bool showNotifications: Boolean(setting("showNotifications", true))

  // Service state projections
  readonly property var activeDevice: linkService ? linkService.activeDevice : null
  readonly property bool connected: !!(linkService && linkService.connected)
  readonly property int batteryLevel: linkService ? Number(linkService.batteryLevel) : -1
  readonly property bool charging: !!(linkService && linkService.batteryCharging)
  readonly property int unreadCount: linkService && showNotifications ? Number(linkService.unreadCount) : 0
  readonly property bool transferring: !!(linkService && linkService.transferState && linkService.transferState.active)

  readonly property bool lowBattery: connected && batteryLevel >= 0 && batteryLevel <= 15 && !charging
  readonly property bool dragActive: barDropArea.containsDrag
  readonly property color baseForeground: (bar && bar.barForeground && bar.barForeground.a > 0)
    ? bar.barForeground
    : ((bar && bar.foreground && bar.foreground.a > 0) ? bar.foreground : Commons.Color.foreground)
  readonly property color glyphColor: dragActive ? Commons.Color.accent
    : lowBattery ? Commons.Color.urgent
    : connected ? baseForeground
    : Commons.Color.muted

  property bool popupOpen: false

  function close() {
    popupOpen = false
  }

  function togglePopup() {
    popupOpen = !popupOpen
  }

  function buildTooltipText() {
    if (dragActive) {
      return "Drop to send to " + (activeDevice ? activeDevice.name : "phone")
    }
    if (!connected) {
      return "OmaLink — No phone connected (click to pair)"
    }
    var parts = [String(activeDevice.name || "Phone")]
    if (batteryLevel >= 0) {
      parts.push(batteryLevel + "%" + (charging ? " ⚡" : ""))
    }
    if (unreadCount > 0) {
      parts.push(unreadCount + (unreadCount === 1 ? " notification" : " notifications"))
    }
    return parts.join(" • ") + "\nDrop files here to beam"
  }

  function extractDropPaths(drop) {
    var out = []
    if (!drop) return out
    if (drop.hasUrls && drop.urls) {
      for (var i = 0; i < drop.urls.length; i++) {
        var u = String(drop.urls[i] || "").trim()
        if (u !== "") out.push(u)
      }
    } else if (drop.hasText && drop.text) {
      var lines = String(drop.text).split(/\r?\n/)
      for (var j = 0; j < lines.length; j++) {
        var line = lines[j].trim()
        if (line.indexOf("file://") === 0 || line.indexOf("/") === 0) out.push(line)
      }
    }
    return out
  }

  function syncServiceSettings() {
    if (!linkService) return
    linkService.autoSyncClipboard = root.autoSyncClipboard
    linkService.showNotifications = root.showNotifications
    linkService.setPanelOpen(root.popupOpen)
  }

  onLinkServiceChanged: syncServiceSettings()
  onAutoSyncClipboardChanged: syncServiceSettings()
  onShowNotificationsChanged: syncServiceSettings()
  onPopupOpenChanged: {
    if (linkService) linkService.setPanelOpen(popupOpen)
    if (popupOpen && bar) bar.hideTooltip(root)
  }

  // Close cleanly if another bar popout claims focus
  Connections {
    target: root.bar
    function onActivePopoutChanged() {
      if (root.popupOpen && root.bar && root.bar.activePopout !== root) {
        root.popupOpen = false
      }
    }
  }

  implicitWidth: root.vertical ? root.barSize : chip.implicitWidth
  implicitHeight: root.vertical ? chip.implicitHeight : root.barSize

  BorderSurface {
    id: chip
    anchors.centerIn: parent
    radius: Style.cornerRadius

    implicitWidth: root.vertical
      ? Math.max(Style.bar.iconSlot, root.barSize - Style.spacing.xs * 2)
      : Math.max(Style.bar.iconSlot, horizontalRow.implicitWidth + Style.spacing.md * 2)
    implicitHeight: root.vertical
      ? Math.max(Style.bar.iconSlot, verticalCol.implicitHeight + Style.spacing.sm * 2)
      : Math.max(Style.space(20), root.barSize - Style.spacing.xs * 2)

    color: root.dragActive
      ? Util.alpha(Commons.Color.accent, 0.24)
      : (root.popupOpen
          ? Style.selectedFillFor(root.baseForeground, Commons.Color.accent)
          : (chipMouse.containsMouse
              ? Style.hoverFillFor(root.baseForeground, Commons.Color.accent)
              : "transparent"))

    borderSpec: root.dragActive
      ? Border.flat(Commons.Color.accent, Math.max(2, Style.space(2)))
      : (root.popupOpen
          ? Border.flat(Util.alpha(Commons.Color.accent, 0.55), 1)
          : (chipMouse.containsMouse
              ? Border.controlSpec("hover-cursor", root.baseForeground, Commons.Color.accent)
              : Border.none()))

    Behavior on color {
      ColorAnimation {
        duration: Style.duration(140)
      }
    }

    scale: root.dragActive ? 1.06 : (chipMouse.pressed ? 0.95 : 1.0)
    Behavior on scale {
      NumberAnimation {
        duration: Style.duration(160)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    // Horizontal bar layout
    Row {
      id: horizontalRow
      visible: !root.vertical
      anchors.centerIn: parent
      spacing: Style.spacing.sm

      Item {
        width: hPhoneGlyph.implicitWidth
        height: hPhoneGlyph.implicitHeight
        anchors.verticalCenter: parent.verticalCenter

        Text {
          id: hPhoneGlyph
          textFormat: Text.PlainText
          text: root.dragActive ? "󰁅" : (root.connected ? "󰄜" : "󰄝")
          color: root.glyphColor
          font.family: bar ? bar.fontFamily : Style.font.family
          font.pixelSize: Style.bar.iconFont
        }

        // Unread notification badge dot
        Rectangle {
          visible: root.unreadCount > 0 && !root.dragActive
          width: Style.space(6)
          height: width
          radius: width / 2
          color: root.lowBattery ? Commons.Color.urgent : Commons.Color.accent
          anchors.top: parent.top
          anchors.right: parent.right
          anchors.topMargin: -Style.space(1)
          anchors.rightMargin: -Style.space(2)
        }
      }

      Text {
        visible: root.connected && root.charging && !root.dragActive
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "󱐋"
        color: Commons.Color.accent
        font.family: bar ? bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        visible: root.connected && root.showBatteryPercent && root.batteryLevel >= 0 && !root.dragActive
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: root.batteryLevel + "%"
        color: root.lowBattery ? Commons.Color.urgent : root.baseForeground
        font.family: bar ? bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.bodySmall
        font.bold: root.lowBattery
      }

      Text {
        visible: root.dragActive
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "Drop"
        color: Commons.Color.accent
        font.family: bar ? bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
      }
    }

    // Vertical bar layout
    Column {
      id: verticalCol
      visible: root.vertical
      anchors.centerIn: parent
      spacing: Style.spacing.xxs

      Item {
        width: vPhoneGlyph.implicitWidth
        height: vPhoneGlyph.implicitHeight
        anchors.horizontalCenter: parent.horizontalCenter

        Text {
          id: vPhoneGlyph
          textFormat: Text.PlainText
          text: root.dragActive ? "󰁅" : (root.connected ? "󰄜" : "󰄝")
          color: root.glyphColor
          font.family: bar ? bar.fontFamily : Style.font.family
          font.pixelSize: Style.bar.iconFont
        }

        Rectangle {
          visible: root.unreadCount > 0 && !root.dragActive
          width: Style.space(5)
          height: width
          radius: width / 2
          color: root.lowBattery ? Commons.Color.urgent : Commons.Color.accent
          anchors.top: parent.top
          anchors.right: parent.right
          anchors.topMargin: -Style.space(1)
          anchors.rightMargin: -Style.space(2)
        }
      }

      Text {
        visible: root.connected && root.charging && !root.dragActive
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: "󱐋"
        color: Commons.Color.accent
        font.family: bar ? bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        visible: root.connected && root.showBatteryPercent && root.batteryLevel >= 0 && !root.dragActive
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: root.batteryLevel + "%"
        color: root.lowBattery ? Commons.Color.urgent : root.baseForeground
        font.family: bar ? bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: root.lowBattery
      }
    }

    // Subtle active-transfer accent pulse bar along bottom edge
    Rectangle {
      visible: root.transferring
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: Style.space(2)
      radius: 1
      color: Commons.Color.accent
      opacity: 0.9

      SequentialAnimation on opacity {
        running: root.transferring && root.visible && !Style.reduceMotion
        loops: Animation.Infinite
        NumberAnimation {
          to: 0.3
          duration: Style.duration(450)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
        NumberAnimation {
          to: 0.95
          duration: Style.duration(450)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }
    }

    MouseArea {
      id: chipMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      acceptedButtons: Qt.LeftButton | Qt.RightButton

      onEntered: {
        if (root.bar && !root.popupOpen) root.bar.showTooltip(root, root.buildTooltipText())
      }
      onExited: {
        if (root.bar) root.bar.hideTooltip(root)
      }
      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton) {
          if (root.linkService) root.linkService.refresh()
        } else {
          root.togglePopup()
        }
      }
    }

    // Drag-and-drop files directly onto the bar icon to beam to phone!
    DropArea {
      id: barDropArea
      anchors.fill: parent

      onEntered: function(drag) {
        drag.accepted = drag.hasUrls || drag.hasText
        if (drag.accepted && root.bar) {
          root.bar.showTooltip(root, root.buildTooltipText())
        }
      }
      onExited: {
        if (root.bar) root.bar.hideTooltip(root)
      }
      onDropped: function(drop) {
        if (root.bar) root.bar.hideTooltip(root)
        var paths = root.extractDropPaths(drop)
        if (paths.length > 0 && root.linkService) {
          root.linkService.sendFiles(paths)
          drop.acceptProposedAction()
        }
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(388))
    contentHeight: popup.fittedContentHeight(panelContent.implicitHeight, Style.space(620))

    Panel {
      id: panelContent
      anchors.left: parent.left
      anchors.right: parent.right
      service: root.linkService
      bar: root.bar
      showNotifications: root.showNotifications
      autoSyncClipboard: root.autoSyncClipboard
      onRequestClose: root.close()
    }
  }
}
