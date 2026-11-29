pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.config
import qs.services

ShellRoot {
    id: root

    readonly property string scenario: Quickshell.env("CLIP_SCENARIO") || ""
    readonly property string cache: Quickshell.env("XDG_RUNTIME_DIR") + "/crest-clip"
    readonly property double started: Date.now()
    property string files: ""
    property double filesAt: 0
    property double snapAt: 0
    property double mark: 0
    property bool wiped: false
    property int resurrected: 0
    property int stage: 0
    property bool done: false

    function say(line: string): void {
        console.log("CLIPTEST " + line);
    }

    function check(name: string, ok: bool, detail: string): void {
        say((ok ? "PASS " : "FAIL ") + root.scenario + ": " + name + (ok ? "" : " (" + detail + ")"));
    }

    function since(): double {
        return Date.now() - root.mark;
    }

    function seen(want: string): bool {
        return root.filesAt > root.mark && root.files === want;
    }

    function next(): void {
        root.mark = Date.now();
        root.stage++;
    }

    function finish(): void {
        root.done = true;
        say("DONE " + root.scenario);
        Qt.quit();
    }

    function ids(): string {
        return Clip.entries.map(e => e.id).join(" ");
    }

    function wipe(): void {
        root.wiped = true;
        Clip.wipe();
        next();
    }

    function settled(): void {
        check("no entries come back after the wipe", root.resurrected === 0, root.resurrected + " times");
        check("the list stays empty", Clip.entries.length === 0, ids());
        check("no decoded image is left in the cache", root.seen(""), root.files);
        finish();
    }

    function wipeLast(): void {
        if (root.stage === 0) {
            Clip.refresh();
            next();
        } else if (root.stage === 1 && root.seen("5:4")) {
            wipe();
        } else if (root.stage === 2 && root.seen("")) {
            check("the wipe removes the cached image before cliphist lists again", since() < 1500, since() + "ms");
            next();
        } else if (root.stage === 3 && since() > 3000) {
            settled();
        }
    }

    function staleList(): void {
        if (root.stage === 0) {
            Clip.refresh();
            next();
        } else if (root.stage === 1 && since() > 300) {
            wipe();
        } else if (root.stage === 2 && since() > 4500) {
            settled();
        }
    }

    function busyThumbs(): void {
        if (root.stage === 0) {
            Clip.refresh();
            next();
        } else if (root.stage === 1 && Clip.entries.length === 3) {
            next();
        } else if (root.stage === 2 && since() > 300) {
            wipe();
        } else if (root.stage === 3 && since() > 4500) {
            settled();
        }
    }

    function brokenDecode(): void {
        if (root.stage === 0) {
            Clip.refresh();
            next();
        } else if (root.stage === 1 && Clip.entries.length === 2 && since() > 1500) {
            check("a failed decode leaves no empty file", root.seen("5:4"), root.files);
            finish();
        }
    }

    function removeOne(): void {
        if (root.stage === 0) {
            Clip.refresh();
            next();
        } else if (root.stage === 1 && root.seen("5:4 6:4")) {
            Clip.remove(Clip.entries.find(e => e.id === "6"));
            next();
        } else if (root.stage === 2 && root.seen("5:4")) {
            check("removing an entry drops its cached image right away", since() < 1500, since() + "ms");
            next();
        } else if (root.stage === 3 && since() > 3000) {
            check("the list refreshes after the delete", ids() === "5", ids());
            check("the other image stays cached", root.seen("5:4"), root.files);
            finish();
        }
    }

    function tick(): void {
        if (root.done)
            return;
        if (Date.now() - root.started > 25000) {
            check("finishes in time", false, "stuck at stage " + root.stage + ", cache " + root.files + ", entries " + ids());
            finish();
            return;
        }
        if (!Clip.probed || !Config.dirsReady)
            return;
        if (!Clip.available) {
            check("cliphist is found", false, "unavailable");
            finish();
            return;
        }
        if (root.scenario === "wipe-last")
            wipeLast();
        else if (root.scenario === "stale-list")
            staleList();
        else if (root.scenario === "busy-thumbs")
            busyThumbs();
        else if (root.scenario === "broken-decode")
            brokenDecode();
        else if (root.scenario === "remove")
            removeOne();
        else {
            check("knows the scenario", false, root.scenario);
            finish();
        }
    }

    Connections {
        target: Clip

        function onEntriesChanged(): void {
            if (root.wiped && Clip.entries.length > 0)
                root.resurrected++;
        }
    }

    Process {
        id: snap

        command: ["sh", "-c", 'for f in "$1"/* "$1"/.[!.]*; do [ -e "$f" ] && printf "%s:%s " "${f##*/}" "$(wc -c < "$f")"; done; true', "sh", root.cache]
        stdout: StdioCollector {
            onStreamFinished: {
                root.files = text.trim();
                root.filesAt = root.snapAt;
            }
        }
    }

    Timer {
        interval: 50
        running: true
        repeat: true
        onTriggered: {
            if (!snap.running) {
                root.snapAt = Date.now();
                snap.running = true;
            }
            root.tick();
        }
    }
}
