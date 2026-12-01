import QtQuick
import QtMultimedia
import org.kde.plasma.plasmoid

WallpaperItem {
    id: root

    readonly property string video: root.configuration.Video || ""
    readonly property string still: root.configuration.Still || ""
    readonly property bool paused: root.configuration.Paused === true || root.configuration.Paused === "true"

    function sync() {
        if (player.source == "")
            return;
        if (root.paused)
            player.pause();
        else
            player.play();
    }

    onPausedChanged: sync()

    Rectangle {
        anchors.fill: parent
        color: "black"
        visible: root.video !== "" || root.still !== ""
    }

    Image {
        anchors.fill: parent
        visible: !root.still.toLowerCase().endsWith(".gif")
        source: visible && root.still ? "file://" + root.still : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
    }

    AnimatedImage {
        anchors.fill: parent
        visible: root.still.toLowerCase().endsWith(".gif") && !root.video
        source: visible ? "file://" + root.still : ""
        fillMode: Image.PreserveAspectCrop
        playing: visible
    }

    MediaPlayer {
        id: player
        source: root.video ? "file://" + root.video : ""
        loops: MediaPlayer.Infinite
        videoOutput: output
        audioOutput: null
        onSourceChanged: root.sync()
        Component.onCompleted: root.sync()
    }

    VideoOutput {
        id: output
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectCrop
        visible: root.video !== "" && player.playbackState !== MediaPlayer.StoppedState
    }
}
