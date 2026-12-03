.pragma library

const lineStamp = /^\s*\[(\d+):(\d+(?:\.\d+)?)\]/;
const wordStamp = /<(\d+):(\d+(?:\.\d+)?)>/g;
const cjk = /[぀-ヿ㐀-䶿一-鿿가-힯豈-﫿]/;
const vowels = /[aeiouyàáâãäåæèéêëìíîïòóôõöøùúûüýÿāēīōūœ]+/g;
const secondsPerSyllable = 0.6;
const lastLineFallback = 5;

function seconds(min, sec) {
    return Number(min) * 60 + Number(sec);
}

function syllables(word) {
    const w = String(word || "").toLowerCase().replace(/[\s\d.,!?;:"“”‘’()\[\]{}\-–—…~*&\/]/g, "");
    if (!w)
        return 1;
    if (cjk.test(w))
        return w.length;
    let n = (w.match(vowels) || []).length;
    if (n > 1 && /[^aeiouyl]e$/.test(w))
        n--;
    if (n > 1 && /[^aeiouy]es$/.test(w) && !/(ch|sh|ss|x|z|ce|ge|se)es$/.test(w))
        n--;
    return Math.max(1, n);
}

function tokens(text) {
    const out = [];
    const re = /(\S+)(\s*)/g;
    let m;
    while ((m = re.exec(text))) {
        if (cjk.test(m[1]) && m[1].length > 1) {
            const chars = Array.from(m[1]);
            chars.forEach((c, i) => out.push({ text: c, sep: i === chars.length - 1 ? m[2] : "" }));
        } else {
            out.push({ text: m[1], sep: m[2] });
        }
    }
    return out;
}

function units(rest, base, shift) {
    const parts = [];
    let last = 0;
    let at = base;
    let m;
    wordStamp.lastIndex = 0;
    while ((m = wordStamp.exec(rest))) {
        parts.push({ text: rest.slice(last, m.index), start: at });
        at = seconds(m[1], m[2]) + shift;
        last = m.index + m[0].length;
    }
    if (parts.length === 0)
        return null;
    parts.push({ text: rest.slice(last), start: at });
    const words = [];
    for (const p of parts) {
        const text = p.text.replace(/\s+/g, " ");
        if (text.trim() === "") {
            if (words.length > 0) {
                words[words.length - 1].end = p.start;
                words[words.length - 1].sep = text === "" ? words[words.length - 1].sep : " ";
            }
            continue;
        }
        if (words.length > 0 && words[words.length - 1].end === undefined)
            words[words.length - 1].end = p.start;
        if (words.length > 0 && /^\s/.test(text) && words[words.length - 1].sep === "")
            words[words.length - 1].sep = " ";
        words.push({ text: text.trim(), sep: /\s$/.test(text) ? " " : "", start: p.start, end: undefined });
    }
    if (words.length > 0)
        words[words.length - 1].sep = "";
    return words;
}

function parse(lrc) {
    const out = [];
    for (const raw of String(lrc || "").split(/\r?\n/)) {
        const stamps = [];
        let rest = raw;
        let m;
        while ((m = rest.match(lineStamp))) {
            stamps.push(seconds(m[1], m[2]));
            rest = rest.slice(m[0].length);
        }
        for (const s of stamps) {
            const timed = units(rest, s, s - stamps[0]);
            const words = timed || tokens(rest.trim()).map(t => ({ text: t.text, sep: t.sep, start: undefined, end: undefined }));
            if (words.length > 0)
                words[words.length - 1].sep = "";
            out.push({ time: s, end: undefined, text: words.map(w => w.text + w.sep).join(""), words: words, timed: timed !== null });
        }
    }
    out.sort((a, b) => a.time - b.time);
    return out;
}

function spread(words, start, end) {
    const weights = words.map(w => syllables(w.text));
    const total = weights.reduce((a, b) => a + b, 0);
    const span = Math.max(0, Math.min(end - start, total * secondsPerSyllable));
    let at = start;
    words.forEach((w, i) => {
        w.start = at;
        at += span * weights[i] / total;
        w.end = at;
    });
}

function estimate(lines, duration) {
    lines.forEach((l, i) => {
        const next = lines[i + 1];
        l.end = next ? next.time : Math.max(l.time, duration > l.time ? duration : l.time + lastLineFallback);
        if (l.words.length === 0)
            return;
        if (l.timed) {
            l.words.forEach((w, j) => {
                if (w.end === undefined)
                    w.end = j + 1 < l.words.length ? l.words[j + 1].start : Math.max(w.start, Math.min(l.end, w.start + syllables(w.text) * secondsPerSyllable));
            });
        } else {
            spread(l.words, l.time, l.end);
        }
    });
    return lines;
}

function load(lrc, duration) {
    const lines = parse(lrc).filter((l, i, arr) => l.text !== "" || (i > 0 && arr[i - 1].text !== ""));
    return estimate(lines, duration || 0);
}

function wordAt(words, t) {
    let lo = 0;
    let hi = (words || []).length - 1;
    let idx = -1;
    while (lo <= hi) {
        const mid = (lo + hi) >> 1;
        if (words[mid].start <= t) {
            idx = mid;
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    if (idx < 0)
        return { index: -1, progress: 0 };
    const w = words[idx];
    const len = w.end - w.start;
    return { index: idx, progress: len > 0 ? Math.max(0, Math.min(1, (t - w.start) / len)) : 1 };
}

function escape(s) {
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

function markup(words, colour) {
    return words.map((w, i) => `<font color="${colour(i)}">${escape(w.text)}</font>${escape(w.sep)}`).join("");
}

// karaoke sweep: words before `index` are fully sung, words after are not,
// and inside the current word the sung edge sits `progress` of the way
// through its letters. the edge is feathered over about two letters so it
// glides instead of stepping. `colour(f)` maps 0 (rest) .. 1 (sung).
function sweep(words, index, progress, colour) {
    const feather = 2;
    let out = "";
    for (let i = 0; i < words.length; i++) {
        const w = words[i];
        if (i !== index) {
            out += `<font color="${colour(i < index ? 1 : 0)}">${escape(w.text)}</font>${escape(w.sep)}`;
            continue;
        }
        const chars = Array.from(w.text);
        const edge = progress * chars.length;
        let run = "", runF = -1;
        for (let j = 0; j < chars.length; j++) {
            // step the colour in 1/8ths so neighbouring letters share tags
            const f = Math.round(Math.max(0, Math.min(1, (edge - (j + 0.5)) / feather + 0.5)) * 8) / 8;
            if (f !== runF && run !== "") {
                out += `<font color="${colour(runF)}">${escape(run)}</font>`;
                run = "";
            }
            runF = f;
            run += chars[j];
        }
        if (run !== "")
            out += `<font color="${colour(runF)}">${escape(run)}</font>`;
        out += escape(w.sep);
    }
    return out;
}
