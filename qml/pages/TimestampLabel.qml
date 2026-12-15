import QtQuick 2.0
import Sailfish.Silica 1.0
import "../logic.js" as Logic

// A text label whose timestamps ("1:23", "1:02:03") are links that seek the video, as on YouTube:
// the description and the comments. Set `plainText`, not `text`. A text with no playable timestamp
// (or links off) stays plain text, so nothing in it is read as markup.
Label {
    id: root
    property string plainText: ""
    property bool links: true          // off where nothing plays (the details-only view)
    property int durationSec: 0        // timestamps past the end stay text; 0 = unknown, link all
    signal seekRequested(int ms)

    readonly property string linked: root.links ? Logic.linkifyTimestamps(root.plainText, root.durationSec) : ""
    text: root.linked.length > 0 ? root.linked : root.plainText
    textFormat: root.linked.length > 0 ? Text.StyledText : Text.PlainText
    linkColor: Theme.highlightColor
    onLinkActivated: {
        var ms = Logic.seekLinkMs(link)
        if (ms >= 0)
            root.seekRequested(ms)
    }
}
