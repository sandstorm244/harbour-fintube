import QtQuick 2.0
import Sailfish.Silica 1.0
import QtMultimedia 5.6
import "../logic.js" as Logic

// Plays a downloaded local file — no yt-dlp, no proxy, since the file is a plain container.
// A downloaded VIDEO borrows the app's shared C++ player (app.gplayer) as VideoPage does: hardware
// decoding, the equalizer/boost, speed, and the same seeking, with a single muxed file:// source
// (the player skips its network buffering for local files). Downloaded AUDIO, and any video the
// C++ player fails on, play through QtMultimedia instead: the C++ muxed pipeline waits for a video
// track an .m4a doesn't have. Reuses TransportControls and the now-playing/cover plumbing.
Page {
    id: page
    allowedOrientations: Orientation.All
    showNavigationIndicator: false   // hide the back-swipe edge glow, as in the online player

    // The downloads.json entry: {id, title, kind, path} and, on newer ones, thumb, channel,
    // channel_id, channel_url, description, duration, chapters (engine _download_meta).
    property var entry: ({})
    readonly property string title: page.entry.title || ""
    readonly property string path: page.entry.path || ""          // local file path
    readonly property string kind: page.entry.kind || "video"     // "audio" | "video"
    readonly property string channel: page.entry.channel || ""
    readonly property string channelRef: page.entry.channel_url || page.entry.channel_id || ""
    readonly property string description: page.entry.description || ""
    readonly property var chapters: page.entry.chapters || []
    property string errorText: ""

    property bool landscape: page.orientation === Orientation.Landscape
                             || page.orientation === Orientation.LandscapeInverted
    property bool controlsShown: true

    // Portrait-only drop below the physical camera cutout (OS geometry), matching the online player.
    // Guarded — Screen.hasCutouts / Screen.topCutout only exist on newer Silica.
    property real notchOffset: (typeof Screen !== "undefined" && Screen.hasCutouts && Screen.topCutout)
                               ? (Screen.topCutout.y + Screen.topCutout.height)
                               : 0

    // Which engine plays this file: the shared C++ player for video (useGst), QtMultimedia for
    // audio and as the fallback when the C++ player reports an error.
    readonly property var gplayer: app.gplayer
    property bool useGst: page.kind === "video"
    // Does THIS page hold the shared player right now (it's reparented into our videoSurface)?
    // As in VideoPage, every gplayer call is gated on it, so a page that lost the player to a
    // newer one never touches that page's playback.
    readonly property bool holdsPlayer: gplayer.parent === videoSurface
    readonly property bool gstActive: page.useGst && page.holdsPlayer

    property int positionMs: page.gstActive ? gplayer.position : mediaPlayer.position
    property int durationMs: page.gstActive ? gplayer.duration : mediaPlayer.duration
    property bool isPlaying: page.gstActive ? gplayer.playing
                                            : mediaPlayer.playbackState === MediaPlayer.PlayingState

    function togglePlay() {
        if (page.gstActive)
            gplayer.playing ? gplayer.pause() : gplayer.play()
        else if (mediaPlayer.playbackState === MediaPlayer.PlayingState)
            mediaPlayer.pause()
        else
            mediaPlayer.play()
    }
    function seekTo(ms) {
        if (page.gstActive)
            gplayer.seek(ms)
        else
            mediaPlayer.seek(ms)
    }

    // Borrow the shared player and start the file on it. claimNowPlaying() has already asked the
    // previous owner (an online video, or its background audio) to stop.
    function startGst() {
        gplayer.stop()                        // a parked-but-kept pipeline must not be reused
        gplayer.anchors.fill = undefined      // drop the old-parent anchor before reparenting
        gplayer.parent = videoSurface
        gplayer.anchors.fill = videoSurface
        gplayer.visible = true
        gplayer.setVideoActive(true)
        app.bgAudioActive = false
        gplayer.userAgent = ""
        // Exts before URLs (buildPipeline reads them); a muxed source carries none.
        gplayer.videoExt = ""
        gplayer.audioExt = ""
        gplayer.audioUrl = ""
        gplayer.videoUrl = "file://" + page.path
        gplayer.rate = app.backend.playbackRate || 1.0
        gplayer.play()
    }
    // The C++ player gave up on this file: hand it to QtMultimedia, from where it was.
    function fallBackToQtMultimedia(message) {
        console.log("FinTube: local file on the C++ player failed (" + message
                    + ") — playing it with QtMultimedia")
        var at = gplayer.position
        gplayer.stop()
        app.parkPlayer()
        page.useGst = false
        mediaPlayer.play()
        if (at > 0)
            mediaPlayer.seek(at)
    }
    Connections {
        target: page.gstActive ? gplayer : null
        onErrorOccurred: page.fallBackToQtMultimedia(message)
    }
    function toggleFullscreen() {
        page.allowedOrientations = page.landscape ? Orientation.Portrait : Orientation.Landscape
    }

    MediaPlayer {
        id: mediaPlayer
        // Only loaded when it's the engine, so the two never both open the file.
        source: (!page.useGst && page.path) ? ("file://" + page.path) : ""
        autoPlay: true
        onError: page.errorText = errorString
    }

    // Now-playing (cover + MPRIS), same as the online player.
    function claimNowPlaying() {
        app.nowPlaying.stopRequested()
        app.nowPlaying.title = page.title
        app.nowPlaying.channel = page.channel || qsTr("Downloaded")
        app.nowPlaying.playing = page.isPlaying
        app.nowPlaying.active = true
        nowPlayingConn.target = app.nowPlaying
    }
    Connections {
        id: nowPlayingConn
        target: null
        onToggleRequested: page.togglePlay()
        onStopRequested: {
            // A newer source is taking over (it reparents the shared player itself).
            if (page.holdsPlayer)
                gplayer.stop()
            mediaPlayer.stop()
            nowPlayingConn.target = null
        }
    }
    onIsPlayingChanged: {
        if (!page.isPlaying)
            page.controlsShown = true
        if (nowPlayingConn.target)
            app.nowPlaying.playing = page.isPlaying
    }

    Component.onCompleted: {
        // Edge to edge under the camera cutout, as VideoPage does: otherwise landscape shows the
        // status bar's black strip. Guarded — cutoutMode/CutoutMode only exist on newer Silica.
        if (typeof page.cutoutMode !== "undefined")
            page.cutoutMode = CutoutMode.FullScreen
        app.lastVideo = null
        page.claimNowPlaying()
        if (page.useGst)
            page.startGst()
        // Saved before downloads carried their channel and chapters: fetch them now (online).
        if (page.entry.id && page.entry.channel === undefined)
            app.backend.downloadMeta(page.entry.id, page.kind, function(res) {
                if (page && res.ok && res.entry) {
                    page.entry = res.entry
                    app.backend.loadDownloads()
                }
            })
    }
    Component.onDestruction: {
        if (nowPlayingConn.target)
            app.nowPlaying.active = false
        mediaPlayer.stop()
        // Hand the shared player back to its off-screen home, stopped: a download doesn't go on
        // as background audio (as before). Only if we still hold it — a newer page may own it.
        if (page.holdsPlayer) {
            gplayer.stop()
            app.parkPlayer()
        }
    }

    // While the app is hidden, freeze the video decoder (audio goes on); thaw and repaint on
    // return — the same as VideoPage, whose comments explain the display-off/on repaint.
    Connections {
        target: Qt.application
        onActiveChanged: {
            if (!page.gstActive)
                return
            if (Qt.application.active) {
                freezeTimer.stop()
                gplayer.setVideoActive(true)
                repaintTimer.restart()
            } else {
                freezeTimer.restart()
            }
        }
    }
    Timer {
        id: freezeTimer
        interval: 800
        onTriggered: if (page.gstActive && !Qt.application.active) gplayer.setVideoActive(false)
    }
    Timer {
        id: repaintTimer
        interval: 250
        onTriggered: if (page.gstActive) gplayer.requestRepaint()
    }

    // Notch spacer (portrait only): a black strip so the camera cutout sits over black, with the
    // video dropped below it rather than clipped.
    Rectangle {
        visible: !page.landscape && page.notchOffset > 0
        color: "black"
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: page.notchOffset
    }

    Rectangle {
        id: videoBox
        color: "black"
        anchors { top: parent.top; left: parent.left; right: parent.right
                  topMargin: page.landscape ? 0 : page.notchOffset }
        height: page.landscape ? page.height : Math.round(width * 9 / 16)

        // The shared C++ player is reparented in here (startGst), behind the overlays below.
        Item { id: videoSurface; anchors.fill: parent }

        VideoOutput {
            anchors.fill: parent
            source: mediaPlayer
            fillMode: VideoOutput.PreserveAspectFit
            visible: page.kind === "video" && !page.useGst
        }
        Label {   // audio: show the title in the black box
            anchors.centerIn: parent
            visible: page.kind === "audio" && page.errorText.length === 0
            width: parent.width - 2 * Theme.paddingLarge
            text: page.title
            color: "white"
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: Theme.fontSizeMedium
        }
        Label {
            anchors.centerIn: parent
            visible: page.errorText.length > 0
            width: parent.width - 2 * Theme.paddingLarge
            text: page.errorText
            color: Theme.errorColor
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
        }

        MouseArea {
            anchors.fill: parent
            onClicked: page.controlsShown = !page.controlsShown
        }
        TransportControls {
            anchors.fill: parent
            enabled: page.controlsShown
            opacity: page.controlsShown ? 1 : 0
            Behavior on opacity { FadeAnimation {} }
            positionMs: page.positionMs
            durationMs: page.durationMs
            isPlaying: page.isPlaying
            speedEnabled: page.gstActive
            playbackRate: page.gstActive ? gplayer.rate : 1.0
            onSpeedSelected: if (page.gstActive) {
                gplayer.rate = rate
                app.backend.setPlaybackRate(rate)   // remembered, as in the online player
            }
            fullscreen: page.landscape
            chapters: page.chapters
            currentChapter: Logic.chapterAt(page.chapters, page.positionMs / 1000)
            onSeekRequested: page.seekTo(ms)
            onTogglePlay: page.togglePlay()
            onToggleFullscreen: page.toggleFullscreen()
            onInteracted: page.controlsShown = true
        }
    }
    Timer {
        interval: 3500
        running: page.controlsShown && page.isPlaying
        onTriggered: page.controlsShown = false
    }

    // Keep the display awake while a downloaded VIDEO visibly plays, same as VideoPage.
    // Downloaded audio is excluded: there is nothing to watch, and blanking doesn't stop the sound.
    KeepAwake {
        playing: page.isPlaying && page.kind !== "audio"
        onScreen: page.status === PageStatus.Active
        positionMs: page.positionMs
    }

    SilicaFlickable {
        visible: !page.landscape
        anchors {
            top: videoBox.bottom; bottom: parent.bottom
            left: parent.left; right: parent.right
        }
        contentHeight: col.height + Theme.paddingLarge
        clip: true      // declared after the video, so unclipped text would scroll over it
        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium
            Item { width: 1; height: Theme.paddingSmall }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * Theme.horizontalPageMargin
                text: page.title
                wrapMode: Text.Wrap
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.highlightColor
            }
            // The channel it came from — tap to open it (needs a connection, like any channel).
            BackgroundItem {
                visible: page.channel.length > 0
                width: parent.width
                height: Theme.itemSizeSmall
                enabled: page.channelRef.length > 0
                Label {
                    anchors {
                        left: parent.left; leftMargin: Theme.horizontalPageMargin
                        right: chChevron.left; rightMargin: Theme.paddingMedium
                        verticalCenter: parent.verticalCenter
                    }
                    text: page.channel
                    truncationMode: TruncationMode.Fade
                    color: parent.highlighted ? Theme.highlightColor : Theme.primaryColor
                }
                Label {
                    id: chChevron
                    visible: page.channelRef.length > 0
                    anchors { right: parent.right; rightMargin: Theme.horizontalPageMargin
                              verticalCenter: parent.verticalCenter }
                    text: "›"
                    font.pixelSize: Theme.fontSizeLarge
                    color: Theme.secondaryColor
                }
                onClicked: pageStack.push(Qt.resolvedUrl("ChannelPage.qml"),
                    { channelRef: page.channelRef, channelName: page.channel,
                      channelId: page.entry.channel_id || "", channelThumb: "" })
            }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * Theme.horizontalPageMargin
                text: page.kind === "audio" ? qsTr("Downloaded audio") : qsTr("Downloaded video")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.secondaryColor
            }
            // The description, its timestamps jumping within the file, as in the online player.
            TimestampLabel {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * Theme.horizontalPageMargin
                visible: page.description.length > 0
                plainText: page.description
                durationSec: Math.floor(page.durationMs / 1000)
                wrapMode: Text.Wrap
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.secondaryHighlightColor
                onSeekRequested: { page.seekTo(ms); page.controlsShown = true }
            }
        }
    }
}
