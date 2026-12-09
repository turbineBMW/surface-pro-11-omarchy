import QtQuick
import QtQuick.Effects
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

// The screensaver, drawn on the lock surface itself so it can run while the
// session is locked (a terminal screensaver would sit under the lock). Each
// cycle shows the next image from ~/.config/omarchy/branding/screensaver/
// (shuffled, no repeats until all have shown), or the text art from
// screensaver.txt when that folder is empty. The art is revealed with one of
// a few effects, held, faded out, and moved somewhere new each cycle so
// nothing stays put long enough to burn in.
//
// Images are treated as silhouettes: only their alpha is used, painted in the
// theme colors. A file named like "name.color.png" keeps its own colors.
// Any click, wheel or real pointer movement asks to dismiss it; keys reach the
// password field underneath, which wakes the lock the same way.
Item {
  id: root

  property bool active: false
  signal dismissRequested()

  readonly property string artPath: Quickshell.env("HOME") + "/.config/omarchy/branding/screensaver.txt"
  readonly property string imageDir: Quickshell.env("HOME") + "/.config/omarchy/branding/screensaver"
  // The image shown this cycle; empty means the text art.
  property string imageSource: ""
  property var imageBag: []
  readonly property bool showingImage: imageSource !== ""
  readonly property bool imageKeepsColor: /\.colou?r\.[^.\/]+$/i.test(imageSource)
  // Largest box an image is fitted into, as shares of the screen.
  readonly property real imageShareW: 0.4
  readonly property real imageShareH: 0.5
  property string art: "omarchy"
  readonly property string longestLine: {
    var lines = String(art).split("\n")
    var longest = ""
    for (var i = 0; i < lines.length; i++) if (lines[i].length > longest.length) longest = lines[i]
    return longest
  }

  // Art width as a share of the screen.
  readonly property real artShare: 0.5
  readonly property int artPixelSize: metrics.advanceWidth > 0
    ? Math.max(8, Math.min(48, Math.floor(100 * width * artShare / metrics.advanceWidth)))
    : 16

  property int effect: 0
  property int colorIndex: 0
  // Cycle through the theme's 16 terminal colors (color0..color15, as
  // omarchy-theme-color resolves them, so themes with only named colors work
  // too). The backdrop is always black, so colors too dark to see on it are
  // skipped: usually color0, the theme background, in dark themes.
  readonly property real minInkLightness: 0.25
  property var themeColors: []
  // Fallback until the theme colors load: the accent paired with whichever
  // theme text color is lighter.
  readonly property color lightInk: Commons.Color.foreground.hslLightness >= Commons.Color.background.hslLightness
    ? Commons.Color.foreground : Commons.Color.background
  readonly property var palette: themeColors.length >= 2 ? themeColors : [Commons.Color.accent, lightInk]

  function loadThemeColors(out) {
    var byIndex = []
    var lines = String(out || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].match(/^color(\d{1,2})\t(#[0-9A-Fa-f]{6})\s*$/)
      if (m && Number(m[1]) < 16) byIndex[Number(m[1])] = m[2]
    }
    var colors = []
    for (var n = 0; n < 16; n++) {
      if (!byIndex[n]) continue
      var c = Qt.color(byIndex[n])
      if (c.hslLightness >= minInkLightness) colors.push(c)
    }
    themeColors = colors
    if (colorIndex >= palette.length) colorIndex = 0
  }
  property real artOpacity: 0
  property real revealX: 1
  property real revealY: 1
  property real rise: 0
  property real placeX: 0.5
  property real placeY: 0.5

  // Pointer guard: ignore the pointer settling right after the screensaver
  // appears, and require a deliberate move, not sensor jitter.
  property double shownAt: 0
  property real firstX: -1
  property real firstY: -1

  opacity: active ? 1 : 0
  visible: opacity > 0
  Behavior on opacity {
    NumberAnimation { duration: Style.duration(root.active ? 250 : 120); easing.type: Easing.OutCubic }
  }

  onActiveChanged: {
    if (active) {
      // Re-read each time so a theme switch since the last run is picked up.
      themeColorsProc.running = true
      shownAt = Date.now()
      firstX = -1
      firstY = -1
      cycle.stop()
      nextPlacement()
      cycle.start()
    } else {
      cycle.stop()
    }
  }

  // Shuffle-bag pick so every image shows once before any repeats, and the
  // last one of a round is never the first of the next.
  function nextImage() {
    var files = []
    for (var i = 0; i < images.count; i++) files.push(String(images.get(i, "fileUrl")))
    if (files.length === 0) return ""
    var bag = imageBag.filter(function(f) { return files.indexOf(f) >= 0 })
    if (bag.length === 0) {
      bag = files.slice()
      for (var j = bag.length - 1; j > 0; j--) {
        var k = Math.floor(Math.random() * (j + 1))
        var t = bag[j]; bag[j] = bag[k]; bag[k] = t
      }
      if (bag.length > 1 && bag[0] === imageSource) bag.push(bag.shift())
    }
    var pick = bag.shift()
    imageBag = bag
    return pick
  }

  function nextPlacement() {
    imageSource = nextImage()
    effect = (effect + 1) % 3
    colorIndex = (colorIndex + 1) % palette.length
    placeX = 0.15 + 0.7 * Math.random()
    placeY = 0.15 + 0.7 * Math.random()
  }

  function prepareEffect() {
    artOpacity = 0
    revealX = effect === 0 ? 0 : 1
    revealY = effect === 1 ? 0 : 1
    rise = effect === 2 ? 30 : 0
  }

  function pointerMoved(x, y) {
    if (!active || Date.now() - shownAt < 1000) return
    if (firstX < 0) {
      firstX = x
      firstY = y
      return
    }
    if (Math.abs(x - firstX) + Math.abs(y - firstY) > 12) dismissRequested()
  }

  FileView {
    id: artFile
    path: root.artPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      var loaded = String(artFile.text()).replace(/\s+$/, "")
      root.art = loaded.length > 0 ? loaded : "omarchy"
    }
  }

  Process {
    id: themeColorsProc
    command: ["omarchy-theme-color", "--all"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.loadThemeColors(text)
    }
  }

  FolderListModel {
    id: images
    folder: "file://" + root.imageDir
    nameFilters: ["*.png", "*.svg", "*.webp", "*.jpg", "*.jpeg", "*.PNG", "*.SVG", "*.WEBP", "*.JPG", "*.JPEG"]
    showDirs: false
    showHidden: false
    sortField: FolderListModel.Name
  }

  TextMetrics {
    id: metrics
    font.family: Style.font.family
    font.pixelSize: 100
    text: root.longestLine
  }

  Rectangle {
    anchors.fill: parent
    color: "black"
  }

  Item {
    id: artBox
    width: root.showingImage ? artImage.paintedWidth : artText.implicitWidth
    height: root.showingImage ? artImage.paintedHeight : artText.implicitHeight
    x: Math.max(0, root.width - width) * root.placeX
    y: Math.max(0, root.height - height) * root.placeY + root.rise
    opacity: root.artOpacity

    Item {
      width: artBox.width * root.revealX
      height: artBox.height * root.revealY
      clip: true

      // Fixed-size fit box, shifted so the painted image sits at the box's
      // origin; artBox takes the painted size so the reveal starts on art.
      Image {
        id: artImage
        x: -(width - paintedWidth) / 2
        y: -(height - paintedHeight) / 2
        width: root.width * root.imageShareW
        height: root.height * root.imageShareH
        source: root.imageSource
        sourceSize: Qt.size(Math.round(width * Screen.devicePixelRatio), Math.round(height * Screen.devicePixelRatio))
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
        cache: true
        visible: root.showingImage && root.imageKeepsColor
        // Hidden but layered, so the tint below can sample its alpha.
        layer.enabled: root.showingImage && !root.imageKeepsColor
      }

      // Paint the theme color through the image's alpha.
      Rectangle {
        x: artImage.x
        y: artImage.y
        width: artImage.width
        height: artImage.height
        color: root.palette[root.colorIndex]
        visible: root.showingImage && !root.imageKeepsColor
        layer.enabled: visible
        layer.effect: MultiEffect {
          maskEnabled: true
          maskSource: artImage
          maskThresholdMin: 0.5
          maskSpreadAtMin: 1.0
        }
      }

      Text {
        id: artText
        visible: !root.showingImage
        textFormat: Text.PlainText
        text: root.art
        color: root.palette[root.colorIndex]
        font.family: Style.font.family
        font.pixelSize: root.artPixelSize
        lineHeight: 1.0
      }
    }
  }

  // Fixed durations on purpose: this is ambient motion, and the pauses keep
  // the infinite loop from spinning even with animations turned off.
  SequentialAnimation {
    id: cycle
    loops: Animation.Infinite

    ScriptAction { script: root.prepareEffect() }
    ParallelAnimation {
      NumberAnimation { target: root; property: "artOpacity"; to: 1; duration: 900; easing.type: Easing.OutCubic }
      NumberAnimation { target: root; property: "revealX"; to: 1; duration: 2200; easing.type: Easing.OutCubic }
      NumberAnimation { target: root; property: "revealY"; to: 1; duration: 2200; easing.type: Easing.OutCubic }
      NumberAnimation { target: root; property: "rise"; to: 0; duration: 1800; easing.type: Easing.OutCubic }
    }
    PauseAnimation { duration: 9000 }
    NumberAnimation { target: root; property: "artOpacity"; to: 0; duration: 1500; easing.type: Easing.InOutQuad }
    PauseAnimation { duration: 800 }
    ScriptAction { script: root.nextPlacement() }
  }

  MouseArea {
    anchors.fill: parent
    enabled: root.active
    hoverEnabled: true
    acceptedButtons: Qt.AllButtons
    cursorShape: Qt.BlankCursor
    onPressed: root.dismissRequested()
    onWheel: root.dismissRequested()
    onPositionChanged: function(mouse) { root.pointerMoved(mouse.x, mouse.y) }
  }
}
