import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "components"

// OmaLink popup control center rendered inside BarWidget's PopupCard.
Item {
  id: root

  property var service: null
  property var bar: null
  property bool showNotifications: true
  property bool autoSyncClipboard: true

  signal requestClose()

  property bool pairingDrawerOpen: false

  readonly property var activeDevice: service ? service.activeDevice : null
  readonly property var devices: service && Array.isArray(service.devices) ? service.devices : []
  readonly property var pairingDevices: service && Array.isArray(service.pairingDevices) ? service.pairingDevices : []
  readonly property var notifications: service && Array.isArray(service.notifications) ? service.notifications : []
  readonly property var transferState: service && service.transferState ? service.transferState : ({ active: false, progress: 0, filename: "" })
  readonly property string backend: service ? String(service.backend || "none") : "none"
  readonly property bool localsendAvailable: !!(service && service.localsendAvailable)
  readonly property bool connected: !!(service && service.connected)
  readonly property bool busy: !!(service && service.busy)
  readonly property string busyAction: service ? String(service.busyAction || "") : ""
  readonly property string statusMessage: service ? String(service.lastStatusMessage || "") : ""
  readonly property bool statusError: !!(service && service.lastStatusError)

  readonly property int batteryLevel: activeDevice && activeDevice.battery !== undefined ? Number(activeDevice.battery) : -1
  readonly property bool batteryCharging: !!(activeDevice && activeDevice.charging === true)
  readonly property bool lowBattery: batteryLevel >= 0 && batteryLevel <= 15 && !batteryCharging
  readonly property bool warnBattery: batteryLevel > 15 && batteryLevel <= 30 && !batteryCharging
  readonly property color batteryColor: lowBattery ? Commons.Color.urgent
    : warnBattery ? Commons.Color.warning
    : Commons.Color.accent

  readonly property color fg: Commons.Color.popups.text
  readonly property color accent: Commons.Color.accent

  readonly property string backendLabel: backend === "kdeconnect" ? "KDE Connect"
    : backend === "valent" ? "Valent"
    : (localsendAvailable ? "LocalSend" : "No Backend")

  readonly property bool showPairingSection: pairingDrawerOpen || (!activeDevice && devices.length === 0)

  implicitWidth: Style.space(356)
  implicitHeight: mainColumn.implicitHeight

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

  ColumnLayout {
    id: mainColumn
    anchors.left: parent.left
    anchors.right: parent.right
    spacing: Style.spacing.lg

    // -------------------------------------------------------- Device Header Card
    BorderSurface {
      Layout.fillWidth: true
      implicitHeight: headerCol.implicitHeight + Style.spacing.xl * 2
      radius: Style.cornerRadius
      color: Style.normalFillFor(root.fg, root.accent)
      borderSpec: Border.controlSpec("normal", root.fg, root.accent)

      ColumnLayout {
        id: headerCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Style.spacing.xl
        spacing: Style.spacing.md

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.md

          // Device icon badge
          BorderSurface {
            implicitWidth: Style.space(38)
            implicitHeight: Style.space(38)
            radius: Style.cornerRadius
            color: root.connected ? Util.alpha(root.accent, 0.16) : Style.normalFillFor(root.fg, root.accent)
            borderSpec: Border.flat(
              root.connected ? Util.alpha(root.accent, 0.55) : Util.alpha(Commons.Color.muted, 0.35),
              1
            )

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: root.activeDevice && root.activeDevice.type === "tablet" ? "󰓷" : (root.connected ? "󰄜" : "󰄝")
              color: root.connected ? root.accent : Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.iconLarge
            }
          }

          ColumnLayout {
            Layout.fillWidth: true
            spacing: Style.spacing.xxs

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.spacing.sm

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.activeDevice ? String(root.activeDevice.name || "Phone") : "OmaLink"
                color: root.fg
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                font.bold: true
                elide: Text.ElideRight
              }

              // Status pill
              BorderSurface {
                radius: Math.max(Style.space(4), Style.cornerRadius)
                color: root.connected
                  ? Util.alpha(root.accent, 0.18)
                  : Util.alpha(Commons.Color.muted, 0.18)
                borderSpec: Border.flat(
                  root.connected ? Util.alpha(root.accent, 0.5) : Util.alpha(Commons.Color.muted, 0.4),
                  1
                )
                implicitWidth: statusPillLabel.implicitWidth + Style.spacing.md * 2
                implicitHeight: statusPillLabel.implicitHeight + Style.spacing.xxs * 2

                Text {
                  id: statusPillLabel
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: root.connected ? "Connected" : (root.activeDevice ? "Offline" : "Ready")
                  color: root.connected ? root.accent : Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.spacing.sm

              Text {
                textFormat: Text.PlainText
                text: root.backendLabel
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              Text {
                visible: root.connected && root.activeDevice && Number(root.activeDevice.signalStrength) >= 0
                textFormat: Text.PlainText
                text: "•  󰤨 " + String(root.activeDevice ? root.activeDevice.signalStrength : 0) + "/4"
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              Item { Layout.fillWidth: true }

              Button {
                iconText: "󰑐"
                tooltipText: "Refresh devices & notifications"
                iconSize: Style.font.iconSmall
                horizontalPadding: Style.spacing.sm
                verticalPadding: Style.spacing.xxs
                foreground: root.fg
                accent: root.accent
                onClicked: if (root.service) root.service.refresh()
              }

              Button {
                iconText: "󰌷"
                tooltipText: root.pairingDrawerOpen ? "Hide pairing drawer" : "Pair or manage devices"
                iconSize: Style.font.iconSmall
                horizontalPadding: Style.spacing.sm
                verticalPadding: Style.spacing.xxs
                selected: root.pairingDrawerOpen
                foreground: root.fg
                accent: root.accent
                onClicked: root.pairingDrawerOpen = !root.pairingDrawerOpen
              }
            }
          }
        }

        // Battery meter bar (when connected & battery known)
        RowLayout {
          visible: root.connected && root.batteryLevel >= 0
          Layout.fillWidth: true
          spacing: Style.spacing.md

          Text {
            textFormat: Text.PlainText
            text: root.batteryCharging ? "󱐋" : (root.lowBattery ? "󰂃" : "󰁹")
            color: root.batteryColor
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Rectangle {
            Layout.fillWidth: true
            height: Style.space(6)
            radius: height / 2
            color: Util.alpha(root.fg, 0.14)

            Rectangle {
              height: parent.height
              radius: parent.radius
              width: Math.max(height, Math.round(parent.width * Util.clamp(root.batteryLevel / 100, 0, 1)))
              color: root.batteryColor

              Behavior on width {
                NumberAnimation {
                  duration: Style.duration(220)
                  easing.type: Easing.Bezier
                  easing.bezierCurve: Style.easeOut
                }
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            text: root.batteryLevel + "%" + (root.batteryCharging ? " Charging" : "")
            color: root.lowBattery ? Commons.Color.urgent : root.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: root.lowBattery
          }
        }

        // Multi-device switcher row (shown when 2+ paired devices exist)
        Flow {
          visible: root.devices.length > 1
          Layout.fillWidth: true
          spacing: Style.spacing.sm

          Repeater {
            model: root.devices

            delegate: Button {
              required property var modelData
              readonly property bool isCurrent: root.activeDevice && String(root.activeDevice.id) === String(modelData.id)

              iconText: modelData.type === "tablet" ? "󰓷" : "󰄜"
              text: String(modelData.name || modelData.id)
              selected: isCurrent
              bordered: true
              fontSize: Style.font.caption
              iconSize: Style.font.iconSmall
              horizontalPadding: Style.spacing.md
              verticalPadding: Style.spacing.xs
              foreground: modelData.reachable ? root.fg : Commons.Color.muted
              accent: root.accent
              onClicked: if (root.service) root.service.selectDevice(String(modelData.id))
            }
          }
        }
      }
    }

    // --------------------------------------------------- Transfer / Status Banner
    BorderSurface {
      visible: root.transferState.active === true || root.statusMessage !== ""
      Layout.fillWidth: true
      implicitHeight: bannerCol.implicitHeight + Style.spacing.md * 2
      radius: Style.cornerRadius
      color: root.statusError
        ? Util.alpha(Commons.Color.urgent, 0.14)
        : Util.alpha(root.accent, 0.14)
      borderSpec: Border.flat(
        root.statusError ? Util.alpha(Commons.Color.urgent, 0.55) : Util.alpha(root.accent, 0.5),
        1
      )

      ColumnLayout {
        id: bannerCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Style.spacing.md
        spacing: Style.spacing.xs

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.spacing.sm

          Text {
            textFormat: Text.PlainText
            text: root.statusError ? "󰀨" : (root.transferState.active ? "󰕒" : "󰄬")
            color: root.statusError ? Commons.Color.urgent : root.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: root.transferState.active
              ? ("Sending " + String(root.transferState.filename || "file") + "…")
              : root.statusMessage
            color: root.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }
        }

        Rectangle {
          visible: root.transferState.active === true
          Layout.fillWidth: true
          height: Style.space(4)
          radius: height / 2
          color: Util.alpha(root.fg, 0.14)

          Rectangle {
            height: parent.height
            radius: parent.radius
            width: Math.max(height, Math.round(parent.width * Util.clamp(Number(root.transferState.progress || 0), 0, 1)))
            color: root.accent

            Behavior on width {
              NumberAnimation {
                duration: Style.duration(180)
                easing.type: Easing.Bezier
                easing.bezierCurve: Style.easeOut
              }
            }
          }
        }
      }
    }

    // --------------------------------------------------- Drag-and-Drop File Zone
    BorderSurface {
      id: dropZone
      Layout.fillWidth: true
      implicitHeight: Style.space(48)
      radius: Style.cornerRadius
      color: panelDropArea.containsDrag
        ? Util.alpha(root.accent, 0.22)
        : Style.normalFillFor(root.fg, root.accent)
      borderSpec: panelDropArea.containsDrag
        ? Border.flat(root.accent, Math.max(2, Style.space(2)))
        : Border.controlSpec("normal", root.fg, root.accent)

      Behavior on color {
        ColorAnimation {
          duration: Style.duration(140)
        }
      }

      RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Style.spacing.xl
        anchors.rightMargin: Style.spacing.xl
        spacing: Style.spacing.md

        Text {
          textFormat: Text.PlainText
          text: panelDropArea.containsDrag ? "󰁅" : "󰈔"
          color: panelDropArea.containsDrag ? root.accent : Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.icon
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: panelDropArea.containsDrag
            ? ("Release to beam to " + (root.activeDevice ? root.activeDevice.name : "LocalSend"))
            : (root.connected
                ? ("Drop files here or on the bar icon → " + root.activeDevice.name)
                : (root.localsendAvailable
                    ? "Drop files here to beam via LocalSend"
                    : "Drop files here to send to your phone"))
          color: panelDropArea.containsDrag ? root.accent : Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
        }
      }

      DropArea {
        id: panelDropArea
        anchors.fill: parent
        onEntered: function(drag) {
          drag.accepted = drag.hasUrls || drag.hasText
        }
        onDropped: function(drop) {
          var paths = root.extractDropPaths(drop)
          if (paths.length > 0 && root.service) {
            root.service.sendFiles(paths)
            drop.acceptProposedAction()
          }
        }
      }
    }

    // --------------------------------------------------- 1-Click Actions 3x2 Grid
    PanelSectionHeader {
      Layout.fillWidth: true
      text: "QUICK ACTIONS"
      foreground: root.fg
    }

    GridLayout {
      Layout.fillWidth: true
      columns: 3
      rowSpacing: Style.spacing.md
      columnSpacing: Style.spacing.md

      ActionTile {
        Layout.fillWidth: true
        iconText: "󰅍"
        label: "Clipboard"
        busy: root.busyAction === "clipboard"
        enabled: root.connected
        foreground: root.fg
        accent: root.accent
        onClicked: if (root.service) root.service.sendClipboard()
      }

      ActionTile {
        Layout.fillWidth: true
        iconText: "󰕒"
        label: "Send File"
        busy: root.busyAction === "files"
        enabled: root.connected || root.localsendAvailable
        foreground: root.fg
        accent: root.accent
        onClicked: if (root.service) root.service.pickAndSendFiles()
      }

      ActionTile {
        Layout.fillWidth: true
        iconText: "󰖟"
        label: "Send URL"
        busy: root.busyAction === "url"
        enabled: root.connected
        foreground: root.fg
        accent: root.accent
        onClicked: if (root.service) root.service.sendActiveUrl("")
      }

      ActionTile {
        Layout.fillWidth: true
        iconText: "󰂞"
        label: "Ring Phone"
        busy: root.busyAction === "ring"
        enabled: root.connected
        urgentTone: false
        foreground: root.fg
        accent: root.accent
        onClicked: if (root.service) root.service.ringPhone()
      }

      ActionTile {
        Layout.fillWidth: true
        iconText: "󰉋"
        label: "Browse SFTP"
        busy: root.busyAction === "mount"
        enabled: root.connected
        foreground: root.fg
        accent: root.accent
        onClicked: if (root.service) root.service.mountSftp()
      }

      ActionTile {
        Layout.fillWidth: true
        iconText: "󰐕"
        label: root.pairingDrawerOpen ? "Close Pair" : "Pair Device"
        highlighted: root.pairingDrawerOpen
        enabled: true
        foreground: root.fg
        accent: root.accent
        onClicked: root.pairingDrawerOpen = !root.pairingDrawerOpen
      }
    }

    // --------------------------------------------------- Collapsible Pairing Drawer
    ColumnLayout {
      visible: root.showPairingSection
      Layout.fillWidth: true
      spacing: Style.spacing.md

      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.fg
      }

      RowLayout {
        Layout.fillWidth: true

        PanelSectionHeader {
          Layout.fillWidth: true
          text: "PAIR & MANAGE DEVICES"
          foreground: root.fg
        }

        Button {
          visible: root.activeDevice !== null && root.activeDevice.paired === true
          iconText: "󰌸"
          text: "Unpair"
          fontSize: Style.font.caption
          iconSize: Style.font.iconSmall
          horizontalPadding: Style.spacing.md
          verticalPadding: Style.spacing.xxs
          foreground: Commons.Color.urgent
          accent: Commons.Color.urgent
          onClicked: if (root.service && root.activeDevice) root.service.unpair(String(root.activeDevice.id))
        }
      }

      // Discovered nearby unpaired or incoming pair-request devices
      Repeater {
        model: root.pairingDevices

        delegate: BorderSurface {
          required property var modelData
          Layout.fillWidth: true
          implicitHeight: pairRow.implicitHeight + Style.spacing.md * 2
          radius: Style.cornerRadius
          color: Style.normalFillFor(root.fg, root.accent)
          borderSpec: Border.controlSpec("normal", root.fg, root.accent)

          RowLayout {
            id: pairRow
            anchors.fill: parent
            anchors.margins: Style.spacing.md
            spacing: Style.spacing.md

            Text {
              textFormat: Text.PlainText
              text: modelData.type === "tablet" ? "󰓷" : "󰄜"
              color: root.accent
              font.family: Style.font.family
              font.pixelSize: Style.font.icon
            }

            ColumnLayout {
              Layout.fillWidth: true
              spacing: Style.spacing.xxs

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: String(modelData.name || modelData.id)
                color: root.fg
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
              }

              Text {
                textFormat: Text.PlainText
                text: modelData.pairRequested
                  ? "Incoming pairing request"
                  : (modelData.reachable ? "Nearby on local network" : "Unpaired")
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }

            Button {
              text: modelData.pairRequested ? "Accept" : "Pair"
              iconText: modelData.pairRequested ? "󰄬" : "󰌷"
              bordered: true
              selected: modelData.pairRequested === true
              fontSize: Style.font.bodySmall
              iconSize: Style.font.iconSmall
              foreground: root.fg
              accent: root.accent
              onClicked: {
                if (!root.service) return
                if (modelData.pairRequested) root.service.acceptPair(String(modelData.id))
                else root.service.requestPair(String(modelData.id))
              }
            }
          }
        }
      }

      // Pairing / Setup card (works on iPhone & Android)
      BorderSurface {
        Layout.fillWidth: true
        implicitHeight: hintCol.implicitHeight + Style.spacing.lg * 2
        radius: Style.cornerRadius
        color: Util.alpha(root.accent, 0.08)
        borderSpec: Border.flat(Util.alpha(root.accent, 0.3), 1)

        ColumnLayout {
          id: hintCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.spacing.lg
          spacing: Style.spacing.xs

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: root.backend === "none"
              ? "Install KDE Connect or Valent on Omarchy"
              : "Connect Android or iPhone on the same Wi-Fi"
            color: root.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
            wrapMode: Text.Wrap
          }

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: root.backend === "none"
              ? "Run `sudo pacman -S kdeconnect` (or `valent`), then install KDE Connect on Android (Play Store / F-Droid) or iPhone (App Store)."
              : "Open KDE Connect on Android or iPhone (App Store) while on the same Wi-Fi network, then click Refresh to discover and pair in one click."
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }
        }
      }
    }

    // --------------------------------------------------- Live Phone Notifications
    ColumnLayout {
      visible: root.showNotifications && root.connected
      Layout.fillWidth: true
      spacing: Style.spacing.md

      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.fg
      }

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.spacing.sm

        PanelSectionHeader {
          Layout.fillWidth: true
          text: root.notifications.length > 0
            ? ("PHONE NOTIFICATIONS (" + root.notifications.length + ")")
            : "PHONE NOTIFICATIONS"
          foreground: root.fg
        }

        Text {
          visible: root.autoSyncClipboard
          textFormat: Text.PlainText
          text: "󰅍 Sync On"
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // Empty inbox state
      BorderSurface {
        visible: root.notifications.length === 0
        Layout.fillWidth: true
        implicitHeight: emptyRow.implicitHeight + Style.spacing.lg * 2
        radius: Style.cornerRadius
        color: Style.normalFillFor(root.fg, root.accent)
        borderSpec: Border.controlSpec("normal", root.fg, root.accent)

        RowLayout {
          id: emptyRow
          anchors.fill: parent
          anchors.margins: Style.spacing.lg
          spacing: Style.spacing.md

          Text {
            textFormat: Text.PlainText
            text: "󰂛"
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.icon
          }

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: "All caught up — new SMS, WhatsApp, and Signal messages appear here."
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }
        }
      }

      // Scrollable notifications list
      Flickable {
        visible: root.notifications.length > 0
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(notifListCol.implicitHeight, Style.space(220))
        contentWidth: width
        contentHeight: notifListCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
          id: notifListCol
          width: parent.width
          spacing: Style.spacing.md

          Repeater {
            model: root.notifications

            delegate: NotificationRow {
              required property var modelData
              Layout.fillWidth: true
              notificationId: String(modelData.id || "")
              appName: String(modelData.appName || "Phone")
              title: String(modelData.title || "")
              bodyText: String(modelData.text || "")
              replyId: String(modelData.replyId || "")
              timestamp: String(modelData.time || "")
              foreground: root.fg
              accent: root.accent
              onReplySubmitted: function(notifId, targetReplyId, msg) {
                if (root.service) root.service.replyNotification(targetReplyId || notifId, msg)
              }
              onDismissed: function(notifId) {
                if (root.service) root.service.dismissNotification(notifId)
              }
            }
          }
        }
      }
    }
  }
}
