import QtQuick 2.0
import Nemo.Notifications 1.0

// System notifications for finished downloads, used while the app is in the background (in front,
// a Silica Notice bubble says it instead). One notification per download; tapping it opens the
// Downloads page through the app's D-Bus interface (harbour-fintube.qml → openDownloads), which
// also starts the app if it was closed. Loaded by a Loader, so a device without the
// Nemo.Notifications plugin just goes without.
QtObject {
    id: root

    property Component notification: Component {
        Notification {
            appName: "FinTube"
            appIcon: "harbour-fintube"
            remoteActions: [{
                "name": "default",
                "displayName": qsTr("Show downloads"),
                "service": "harbour.fintube",
                "path": "/",
                "iface": "harbour.fintube",
                "method": "openDownloads",
                "arguments": []
            }]
        }
    }

    // summary: the headline ("Download finished"); body: the video title, and why, on failure.
    function notify(summary, body) {
        var n = root.notification.createObject(root, { summary: summary, body: body,
                                                       previewSummary: summary, previewBody: body })
        // Kept (one small object per download), not destroyed: whether deleting the object also
        // withdraws the published notification isn't something to depend on.
        if (n)
            n.publish()
    }
}
