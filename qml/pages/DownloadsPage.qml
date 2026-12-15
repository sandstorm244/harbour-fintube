import QtQuick 2.0
import Sailfish.Silica 1.0
import "../logic.js" as Logic

// Saved downloads. Tap to play locally; long-press to delete. Running downloads sit on top with
// their progress (backend.activeDownloads), so it's clear when one is done (issue #16).
Page {
    id: page
    objectName: "downloadsPage"     // the download notification's tap doesn't stack a second one
    allowedOrientations: Orientation.All

    Component.onCompleted: {
        app.backend.loadDownloads()
        page.backfillNext()
    }

    // Downloads saved before they carried a thumbnail and channel get them now, one at a time
    // while the page is open; each is tried once per visit, so offline this just stops.
    property var metaTried: ({})
    property bool metaBusy: false
    function backfillNext() {
        if (page.metaBusy)
            return
        var d = Logic.dlNeedsMeta(app.backend.downloads, page.metaTried)
        if (!d)
            return
        page.metaTried[d.id + "/" + d.kind] = true
        page.metaBusy = true
        app.backend.downloadMeta(d.id, d.kind, function(res) {
            if (!page)
                return
            page.metaBusy = false
            if (res.ok)
                app.backend.loadDownloads()      // → downloads changes → the next one
            else
                page.backfillNext()
        })
    }
    Connections {
        target: app.backend
        onDownloadsChanged: page.backfillNext()
    }

    SilicaListView {
        id: listView
        anchors.fill: parent
        model: app.backend.downloads

        header: Column {
            width: listView.width
            PageHeader { title: qsTr("Downloads") }
            SectionHeader {
                visible: app.backend.activeDownloads.length > 0
                text: qsTr("Downloading")
            }
            Repeater {
                model: app.backend.activeDownloads
                delegate: ProgressBar {
                    width: listView.width
                    minimumValue: 0
                    maximumValue: 100
                    value: modelData.pct
                    label: modelData.title
                    valueText: (modelData.kind === "audio" ? qsTr("Audio %1%") : qsTr("Video %1%"))
                               .arg(Math.floor(modelData.pct))
                }
            }
            SectionHeader {
                visible: app.backend.activeDownloads.length > 0 && app.backend.downloads.length > 0
                text: qsTr("Downloaded")
            }
        }

        delegate: ListItem {
            id: item
            width: listView.width
            // Same row as the feed: thumbnail, title, channel — so a download is recognisable.
            property real thumbW: Math.round(width * 0.42)
            property real thumbH: Math.round(thumbW * 9 / 16)
            contentHeight: thumbH + 2 * Theme.paddingSmall

            menu: ContextMenu {
                MenuItem {
                    text: qsTr("Delete")
                    onClicked: app.backend.deleteDownload(modelData.id, modelData.kind)
                }
            }

            Rectangle {
                id: thumbBox
                anchors {
                    left: parent.left; leftMargin: Theme.horizontalPageMargin
                    verticalCenter: parent.verticalCenter
                }
                width: item.thumbW; height: item.thumbH
                radius: Theme.paddingSmall / 2
                color: Theme.rgba(Theme.secondaryColor, 0.2)
                clip: true

                Image {                      // the thumbnail saved with the download (works offline)
                    id: thumbImg
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    sourceSize: Qt.size(parent.width, parent.height)
                    source: modelData.thumb ? "file://" + modelData.thumb : ""
                }
                Image {                      // none saved: the kind's icon instead
                    anchors.centerIn: parent
                    visible: thumbImg.status !== Image.Ready
                    source: modelData.kind === "audio" ? "image://theme/icon-m-music"
                                                       : "image://theme/icon-m-video"
                }
                Rectangle {
                    visible: modelData.duration > 0
                    anchors { right: parent.right; bottom: parent.bottom; margins: Theme.paddingSmall / 2 }
                    radius: 3
                    color: "#C8000000"
                    width: durLabel.width + Theme.paddingSmall
                    height: durLabel.height + Theme.paddingSmall / 2
                    Label {
                        id: durLabel
                        anchors.centerIn: parent
                        text: Logic.fmtDur(modelData.duration)
                        color: "white"
                        font.pixelSize: Theme.fontSizeExtraSmall
                    }
                }
            }
            Column {
                anchors {
                    left: thumbBox.right; leftMargin: Theme.paddingMedium
                    right: parent.right; rightMargin: Theme.horizontalPageMargin
                    verticalCenter: parent.verticalCenter
                }
                Label {
                    width: parent.width
                    text: modelData.title
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    color: item.highlighted ? Theme.highlightColor : Theme.primaryColor
                    font.pixelSize: Theme.fontSizeSmall
                }
                Label {
                    width: parent.width
                    text: Logic.dlSubtitle(modelData, modelData.kind === "audio" ? qsTr("Audio")
                                                                                : qsTr("Video"))
                    truncationMode: TruncationMode.Fade
                    color: Theme.secondaryColor
                    font.pixelSize: Theme.fontSizeExtraSmall
                }
            }

            onClicked: pageStack.push(Qt.resolvedUrl("LocalPlayerPage.qml"), { entry: modelData })
        }

        ViewPlaceholder {
            enabled: app.backend.downloads.length === 0 && app.backend.activeDownloads.length === 0
            text: qsTr("No downloads")
            hintText: qsTr("Open a video, pull down, and pick Download")
        }
        VerticalScrollDecorator { }
    }
}
