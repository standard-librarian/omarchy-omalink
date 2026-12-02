import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Live phone notification item with dismiss action and collapsible inline reply.
BorderSurface {
  id: root

  property string notificationId: ""
  property string appName: "Phone"
  property string title: ""
  property string bodyText: ""
  property string replyId: ""
  property string timestamp: ""
  property color foreground: Commons.Color.popups.text
  property color accent: Commons.Color.accent

  property bool replyOpen: false

  signal replySubmitted(string notifId, string targetReplyId, string message)
  signal dismissed(string notifId)

  readonly property bool canReply: replyId !== ""

  implicitWidth: Style.space(320)
  implicitHeight: contentCol.implicitHeight + Style.spacing.lg * 2
  radius: Style.cornerRadius
  color: rowHover.hovered ? Style.hoverFillFor(foreground, accent) : Style.normalFillFor(foreground, accent)
  borderSpec: Border.controlSpec(replyOpen ? "focus" : (rowHover.hovered ? "hover-cursor" : "normal"), foreground, accent)

  Behavior on color {
    ColorAnimation {
      duration: Style.duration(120)
    }
  }

  HoverHandler {
    id: rowHover
  }

  function submitReply() {
    var msg = replyInput.text.trim()
    if (!msg || !canReply) return
    root.replySubmitted(root.notificationId, root.replyId, msg)
    replyInput.text = ""
    root.replyOpen = false
  }

  ColumnLayout {
    id: contentCol
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.margins: Style.spacing.lg
    spacing: Style.spacing.sm

    // Header row: app pill + timestamp + action icons
    RowLayout {
      Layout.fillWidth: true
      spacing: Style.spacing.sm

      BorderSurface {
        radius: Math.max(Style.space(3), Math.round(Style.cornerRadius * 0.6))
        color: Util.alpha(root.accent, 0.16)
        borderSpec: Border.flat(Util.alpha(root.accent, 0.45), 1)
        implicitWidth: appLabel.implicitWidth + Style.spacing.md * 2
        implicitHeight: appLabel.implicitHeight + Style.spacing.xxs * 2

        Text {
          id: appLabel
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: root.appName
          color: root.accent
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }
      }

      Text {
        visible: root.timestamp !== ""
        textFormat: Text.PlainText
        text: root.timestamp
        color: Commons.Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Item { Layout.fillWidth: true }

      Button {
        visible: root.canReply
        iconText: "󰑚"
        tooltipText: root.replyOpen ? "Close reply" : "Quick reply"
        iconSize: Style.font.iconSmall
        horizontalPadding: Style.spacing.sm
        verticalPadding: Style.spacing.xxs
        selected: root.replyOpen
        foreground: root.foreground
        accent: root.accent
        onClicked: {
          root.replyOpen = !root.replyOpen
          if (root.replyOpen) Qt.callLater(function() { replyInput.forceActiveFocus() })
        }
      }

      Button {
        iconText: "󰅖"
        tooltipText: "Dismiss notification"
        iconSize: Style.font.iconSmall
        horizontalPadding: Style.spacing.sm
        verticalPadding: Style.spacing.xxs
        foreground: Commons.Color.muted
        accent: root.accent
        onClicked: root.dismissed(root.notificationId)
      }
    }

    // Notification title
    Text {
      visible: root.title !== ""
      Layout.fillWidth: true
      textFormat: Text.PlainText
      text: root.title
      color: root.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      font.bold: true
      elide: Text.ElideRight
    }

    // Notification message body
    Text {
      visible: root.bodyText !== ""
      Layout.fillWidth: true
      textFormat: Text.PlainText
      text: root.bodyText
      color: Qt.darker(root.foreground, 1.15)
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.Wrap
      maximumLineCount: 3
      elide: Text.ElideRight
    }

    // Collapsible inline quick-reply bar
    Item {
      id: replyDrawer
      Layout.fillWidth: true
      clip: true
      visible: height > 0
      implicitHeight: root.replyOpen ? replyRow.implicitHeight + Style.spacing.xs : 0
      Layout.preferredHeight: implicitHeight

      Behavior on implicitHeight {
        NumberAnimation {
          duration: Style.duration(160)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      RowLayout {
        id: replyRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: Style.spacing.sm

        TextField {
          id: replyInput
          Layout.fillWidth: true
          placeholderText: "Reply via " + root.appName + "…"
          verticalPadding: Style.spacing.sm
          foreground: root.foreground
          accent: root.accent
          onAccepted: root.submitReply()
        }

        Button {
          iconText: "󰒊"
          text: "Send"
          bordered: true
          selected: replyInput.text.trim() !== ""
          foreground: root.foreground
          accent: root.accent
          horizontalPadding: Style.spacing.md
          verticalPadding: Style.spacing.sm
          onClicked: root.submitReply()
        }
      }
    }
  }
}
