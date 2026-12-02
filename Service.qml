import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

// Background OmaLink continuity service bridging KDE Connect, Valent, and
// LocalSend via scripts/link-dbus.py. Runs event-driven DBus monitoring with
// near-zero idle CPU when the panel is closed.
Item {
  id: root
  visible: false

  property var shell: null
  property var manifest: null
  property string omarchyPath: ""

  readonly property string pluginDir: (manifest && manifest.__sourceDir)
    ? manifest.__sourceDir
    : Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, "")
  readonly property string bridgeScript: pluginDir + "/scripts/link-dbus.py"

  // Reactive device & continuity state
  property string backend: "none"
  property var backendsAvailable: []
  property bool localsendAvailable: false
  property var devices: []
  property var pairingDevices: []
  property string activeDeviceId: ""
  property var activeDevice: null
  property var notifications: []
  property var transferState: ({ active: false, progress: 0, filename: "" })
  property string lastStatusMessage: ""
  property bool lastStatusError: false
  property bool busy: false
  property string busyAction: ""

  // View-driven flags (set by BarWidget)
  property bool panelOpen: false
  property bool autoSyncClipboard: true
  property bool showNotifications: true

  // Derived helpers
  readonly property bool connected: !!(activeDevice && activeDevice.paired === true && activeDevice.reachable === true)
  readonly property int batteryLevel: activeDevice && activeDevice.battery !== undefined ? Number(activeDevice.battery) : -1
  readonly property bool batteryCharging: !!(activeDevice && activeDevice.charging === true)
  readonly property int unreadCount: showNotifications && Array.isArray(notifications) ? notifications.length : 0

  property bool _refreshPending: false
  property var _actionQueue: []
  property string _currentActionKind: ""

  // ------------------------------------------------------------------ IPC

  ShellIpc {
    target: "standard-librarian.omalink"

    function refresh() {
      root.refresh()
      return "ok"
    }

    function ring() {
      root.ringPhone()
      return "ok"
    }

    function sendClipboard() {
      root.sendClipboard()
      return "ok"
    }

    function sendFile(path) {
      var trimmed = String(path || "").trim()
      if (!trimmed) return "error: missing file path"
      root.sendFiles([trimmed])
      return "ok"
    }

    function sendUrl(url) {
      root.sendActiveUrl(String(url || "").trim())
      return "ok"
    }
  }

  // -------------------------------------------------------- public methods

  function setPanelOpen(isOpen) {
    var next = !!isOpen
    if (panelOpen === next) return
    panelOpen = next
    if (panelOpen) refresh()
  }

  function setStatusFeedback(message, isError) {
    lastStatusMessage = String(message || "")
    lastStatusError = !!isError
    if (lastStatusMessage !== "") statusClearTimer.restart()
  }

  function refresh() {
    if (statusProcess.running) {
      _refreshPending = true
      return
    }
    var cmd = ["python3", bridgeScript, "status"]
    if (activeDeviceId !== "") {
      cmd.push("--device", activeDeviceId)
    }
    statusProcess.command = cmd
    statusProcess.running = true
  }

  function selectDevice(id) {
    var nextId = String(id || "").trim()
    if (!nextId || nextId === activeDeviceId) return
    activeDeviceId = nextId
    for (var i = 0; i < devices.length; i++) {
      if (devices[i] && String(devices[i].id) === nextId) {
        activeDevice = devices[i]
        break
      }
    }
    refresh()
  }

  function sendClipboard() {
    if (!activeDeviceId) {
      setStatusFeedback("No paired phone connected", true)
      return
    }
    enqueueAction("clipboard", ["send-clipboard", activeDeviceId])
  }

  function sendFiles(paths) {
    var list = []
    if (Array.isArray(paths)) {
      for (var i = 0; i < paths.length; i++) {
        var p = String(paths[i] || "").trim()
        if (p !== "") list.push(p)
      }
    } else if (typeof paths === "string" && paths.trim() !== "") {
      list.push(paths.trim())
    }
    if (list.length === 0) {
      setStatusFeedback("No files selected", true)
      return
    }

    var firstName = list[0].split("/").pop() || "file"
    try { firstName = decodeURIComponent(firstName) } catch (e) {}
    transferState = {
      active: true,
      progress: 0.25,
      filename: list.length === 1 ? firstName : (list.length + " files")
    }
    transferPulseTimer.restart()

    var args = ["send-files", activeDeviceId || ""]
    for (var j = 0; j < list.length; j++) args.push(list[j])
    enqueueAction("files", args)
  }

  function pickAndSendFiles() {
    enqueueAction("files", ["pick-and-send-files", activeDeviceId || ""])
  }

  function sendActiveUrl(optionalUrl) {
    if (!activeDeviceId) {
      setStatusFeedback("No paired phone connected", true)
      return
    }
    var args = ["send-url", activeDeviceId]
    var u = String(optionalUrl || "").trim()
    if (u !== "") args.push(u)
    enqueueAction("url", args)
  }

  function ringPhone() {
    if (!activeDeviceId) {
      setStatusFeedback("No paired phone connected", true)
      return
    }
    enqueueAction("ring", ["ring", activeDeviceId])
  }

  function mountSftp() {
    if (!activeDeviceId) {
      setStatusFeedback("No paired phone connected", true)
      return
    }
    enqueueAction("mount", ["mount", activeDeviceId])
  }

  function replyNotification(notifId, replyText) {
    var text = String(replyText || "").trim()
    if (!activeDeviceId || !text) return
    var replyId = String(notifId || "").trim()
    // Allow passing either notification.id or notification.replyId
    for (var i = 0; i < notifications.length; i++) {
      var n = notifications[i]
      if (n && String(n.id) === replyId && n.replyId) {
        replyId = String(n.replyId)
        break
      }
    }
    if (!replyId) {
      setStatusFeedback("Notification cannot be replied to", true)
      return
    }
    enqueueAction("reply", ["reply", activeDeviceId, replyId, text])
  }

  function dismissNotification(notifId) {
    var nid = String(notifId || "").trim()
    if (!activeDeviceId || !nid) return
    // Optimistically remove for instant UI feedback
    var remaining = []
    for (var i = 0; i < notifications.length; i++) {
      if (notifications[i] && String(notifications[i].id) !== nid) {
        remaining.push(notifications[i])
      }
    }
    notifications = remaining
    enqueueAction("dismiss", ["dismiss", activeDeviceId, nid])
  }

  function requestPair(id) {
    var targetId = String(id || "").trim()
    if (!targetId) return
    enqueueAction("pair", ["pair", targetId])
  }

  function acceptPair(id) {
    var targetId = String(id || "").trim()
    if (!targetId) return
    enqueueAction("pair", ["accept-pair", targetId])
  }

  function unpair(id) {
    var targetId = String(id || activeDeviceId || "").trim()
    if (!targetId) return
    enqueueAction("unpair", ["unpair", targetId])
  }

  // ------------------------------------------------------- action pipeline

  function enqueueAction(kind, subArgs) {
    _actionQueue.push({ kind: kind, args: subArgs })
    _drainActionQueue()
  }

  function _drainActionQueue() {
    if (actionProcess.running || _actionQueue.length === 0) return
    var next = _actionQueue.shift()
    _currentActionKind = next.kind
    busy = true
    busyAction = next.kind
    actionProcess.command = ["python3", bridgeScript].concat(next.args)
    actionProcess.running = true
  }

  function _applyStatusPayload(raw) {
    var text = String(raw || "").trim()
    if (!text) return
    try {
      var data = JSON.parse(text)
      backend = String(data.backend || "none")
      backendsAvailable = Array.isArray(data.backendsAvailable) ? data.backendsAvailable : []
      localsendAvailable = data.localsendAvailable === true
      devices = Array.isArray(data.devices) ? data.devices : []
      pairingDevices = Array.isArray(data.pairingDevices) ? data.pairingDevices : []
      activeDeviceId = String(data.activeDeviceId || "")
      activeDevice = data.activeDevice || null
      notifications = Array.isArray(data.notifications) ? data.notifications : []

      if (backend !== "none" && !dbusWatcher.running) {
        dbusWatcher.running = true
      }
    } catch (e) {
      console.warn("omalink: failed to parse status payload", e)
    }
  }

  function _handleActionResult(raw, exitCode) {
    var parsed = null
    try {
      parsed = JSON.parse(String(raw || "").trim())
    } catch (e) {
      parsed = null
    }

    var wasFiles = _currentActionKind === "files"
    if (wasFiles) {
      transferPulseTimer.stop()
      if (parsed && parsed.ok && !parsed.cancelled) {
        transferState = {
          active: true,
          progress: 1.0,
          filename: String(parsed.filename || transferState.filename || "file")
        }
        transferResetTimer.restart()
      } else {
        transferState = { active: false, progress: 0, filename: "" }
      }
    }

    if (parsed && parsed.cancelled) {
      // User cancelled file dialog — no status noise needed
    } else if (parsed && parsed.message) {
      setStatusFeedback(parsed.message, !parsed.ok)
    } else if (exitCode !== 0) {
      setStatusFeedback("Action failed — check phone connection", true)
    }

    if (_currentActionKind === "pair" || _currentActionKind === "unpair" || _currentActionKind === "reply" || _currentActionKind === "dismiss") {
      refreshDebounceTimer.restart()
    }
  }

  // ------------------------------------------------------------- processes

  Process {
    id: statusProcess
    running: false

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root._applyStatusPayload(text)
    }

    onExited: {
      if (root._refreshPending) {
        root._refreshPending = false
        Qt.callLater(root.refresh)
      }
    }
  }

  Process {
    id: actionProcess
    running: false
    property string _lastOut: ""

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: actionProcess._lastOut = text
    }

    onExited: function(exitCode) {
      root._handleActionResult(actionProcess._lastOut, exitCode)
      actionProcess._lastOut = ""
      root._currentActionKind = ""
      if (root._actionQueue.length === 0) {
        root.busy = false
        root.busyAction = ""
      } else {
        Qt.callLater(root._drainActionQueue)
      }
    }
  }

  // Event-driven DBus signal monitor (blocks inside gdbus monitor -> 0% idle CPU)
  Process {
    id: dbusWatcher
    running: false
    command: ["python3", root.bridgeScript, "watch"]

    stdout: SplitParser {
      onRead: function(line) {
        if (String(line || "").trim() !== "") {
          refreshDebounceTimer.restart()
        }
      }
    }
  }

  // ---------------------------------------------------------------- timers

  Timer {
    id: refreshDebounceTimer
    interval: 450
    repeat: false
    onTriggered: root.refresh()
  }

  // Infrequent safety-net poll: 60s when idle/closed, 12s while panel is open
  Timer {
    id: fallbackPollTimer
    interval: root.panelOpen ? 12000 : 60000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }

  // Smooth incremental transfer progress feedback only during active file send
  Timer {
    id: transferPulseTimer
    interval: 250
    repeat: true
    running: false
    onTriggered: {
      if (!root.transferState || !root.transferState.active) {
        stop()
        return
      }
      var nextProgress = Math.min(0.92, Number(root.transferState.progress || 0.2) + 0.08)
      root.transferState = {
        active: true,
        progress: nextProgress,
        filename: root.transferState.filename
      }
    }
  }

  Timer {
    id: transferResetTimer
    interval: 1600
    repeat: false
    onTriggered: root.transferState = { active: false, progress: 0, filename: "" }
  }

  Timer {
    id: statusClearTimer
    interval: 4500
    repeat: false
    onTriggered: {
      root.lastStatusMessage = ""
      root.lastStatusError = false
    }
  }

  Component.onCompleted: {
    refresh()
  }
}
