import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import "Binds.js" as Binds
import "Screens.js" as Screens

// Feeds every screen's cheat sheet. The window itself lives in Panel.qml; this
// service only reads the bindings and owns the pin state the panels share.
//
// A service plugin is the right kind here: there is no bar icon, the window is
// a layer surface of its own, and `ShellIpc` gives it a target to talk to.
Item {
  id: root

  property var shell: null
  property var manifest: null

  // Third-party plugins get a scoped shell API without `shellConfig`, so the
  // options come straight from the file the user already edits.
  readonly property string configPath: {
    var base = Quickshell.env("XDG_CONFIG_HOME")
    if (!base) base = Quickshell.env("HOME") + "/.config"
    return base + "/omarchy/shell.json"
  }

  property var options: ({})
  // Pinning is per screen: with two monitors, pinning one must not take the
  // other one's space. Keyed by Quickshell's screen name.
  property var pinnedScreens: ({})
  // Rows the user marked, per listing, as ids from `Binds.favouriteId`. Stored in
  // the same state file as the pins.
  property var favourites: ({ omarchy: [], tmux: [], nvim: [] })
  // Pins outlive a shell restart. The state file is the record; the config is
  // only read, so `shell.json` stays untouched as the README promises. Reads
  // and writes go through `state-store.py` so symlinks are never followed.
  readonly property string stateBase: {
    var base = Quickshell.env("XDG_STATE_HOME")
    if (!base || base.indexOf("/") !== 0) base = Quickshell.env("HOME") + "/.local/state"
    return base.replace(/\/+$/, "")
  }
  readonly property string stateSubdir: "omarchy"
  readonly property string stateFileName: "keycheat.json"
  // Hard byte caps for command output and persisted state so a runaway helper
  // or oversized file cannot exhaust the shell's memory.
  readonly property int maxListingBytes: 512 * 1024
  readonly property int maxStateBytes: 64 * 1024
  readonly property int maxBorderBytes: 64 * 1024
  // False until the state file has been read, so the config seed written during
  // startup never overwrites what the user pinned in the previous session.
  property bool pinStateLoaded: false
  property bool optionsApplied: false
  property string pendingStateText: ""
  property bool stateWriteQueued: false
  readonly property int panelWidth: root.numberOption("width", 240, 640, 360)
  readonly property real panelOpacity: root.numberOption("opacity", 0.4, 1, 0.94)
  // Which edge the panel uses on every screen. "auto" leaves it to the screen
  // geometry in Screens.js; the other two pin every screen to that edge.
  readonly property string panelSide: root.stringOption("side",
    ["auto", "left", "right"], "auto")
  // How long an unpinned panel waits before sliding away and how wide the strip
  // that reveals it is. `edgeWidth` is in real pixels, so its default follows
  // the theme's spacing scale just as the old hard-coded value did.
  readonly property int panelHideDelay: root.numberOption("hideDelay", 0, 2000, 220)
  readonly property int panelEdgeWidth: root.numberOption("edgeWidth", 2, 40, Style.space(8))

  property var sections: []
  property bool loaded: false
  property bool failed: false
  property bool pendingReload: false

  // Tmux bindings, from Omarchy's own annotated listing: same shape as the
  // Hyprland one, so the panel renders both with the same code.
  property var tmuxSections: []
  property bool tmuxLoaded: false
  property bool tmuxFailed: false
  property bool tmuxPending: false
  readonly property string tmuxConfigPath: {
    var override = Quickshell.env("TMUX_CONF")
    if (override) return override
    var base = Quickshell.env("XDG_CONFIG_HOME")
    if (!base) base = Quickshell.env("HOME") + "/.config"
    return base + "/tmux/tmux.conf"
  }

  // Neovim's mappings. Neovim has no annotated listing command, so the plugin
  // ships a headless dump that runs only on demand when the user opens the
  // Neovim tab (and on `refresh` afterwards), never on shell startup.
  property var nvimSections: []
  property bool nvimInstalled: false
  property bool nvimRequested: false
  property bool nvimLoaded: false
  property bool nvimFailed: false
  property bool nvimPending: false
  // The plugin's own folder, so the service can run the scripts shipped beside
  // it. The registry records it on the manifest for third-party plugins.
  readonly property string pluginDir: {
    var dir = root.manifest && root.manifest.__sourceDir
      ? String(root.manifest.__sourceDir) : ""
    if (dir === "") dir = Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "")
    return dir.replace(/\/$/, "")
  }

  // Window border width from Hyprland, used to line the panel card up with the
  // tiled windows. Read on start and after every config reload.
  property int borderSize: 2

  // Plain copy of the screen geometry, so the layout below re-runs whenever a
  // monitor is plugged in, unplugged or moved.
  readonly property var screenGeometries: {
    var out = []
    for (var i = 0; i < Quickshell.screens.length; i++) {
      var s = Quickshell.screens[i]
      out.push({ name: s.name, x: s.x, y: s.y, width: s.width, height: s.height })
    }
    return out
  }

  // Which edge each screen's panel belongs to, and whether its hidden edge strip
  // exists at all. Only the outside of the desktop reveals on hover, so moving
  // the pointer between two monitors no longer grazes a strip and makes the
  // panel flicker.
  readonly property var screenLayout: Screens.layout(root.screenGeometries, root.panelSide)

  // Bumped by the `search` IPC so the panel on the focused screen reveals
  // itself and puts the cursor in the search field.
  property int searchRequest: 0
  property string searchScreen: ""

  // Bumped when another window becomes active, so a search that holds the
  // keyboard gives it back instead of trapping it.
  property int blurRequest: 0

  // The screen whose panel holds the keyboard for a search, set by the panel
  // itself. Empty when no search is open.
  property string searchingScreen: ""
  // Bumped by `leave` so that panel lets go of the keyboard.
  property int leaveRequest: 0
  property string leaveDirection: ""

  function numberOption(name, min, max, fallback) {
    var value = Number(root.options[name])
    if (!isFinite(value)) return fallback
    return Math.max(min, Math.min(max, value))
  }

  // Allowed values only: a typo falls back to the default instead of leaving
  // the panel with an edge it cannot anchor to.
  function stringOption(name, allowed, fallback) {
    var value = String(root.options[name] || "").toLowerCase()
    return allowed.indexOf(value) === -1 ? fallback : value
  }

  function applyOptions(raw) {
    var parsed = null
    try {
      parsed = JSON.parse(String(raw || ""))
    } catch (error) {
      parsed = null
    }
    var keycheat = parsed && parsed.keycheat && typeof parsed.keycheat === "object"
      ? parsed.keycheat : ({})
    root.options = keycheat

    // The configured pin only seeds the session; pinning from the panel or IPC
    // afterwards must not be undone by the next config save.
    if (!root.optionsApplied) {
      root.optionsApplied = true
      root.setPinnedAll(keycheat.pinned === true)
    }
  }

  // The compositor's bindings. Hyprland reloads on every binding edit, so this
  // runs on `configreloaded`; the tmux listing has its own trigger below.
  function reload() {
    if (bindsProcess.running) {
      pendingReload = true
      return
    }
    bindsProcess.resetRun()
    bindsProcess.running = true
  }

  // Tmux bindings change when the user edits their config, not when Hyprland
  // reloads, so this has its own trigger. Parsing sources the user's tmux.conf
  // in a throwaway server, so it only runs when that file (or the user) asks.
  function reloadTmux() {
    if (tmuxProcess.running) {
      tmuxPending = true
      return
    }
    tmuxProcess.resetRun()
    tmuxProcess.running = true
  }

  // Neovim's dump starts a headless instance with the user's config, so it runs
  // only when the user opens the Neovim tab (or explicitly refreshes after
  // opening it), never at shell startup.
  function ensureNvimLoaded() {
    if (!root.nvimInstalled) return
    root.nvimRequested = true
    if (root.nvimLoaded || root.nvimFailed || nvimProcess.running) return
    root.reloadNvim()
  }

  function reloadNvim() {
    if (!root.nvimInstalled) return
    root.nvimRequested = true
    if (nvimProcess.running) {
      nvimPending = true
      return
    }
    root.nvimFailed = false
    nvimProcess.resetRun()
    nvimProcess.running = true
  }

  // Called when a panel is revealed, so a listing that failed earlier (a shell
  // that started before Hyprland was ready, a transient error) is read again
  // on first use rather than staying empty. Neovim is only loaded if the user
  // is on the Neovim tab.
  function ensureLoaded(tab) {
    if (!root.loaded) root.reload()
    if (!root.tmuxLoaded) root.reloadTmux()
    if (tab === "nvim") root.ensureNvimLoaded()
  }

  // Clipboard writes go through bash because `wl-copy` stays alive until the
  // selection is replaced; `execDetached` leaves it detached from the shell.
  // Passing the text as `$1` keeps untrusted binding text out of shell syntax.
  function copy(text) {
    var value = String(text || "")
    if (value === "") return
    Quickshell.execDetached(["bash", "-c", 'printf %s "$1" | wl-copy', "bash", value])
  }

  // Pinning is per screen: pinning the panel on one monitor must not take the
  // other monitor's space. Keyed by Quickshell's screen name.
  function isPinned(screenName) {
    return root.pinnedScreens[String(screenName || "")] === true
  }

  function setPinnedFor(screenName, value) {
    var name = String(screenName || "")
    if (name === "") return
    var next = Object.assign({}, root.pinnedScreens)
    if (value === true) next[name] = true
    else delete next[name]
    root.pinnedScreens = next
    root.saveState()
  }

  function toggleFor(screenName) {
    root.setPinnedFor(screenName, !root.isPinned(screenName))
  }

  function setPinnedAll(value) {
    if (value !== true) {
      root.pinnedScreens = ({})
      root.saveState()
      return
    }
    var next = {}
    for (var i = 0; i < Quickshell.screens.length; i++) {
      var name = String(Quickshell.screens[i].name || "")
      if (name !== "") next[name] = true
    }
    root.pinnedScreens = next
    root.saveState()
  }

  // The config's `pinned` only seeds the first run: once the state file has a
  // `screens` list it wins, including an empty one, so unpinning everything
  // sticks instead of being undone by `pinned: true`. A file written before the
  // favourites existed has no `version` and loads as the same pins with none.
  function restoreState(raw) {
    var state = Binds.readState(raw)
    if (state.screens !== null) {
      var next = {}
      for (var i = 0; i < state.screens.length; i++) next[state.screens[i]] = true
      root.pinnedScreens = next
    }
    root.favourites = state.favourites
    root.pinStateLoaded = true
    root.pruneFavourites("omarchy")
    root.pruneFavourites("tmux")
    root.pruneFavourites("nvim")
  }

  function saveState() {
    // Before the file is read, the only state is the config seed; writing it
    // would replace the previous session's pins and favourites.
    if (!root.pinStateLoaded) return
    root.pendingStateText = Binds.writeState(Object.keys(root.pinnedScreens), root.favourites)
    if (stateWriteProcess.running) {
      root.stateWriteQueued = true
      return
    }
    root.startStateWrite()
  }

  function startStateWrite() {
    if (root.pendingStateText === "") return
    stateWriteProcess.activePayload = root.pendingStateText
    root.pendingStateText = ""
    root.stateWriteQueued = false
    stateWriteProcess.running = true
  }

  function sectionsFor(tab) {
    if (tab === "tmux") return root.tmuxSections
    if (tab === "nvim") return root.nvimSections
    return root.sections
  }

  // The panel only sends the intent; the service owns the file, like the pins.
  function toggleFavourite(tab, bind) {
    var name = tab === "tmux" ? "tmux" : tab === "nvim" ? "nvim" : "omarchy"
    var next = Object.assign({}, root.favourites)
    next[name] = Binds.toggleFavourite(next[name], root.sectionsFor(name), bind)
    root.favourites = next
    root.saveState()
  }

  // Forget favourites whose bind is gone, but only from a listing that has rows
  // and once the file has been read: a failed or still-running read must not
  // wipe what the user marked.
  function pruneFavourites(tab) {
    if (!root.pinStateLoaded) return
    var sections = root.sectionsFor(tab)
    if (Binds.count(sections) === 0) return
    var current = root.favourites[tab] || []
    var kept = Binds.pruneFavourites(current, sections)
    if (kept.length === current.length) return
    var next = Object.assign({}, root.favourites)
    next[tab] = kept
    root.favourites = next
    root.saveState()
  }

  // The IPC commands act on the screen the pointer/keyboard is on, which is the
  // one the user means when they run them from a terminal in that workspace.
  function focusedScreenName() {
    return Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
  }

  function requestSearch() {
    var name = root.focusedScreenName()
    if (name === "") return
    root.searchScreen = name
    root.searchRequest += 1
  }

  // A SUPER + arrow must still move focus away while the search field holds the
  // keyboard. Hyprland refuses focus changes while a layer surface has it with
  // `Exclusive`, so the panel lets go first and the move is dispatched once the
  // compositor has seen that. With no search open there is nothing to release:
  // the bind the user already has moves focus on its own.
  function leave(direction) {
    var dir = String(direction || "").toLowerCase()
    if (["left", "right", "up", "down"].indexOf(dir) === -1) return
    if (root.searchingScreen === "") return
    root.leaveDirection = dir
    root.leaveRequest += 1
    // The panel reports the release through `searchingScreen`; this only covers
    // a panel that never lets go.
    leaveFallback.restart()
  }

  // Dispatching before the panel has given the keyboard back is what Hyprland
  // refuses, so the move waits for the panel's own signal instead of a guessed
  // delay. The panel clears `searchingScreen` as it releases.
  function flushLeave() {
    var dir = root.leaveDirection
    if (dir === "") return
    root.leaveDirection = ""
    leaveRelease.stop()
    leaveFallback.stop()
    Hyprland.dispatch('hl.dsp.focus({ direction = "' + dir + '" })')
  }

  onSearchingScreenChanged: {
    if (root.searchingScreen !== "" || root.leaveDirection === "") return
    leaveRelease.restart()
  }

  // One frame for the layer surface's commit to reach the compositor before the
  // dispatch that depends on it.
  Timer {
    id: leaveRelease
    interval: 40
    onTriggered: root.flushLeave()
  }

  Timer {
    id: leaveFallback
    interval: 250
    onTriggered: root.flushLeave()
  }

  FileView {
    id: configFile
    path: root.configPath
    watchChanges: true
    blockLoading: true
    printErrors: false
    onLoaded: root.applyOptions(text())
    // `fileChanged` does not re-read the file: `text()` would still return the
    // old content. `reload()` reads it again and `onLoaded` applies it.
    onFileChanged: reload()
  }

  // Symlink-safe state reader and atomic writer. Refuses symlinks along the
  // managed directory chain and on the state file itself.
  Process {
    id: stateReadProcess
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: -1
    property int lastExitStatus: -1
    property string collectedStdout: ""

    function resetRun() {
      streamDone = false
      processExited = false
      lastExitCode = -1
      lastExitStatus = -1
      collectedStdout = ""
    }

    function maybeFinish() {
      if (!streamDone || !processExited) return
      var ok = lastExitCode === 0 && lastExitStatus === 0
        && collectedStdout.length <= root.maxStateBytes
      if (ok) root.restoreState(collectedStdout)
      collectedStdout = ""
    }

    command: [
      "python3", root.pluginDir + "/state-store.py", "read",
      root.stateBase, root.stateSubdir, root.stateFileName
    ]

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        stateReadProcess.collectedStdout = text
        stateReadProcess.streamDone = true
        stateReadProcess.maybeFinish()
      }
    }

    onExited: function(exitCode, exitStatus) {
      stateReadProcess.lastExitCode = exitCode
      stateReadProcess.lastExitStatus = exitStatus
      stateReadProcess.processExited = true
      stateReadProcess.maybeFinish()
    }
  }

  Process {
    id: stateWriteProcess
    property string activePayload: ""

    stdinEnabled: true
    command: [
      "python3", root.pluginDir + "/state-store.py", "write",
      root.stateBase, root.stateSubdir, root.stateFileName
    ]

    onRunningChanged: {
      if (!running || activePayload === "") return
      var line = JSON.stringify(activePayload) + "\n"
      activePayload = ""
      stateWriteProcess.write(line)
    }

    onExited: {
      if (!root.stateWriteQueued && root.pendingStateText === "") return
      root.stateWriteQueued = false
      Qt.callLater(root.startStateWrite)
    }
  }

  Process {
    id: bindsProcess
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: -1
    property int lastExitStatus: -1
    property string collectedStdout: ""

    function resetRun() {
      streamDone = false
      processExited = false
      lastExitCode = -1
      lastExitStatus = -1
      collectedStdout = ""
    }

    function maybeFinish() {
      if (!streamDone || !processExited) return
      var ok = lastExitCode === 0 && lastExitStatus === 0
        && collectedStdout.length <= root.maxListingBytes
      if (ok) {
        var entries = Binds.parse(collectedStdout)
        root.sections = Binds.group(entries)
        root.loaded = entries.length > 0
        root.failed = entries.length === 0
        if (entries.length > 0) root.pruneFavourites("omarchy")
      } else if (!root.loaded) {
        root.failed = true
      }
      collectedStdout = ""
      if (!root.pendingReload) return
      root.pendingReload = false
      Qt.callLater(root.reload)
    }

    command: [
      "python3", root.pluginDir + "/bounded-run.py",
      "--max-bytes", String(root.maxListingBytes),
      "--timeout", "15",
      "--", "omarchy", "menu", "keybindings", "--print"
    ]

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        bindsProcess.collectedStdout = text
        bindsProcess.streamDone = true
        bindsProcess.maybeFinish()
      }
    }

    // Deferred: the process still reports running while it signals exit.
    onExited: function(exitCode, exitStatus) {
      bindsProcess.lastExitCode = exitCode
      bindsProcess.lastExitStatus = exitStatus
      bindsProcess.processExited = true
      bindsProcess.maybeFinish()
    }
  }

  // Tmux runs its own config parse, so watching the file is what keeps this
  // fresh; Hyprland's reloads say nothing about it.
  FileView {
    path: root.tmuxConfigPath
    watchChanges: true
    blockLoading: true
    printErrors: false
    onFileChanged: root.reloadTmux()
  }

  Process {
    id: tmuxProcess
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: -1
    property int lastExitStatus: -1
    property string collectedStdout: ""

    function resetRun() {
      streamDone = false
      processExited = false
      lastExitCode = -1
      lastExitStatus = -1
      collectedStdout = ""
    }

    function maybeFinish() {
      if (!streamDone || !processExited) return
      var ok = lastExitCode === 0 && lastExitStatus === 0
        && collectedStdout.length <= root.maxListingBytes
      if (ok) {
        var entries = Binds.parseTmux(collectedStdout)
        root.tmuxSections = Binds.groupTmux(entries)
        root.tmuxLoaded = entries.length > 0
        root.tmuxFailed = entries.length === 0
        if (entries.length > 0) root.pruneFavourites("tmux")
      } else if (!root.tmuxLoaded) {
        root.tmuxFailed = true
      }
      collectedStdout = ""
      if (!root.tmuxPending) return
      root.tmuxPending = false
      Qt.callLater(root.reloadTmux)
    }

    command: [
      "python3", root.pluginDir + "/bounded-run.py",
      "--max-bytes", String(root.maxListingBytes),
      "--timeout", "15",
      "--", "omarchy-menu-tmux-keybindings", "--print"
    ]

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        tmuxProcess.collectedStdout = text
        tmuxProcess.streamDone = true
        tmuxProcess.maybeFinish()
      }
    }

    onExited: function(exitCode, exitStatus) {
      tmuxProcess.lastExitCode = exitCode
      tmuxProcess.lastExitStatus = exitStatus
      tmuxProcess.processExited = true
      tmuxProcess.maybeFinish()
    }
  }

  // Checks only whether `nvim` is installed on PATH, without launching Neovim
  // or running the user's editor config at shell startup.
  Process {
    id: nvimProbeProcess
    command: ["bash", "-c", "command -v nvim >/dev/null 2>&1"]
    onExited: function(exitCode, exitStatus) {
      root.nvimInstalled = exitCode === 0 && exitStatus === 0
    }
  }

  // Neovim's own listing, produced by the script beside this file. Runs only
  // after the user requests the Neovim tab.
  Process {
    id: nvimProcess
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: -1
    property int lastExitStatus: -1
    property string collectedStdout: ""

    function resetRun() {
      streamDone = false
      processExited = false
      lastExitCode = -1
      lastExitStatus = -1
      collectedStdout = ""
    }

    function maybeFinish() {
      if (!streamDone || !processExited) return
      var ok = lastExitCode === 0 && lastExitStatus === 0
        && collectedStdout.length <= root.maxListingBytes
      if (ok) {
        var entries = Binds.parseNvim(collectedStdout)
        root.nvimSections = Binds.groupNvim(entries)
        root.nvimLoaded = entries.length > 0
        root.nvimFailed = entries.length === 0
        if (entries.length > 0) root.pruneFavourites("nvim")
      } else if (!root.nvimLoaded) {
        root.nvimFailed = true
      }
      collectedStdout = ""
      if (!root.nvimPending) return
      root.nvimPending = false
      Qt.callLater(root.reloadNvim)
    }

    command: [
      "python3", root.pluginDir + "/bounded-run.py",
      "--max-bytes", String(root.maxListingBytes),
      "--timeout", "20",
      "--", "bash", root.pluginDir + "/nvim-keybindings.sh"
    ]

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        nvimProcess.collectedStdout = text
        nvimProcess.streamDone = true
        nvimProcess.maybeFinish()
      }
    }

    onExited: function(exitCode, exitStatus) {
      nvimProcess.lastExitCode = exitCode
      nvimProcess.lastExitStatus = exitStatus
      nvimProcess.processExited = true
      nvimProcess.maybeFinish()
    }
  }

  // Address of the window Hyprland last reported as active. Hyprland repeats
  // `activewindow` when the active window only changes its title, so the
  // address is what tells a real focus change apart.
  property string activeWindowAddress: ""

  // Every binding change reloads Hyprland, so this is the one signal that
  // covers edits to bindings.lua as well as binds added by an app.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = String(event ? event.name : "")
      if (name === "activewindowv2") {
        var address = String(event.data || "")
        if (address === root.activeWindowAddress) return
        root.activeWindowAddress = address
        // Focus already moved on its own (e.g. while the panel was on OnDemand);
        // drop any pending leave dispatch so SUPER + arrow does not move twice.
        root.leaveDirection = ""
        leaveRelease.stop()
        leaveFallback.stop()
        root.blurRequest += 1
        return
      }
      if (name !== "configreloaded") return
      root.reload()
      root.reloadBorder()
    }
  }

  function reloadBorder() {
    if (borderProcess.running) return
    borderProcess.resetRun()
    borderProcess.running = true
  }

  Process {
    id: borderProcess
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: -1
    property int lastExitStatus: -1
    property string collectedStdout: ""

    function resetRun() {
      streamDone = false
      processExited = false
      lastExitCode = -1
      lastExitStatus = -1
      collectedStdout = ""
    }

    function maybeFinish() {
      if (!streamDone || !processExited) return
      if (lastExitCode === 0 && lastExitStatus === 0
          && collectedStdout.length <= root.maxBorderBytes) {
        try {
          var value = Number(JSON.parse(collectedStdout).int)
          if (isFinite(value) && value >= 0) root.borderSize = Math.round(value)
        } catch (error) {
          // hyprctl missing / Hyprland not running — keep the previous value.
        }
      }
      collectedStdout = ""
    }

    command: [
      "python3", root.pluginDir + "/bounded-run.py",
      "--max-bytes", String(root.maxBorderBytes),
      "--timeout", "5",
      "--", "hyprctl", "-j", "getoption", "general:border_size"
    ]

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        borderProcess.collectedStdout = text
        borderProcess.streamDone = true
        borderProcess.maybeFinish()
      }
    }

    onExited: function(exitCode, exitStatus) {
      borderProcess.lastExitCode = exitCode
      borderProcess.lastExitStatus = exitStatus
      borderProcess.processExited = true
      borderProcess.maybeFinish()
    }
  }

  ShellIpc {
    target: "jr.keycheat"

    function toggle(): void { root.toggleFor(root.focusedScreenName()) }
    function pin(): void { root.setPinnedFor(root.focusedScreenName(), true) }
    function unpin(): void { root.setPinnedFor(root.focusedScreenName(), false) }
    function pinAll(): void { root.setPinnedAll(true) }
    function unpinAll(): void { root.setPinnedAll(false) }
    function search(): void { root.requestSearch() }
    function leave(direction: string): void { root.leave(direction) }
    function refresh(): void {
      root.reload()
      root.reloadTmux()
      if (root.nvimRequested) root.reloadNvim()
      else if (!root.nvimInstalled && !nvimProbeProcess.running) nvimProbeProcess.running = true
    }
  }

  Variants {
    id: panels
    model: Quickshell.screens

    delegate: Component {
      Panel {
        required property var modelData

        screen: modelData
        plugin: root
      }
    }
  }

  Component.onCompleted: {
    root.applyOptions(configFile.text())
    // After the config seed, so the previous session's pins win once loaded.
    stateReadProcess.resetRun()
    stateReadProcess.running = true
    root.reload()
    root.reloadTmux()
    nvimProbeProcess.running = true
    root.reloadBorder()
  }
}
