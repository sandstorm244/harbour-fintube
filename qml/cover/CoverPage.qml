import QtQuick 2.0
import Sailfish.Silica 1.0

// App cover. When something is playing it shows the title + channel and offers a
// play/pause cover action, so playback can be controlled from the home screen without
// reopening the app. Values are bound to app.nowPlaying by the inline cover Component.
// Running downloads show at the bottom: the cover is what you see when you go to close the app,
// and closing it stops them (issue #16).
CoverBackground {
    id: cover

    property bool active: false
    property string title: ""
    property string channel: ""
    property bool playing: false
    property int downloadCount: 0      // running downloads
    property int downloadPct: -1       // their average percent (Logic.dlOverallPct)
    signal toggle()

    Column {
        anchors {
            left: parent.left; right: parent.right
            verticalCenter: parent.verticalCenter
            leftMargin: Theme.paddingMedium; rightMargin: Theme.paddingMedium
        }
        spacing: Theme.paddingSmall

        Label {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: cover.active ? qsTr("Now playing") : "FinTube"
            font.pixelSize: cover.active ? Theme.fontSizeExtraSmall : Theme.fontSizeLarge
            color: cover.active ? Theme.secondaryColor : Theme.highlightColor
        }
        Label {
            visible: cover.active && text.length > 0
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
            text: cover.title
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.primaryColor
        }
        Label {
            visible: cover.active && text.length > 0
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            truncationMode: TruncationMode.Fade
            text: cover.channel
            font.pixelSize: Theme.fontSizeExtraSmall
            color: Theme.secondaryColor
        }
    }

    Label {
        visible: cover.downloadCount > 0
        anchors {
            left: parent.left; right: parent.right; bottom: parent.bottom
            leftMargin: Theme.paddingMedium; rightMargin: Theme.paddingMedium
            // Above the cover action row when there is one.
            bottomMargin: cover.active ? Theme.itemSizeSmall + Theme.paddingSmall : Theme.paddingLarge
        }
        horizontalAlignment: Text.AlignHCenter
        truncationMode: TruncationMode.Fade
        text: cover.downloadCount > 1
              ? qsTr("%n download(s) %1%", "", cover.downloadCount).arg(Math.max(0, cover.downloadPct))
              : qsTr("Downloading %1%").arg(Math.max(0, cover.downloadPct))
        font.pixelSize: Theme.fontSizeExtraSmall
        color: Theme.highlightColor
    }

    CoverActionList {
        enabled: cover.active
        CoverAction {
            iconSource: cover.playing ? "image://theme/icon-cover-pause"
                                      : "image://theme/icon-cover-play"
            onTriggered: cover.toggle()
        }
    }
}
