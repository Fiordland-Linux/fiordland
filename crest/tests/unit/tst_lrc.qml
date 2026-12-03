import QtQuick
import QtTest
import "../../utils/lrc.js" as Lrc

TestCase {
    name: "lrc"

    function test_syllables() {
        compare(Lrc.syllables("the"), 1);
        compare(Lrc.syllables("fire"), 1);
        compare(Lrc.syllables("make"), 1);
        compare(Lrc.syllables("hello"), 2);
        compare(Lrc.syllables("little"), 2);
        compare(Lrc.syllables("wishes"), 2);
        compare(Lrc.syllables("beautiful"), 3);
        compare(Lrc.syllables("kōtuku"), 3);
        compare(Lrc.syllables("Heron,"), 2);
        compare(Lrc.syllables("..."), 1);
        compare(Lrc.syllables("晚安"), 2);
    }

    function test_enhanced() {
        const lines = Lrc.load("[00:12.00] <00:12.00> hello <00:12.40> world <00:13.00>\n[00:14.00]<00:14.00>hel<00:14.20>lo <00:14.40>there", 20);
        compare(lines.length, 2);
        verify(lines[0].timed);
        compare(lines[0].text, "hello world");
        compare(lines[0].words.map(w => w.start), [12, 12.4]);
        compare(lines[0].words.map(w => w.end), [12.4, 13]);
        compare(lines[1].text, "hello there");
        compare(lines[1].words.map(w => w.text), ["hel", "lo", "there"]);
        compare(lines[1].words[2].start, 14.4);
        verify(lines[1].words[2].end > 14.4 && lines[1].words[2].end <= 20);
    }

    function test_estimated() {
        const lines = Lrc.load("[00:10.00] a beautiful morning\n[00:40.00] next", 60);
        const words = lines[0].words;
        verify(!lines[0].timed);
        compare(lines[0].end, 40);
        compare(words.map(w => w.text), ["a", "beautiful", "morning"]);
        compare(words[0].start, 10);
        fuzzyCompare(words[1].end - words[1].start, 3 * (words[0].end - words[0].start), 1e-9);
        fuzzyCompare(words[2].start, words[1].end, 1e-9);
        verify(words[2].end <= 40);
        compare(lines[1].end, 60);
    }

    function test_estimated_fills_short_gap() {
        const words = Lrc.load("[00:01.00] one two three four\n[00:02.00] next", 0)[0].words;
        fuzzyCompare(words[3].end, 2, 1e-9);
        fuzzyCompare(words[1].start, 1.25, 1e-9);
    }

    function test_plain_lines_and_blanks() {
        const lines = Lrc.load("[ar:someone]\n[00:01.00] hi\n[00:02.00]\n[00:03.00]\n[00:04.00][00:08.00] again", 0);
        compare(lines.map(l => l.text), ["hi", "", "again", "again"]);
        compare(lines[1].words.length, 0);
        compare(lines[3].time, 8);
        compare(lines[3].end, 13);
    }

    function test_word_at() {
        const words = Lrc.load("[00:12.00] <00:12.00> hello <00:12.40> world <00:13.00>", 0)[0].words;
        compare(Lrc.wordAt(words, 11).index, -1);
        compare(Lrc.wordAt(words, 12.2).index, 0);
        fuzzyCompare(Lrc.wordAt(words, 12.2).progress, 0.5, 1e-9);
        compare(Lrc.wordAt(words, 12.7).index, 1);
        compare(Lrc.wordAt(words, 30).progress, 1);
        compare(Lrc.wordAt([], 1).index, -1);
    }

    function test_markup() {
        const words = Lrc.load("[00:01.00] rock & <roll>", 0)[0].words;
        compare(Lrc.markup(words, i => i === 0 ? "#ff0000" : "#00ff00"), '<font color="#ff0000">rock</font> <font color="#00ff00">&amp;</font> <font color="#00ff00">&lt;roll&gt;</font>');
    }

    function test_sweep() {
        const words = Lrc.load("[00:01.00] <00:01.00> ab <00:02.00> cdef <00:03.00>", 0)[0].words;
        const c = f => String(f);
        // halfway through "cdef": first word sung, edge between d and e
        const half = Lrc.sweep(words, 1, 0.5, c);
        compare(half, '<font color="1">ab</font> <font color="1">c</font><font color="0.75">d</font><font color="0.25">e</font><font color="0">f</font>');
        // start and end of a word
        verify(Lrc.sweep(words, 1, 0, c).indexOf('<font color="0">def</font>') >= 0);
        verify(Lrc.sweep(words, 1, 1, c).indexOf('<font color="1">cde</font>') >= 0);
        // escaping still applies
        verify(Lrc.sweep(Lrc.load("[00:01.00] a<b", 0)[0].words, 0, 1, c).indexOf("&lt;") >= 0);
    }
}
