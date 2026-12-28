package quote

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
)

// MPEG1 layer III, 128 kbps, 44.1 kHz, no CRC, no padding: 417-byte frames.
var cbrHeader = []byte{0xFF, 0xFB, 0x90, 0x44}

const cbrFrame = 417

// id3 is an ID3v2.4 tag of size bytes after its 10-byte header, the size
// written synchsafe.
func id3(size int, footer bool) []byte {
	flags := byte(0)
	if footer {
		flags = 0x10
	}
	tag := []byte{'I', 'D', '3', 4, 0, flags,
		byte(size >> 21 & 0x7F), byte(size >> 14 & 0x7F), byte(size >> 7 & 0x7F), byte(size & 0x7F)}
	tag = append(tag, make([]byte, size)...)
	if footer {
		tag = append(tag, make([]byte, 10)...)
	}
	return tag
}

// frames is n CBR frames, each carrying its index after the header. firstTag,
// when set, is written where a Xing/Info tag goes in frame 0.
func frames(header []byte, length, n int, firstTag string) []byte {
	out := make([]byte, 0, length*n)
	for i := 0; i < n; i++ {
		f := make([]byte, length)
		copy(f, header)
		binary.BigEndian.PutUint32(f[4:], uint32(i))
		if i == 0 && firstTag != "" {
			copy(f[4+32:], firstTag)
		}
		out = append(out, f...)
	}
	return out
}

func TestID3SizeIsSynchsafe(t *testing.T) {
	if got := ID3End(id3(257, false)); got != 267 {
		t.Fatalf("257-byte tag ends at %d", got)
	}
	if got := ID3End(id3(300_000, true)); got != 300_020 {
		t.Fatalf("tag with footer ends at %d", got)
	}
	if got := ID3End(cbrHeader); got != 0 {
		t.Fatalf("no tag: %d", got)
	}
}

func TestLayoutOfAConstantBitrateFile(t *testing.T) {
	file := append(id3(1000, false), frames(cbrHeader, cbrFrame, 20, "")...)
	l, err := ParseLayout(file, 0, ID3End(file))
	if err != nil {
		t.Fatal(err)
	}
	if l.AudioStart != 1010 || l.Header.Bitrate != 128_000 || l.Header.SampleRate != 44_100 || l.Header.Length != cbrFrame {
		t.Fatalf("layout %+v", l)
	}
	// The byte math: 128 kbps is 16,000 bytes a second.
	if got := l.ByteAt(60_000); got != 1010+960_000 {
		t.Fatalf("ByteAt(60 s) = %d", got)
	}
	if got := l.MsAt(l.ByteAt(123_456)); got != 123_456 {
		t.Fatalf("MsAt(ByteAt) = %d", got)
	}
	if got := l.ByteAt(-5); got != l.AudioStart {
		t.Fatalf("a negative time is the start: %d", got)
	}
}

func TestInfoFrameIsConstantAndSkipped(t *testing.T) {
	file := frames(cbrHeader, cbrFrame, 20, "Info")
	l, err := ParseLayout(file, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	if l.AudioStart != cbrFrame {
		t.Fatalf("audio starts at %d, want after the Info frame", l.AudioStart)
	}
}

func TestVariableBitrateIsRefused(t *testing.T) {
	if _, err := ParseLayout(frames(cbrHeader, cbrFrame, 20, "Xing"), 0, 0); !errors.Is(err, ErrVariable) {
		t.Fatalf("Xing: %v", err)
	}
	vbri := frames(cbrHeader, cbrFrame, 20, "")
	copy(vbri[36:], "VBRI")
	if _, err := ParseLayout(vbri, 0, 0); !errors.Is(err, ErrVariable) {
		t.Fatalf("VBRI: %v", err)
	}
	if _, err := ParseLayout(bytes.Repeat([]byte{0x55}, 9000), 0, 0); !errors.Is(err, ErrNoFrame) {
		t.Fatalf("not MPEG: %v", err)
	}
}

func TestABitrateChangeMidWindowIsCaught(t *testing.T) {
	h := mustHeader(t, cbrHeader)
	same := frames(cbrHeader, cbrFrame, 10, "")
	if !CheckedFrames(same, 0, h) {
		t.Fatal("constant frames refused")
	}
	// 64 kbps frames: 208 bytes.
	mixed := append(append([]byte{}, same...), frames([]byte{0xFF, 0xFB, 0x50, 0x44}, 208, 5, "")...)
	if CheckedFrames(mixed, 0, h) {
		t.Fatal("a bitrate change passed")
	}
}

func mustHeader(t *testing.T, b []byte) FrameHeader {
	t.Helper()
	full := append(append([]byte{}, b...), make([]byte, 1000)...)
	h, ok := frameHeader(full, 0)
	if !ok {
		t.Fatal("bad header")
	}
	return h
}

// --- Locate with a fake file and a fake transcriber ---

// episode is a generated CBR file whose fake transcript has a word every
// second ("filler") and the quote's words at quoteMs.
type episode struct {
	file    []byte
	layout  Layout
	words   []Word // absolute times
	read    int64  // bytes served
	heardMs int64  // audio transcribed
}

const quoteText = "the case for a fast takeoff rests almost entirely on one assumption that research itself can be automated"

func newEpisode(t *testing.T, minutes int, quoteMs int) *episode {
	t.Helper()
	n := minutes * 60 * 128_000 / 8 / cbrFrame
	file := append(id3(2000, false), frames(cbrHeader, cbrFrame, n, "")...)
	l, err := ParseLayout(file, 0, ID3End(file))
	if err != nil {
		t.Fatal(err)
	}
	e := &episode{file: file, layout: l}
	for ms := 0; ms < minutes*60_000; ms += 1000 {
		if ms >= quoteMs-1000 && ms < quoteMs+10_000 {
			continue
		}
		e.words = append(e.words, Word{"filler", ms})
	}
	for i, w := range strings.Fields(quoteText) {
		e.words = append(e.words, Word{w, quoteMs + i*340})
	}
	// In time order, as whisper says them: a part's words follow the one before.
	slices.SortStableFunc(e.words, func(a, b Word) int { return a.StartMs - b.StartMs })
	return e
}

func (e *episode) Read(_ context.Context, _ string, start, length int64) (Range, error) {
	if start >= int64(len(e.file)) {
		return Range{}, ErrPastEnd
	}
	end := min(int64(len(e.file)), start+length)
	e.read += end - start
	return Range{Body: e.file[start:end], FinalURL: "https://cdn.example/final.mp3", TotalSize: int64(len(e.file))}, nil
}

// Transcribe finds which frame the audio starts on from the index each frame
// carries, and returns the words heard in its span, timed from its start.
func (e *episode) Transcribe(_ context.Context, audio []byte) ([]Word, error) {
	index := int64(binary.BigEndian.Uint32(audio[4:8]))
	startAbs := e.layout.MsAt(e.layout.AudioStart + index*cbrFrame)
	span := int64(len(audio)) * 8000 / int64(e.layout.Header.Bitrate)
	e.heardMs += span
	var out []Word
	for _, w := range e.words {
		if at := int64(w.StartMs); at >= startAbs && at < startAbs+span {
			out = append(out, Word{w.Text, int(at - startAbs)})
		}
	}
	return out, nil
}

func (e *episode) locator() *Locator { return &Locator{Read: e.Read, Transcriber: e} }

func TestLocateFindsTheQuoteNearTheGuess(t *testing.T) {
	e := newEpisode(t, 8, 300_000)
	a, err := e.locator().Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: 290_000})
	if err != nil {
		t.Fatal(err)
	}
	if !a.Placed || a.StartMs < 299_500 || a.StartMs > 300_500 {
		t.Fatalf("answer %+v", a)
	}
	// The time is in the copy the reads landed on, not the address asked.
	if a.AudioURL != "https://cdn.example/final.mp3" {
		t.Fatalf("placed in %q, not the final copy", a.AudioURL)
	}
	if e.heardMs > 61_000 {
		t.Fatalf("found in the first window, but %d ms were transcribed", e.heardMs)
	}
}

// A good guess costs 30 s of listening, not a minute. A quote later in the
// first minute, or cut by the 30 s mark, is still found within that minute.
func TestLocateHearsTheFirstMinuteInTwoParts(t *testing.T) {
	// The quote is at 300 s; listening starts 15 s before the guess.
	for _, c := range []struct {
		name           string
		atMs, maxHeard int64
	}{
		{"in the first part", 300_000, 30_500},
		{"cut by the 30 s mark", 288_000, 60_500},
		{"in the second part", 270_000, 60_500},
	} {
		e := newEpisode(t, 8, 300_000)
		a, err := e.locator().Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: c.atMs})
		if err != nil {
			t.Fatal(err)
		}
		if !a.Placed || a.StartMs < 299_500 || a.StartMs > 300_500 || e.heardMs > c.maxHeard {
			t.Errorf("%s: answer %+v after %d ms", c.name, a, e.heardMs)
		}
	}
}

func TestLocateWidensOnceWithinFourMinutesAndFourMB(t *testing.T) {
	e := newEpisode(t, 8, 300_000)
	// The guess is 100 s late: the first minute misses, the wider read finds it.
	a, err := e.locator().Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: 400_000})
	if err != nil {
		t.Fatal(err)
	}
	if !a.Placed || a.StartMs < 299_500 || a.StartMs > 300_500 {
		t.Fatalf("answer %+v", a)
	}
	e = newEpisode(t, 8, 300_000)
	a, _ = e.locator().Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: "nuclear fusion will power every home in europe within the next decade", AtMs: 200_000})
	if a.Placed || a.Reason != ReasonNotHeard {
		t.Fatalf("invented quote: %+v", a)
	}
	if e.heardMs > DefaultMaxAudioMs || e.read > DefaultMaxBytes {
		t.Fatalf("read %d bytes and transcribed %d ms", e.read, e.heardMs)
	}
	if e.heardMs < 200_000 {
		t.Fatalf("the wider read heard only %d ms", e.heardMs)
	}
}

func TestLocateRefusesVariableBitrateAndShortQuotes(t *testing.T) {
	e := newEpisode(t, 1, 10_000)
	copy(e.file[2010+4+32:], "Xing")
	a, err := e.locator().Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: 10_000})
	if err != nil || a.Reason != ReasonUnplaceable {
		t.Fatalf("VBR: %+v %v", a, err)
	}
	if e.heardMs != 0 {
		t.Fatal("transcribed a VBR file")
	}
	a, _ = e.locator().Locate(context.Background(), Request{Quote: "uh um the a of it is and", AtMs: 0})
	if a.Reason != ReasonTooShort || e.read > 64<<10 {
		t.Fatalf("short quote: %+v", a)
	}
}

func TestLocateStopsWhenTheDailyAllowanceRunsOut(t *testing.T) {
	e := newEpisode(t, 8, 300_000)
	l := e.locator()
	left := int64(60_500)
	l.Spend = func(ms int64) bool {
		if ms > left {
			return false
		}
		left -= ms
		return true
	}
	a, err := l.Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: 400_000})
	if err != nil || a.Reason != ReasonBusy {
		t.Fatalf("answer %+v %v", a, err)
	}
}

// A high bitrate gets less audio, so the 4 MB cap holds.
func TestLocateKeepsToFourMBAtHighBitrates(t *testing.T) {
	header := []byte{0xFF, 0xFB, 0xE0, 0x44} // 320 kbps: 1044-byte frames
	n := 8 * 60 * 40_000 / 1044
	file := frames(header, 1044, n, "")
	l, err := ParseLayout(file, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	e := &episode{file: file, layout: l}
	a, err := (&Locator{Read: e.Read, Transcriber: e}).Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: 200_000})
	if err != nil || a.Reason != ReasonNotHeard {
		t.Fatalf("answer %+v %v", a, err)
	}
	if e.read > DefaultMaxBytes {
		t.Fatalf("read %d bytes", e.read)
	}
}

// --- whisper-cli output and the pipes ---

func TestParseWhisperLines(t *testing.T) {
	out := "whisper_init: loading model\n" +
		"[00:00:00.000 --> 00:00:00.320]   The\n" +
		"[00:00:00.320 --> 00:00:00.800]   case\n" +
		"[00:00:00.800 --> 00:00:00.900]  \n" +
		"[01:02:03.456 --> 01:02:04.000]   for\n"
	words, err := ParseWhisper(strings.NewReader(out))
	if err != nil {
		t.Fatal(err)
	}
	want := []Word{{"The", 0}, {"case", 320}, {"for", 3_723_456}}
	if !reflect.DeepEqual(words, want) {
		t.Fatalf("got %v", words)
	}
}

// The two programs are joined by a pipe and fed by stdin: a stand-in ffmpeg
// (cat) passes the bytes on, and a stand-in whisper-cli checks it got them
// on stdin and prints two result lines.
func TestWhisperRunsTwoProgramsThroughPipes(t *testing.T) {
	sh, err := exec.LookPath("sh")
	if err != nil {
		t.Skip("no sh")
	}
	cat, err := exec.LookPath("cat")
	if err != nil {
		t.Skip("no cat")
	}
	script := `n=$(wc -c); [ "$n" -eq 5 ] || exit 3; [ "$0" = "-m" ] || exit 4; [ "$1" = "/models/x.bin" ] || exit 5; ` +
		`printf '[00:00:01.000 --> 00:00:01.300]   hello\n[00:00:01.300 --> 00:00:01.600]   there\n'`
	w := &Whisper{FFmpeg: cat, FFmpegArgs: []string{}, Bin: sh, Model: "/models/x.bin",
		WhisperArgs: []string{"-c", script, "-m", "{model}"}}
	words, err := w.Transcribe(context.Background(), []byte("audio"))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(words, []Word{{"hello", 1000}, {"there", 1300}}) {
		t.Fatalf("got %v", words)
	}
	w.WhisperArgs = []string{"-c", "exit 1"}
	if _, err := w.Transcribe(context.Background(), []byte("audio")); err == nil {
		t.Fatal("a failing whisper-cli passed")
	}
}

// The second part of the first minute can be a few bytes at the end of the
// file. That is nothing to hear, not a file that can't be read.
func TestLocateListensBeforeTheGuessWhenTheFileEndsJustAfterTheFirstPart(t *testing.T) {
	e := newEpisode(t, 1, 5_000)
	a, err := e.locator().Locate(context.Background(), Request{URL: "https://x/a.mp3", Quote: quoteText, AtMs: 44_980})
	if err != nil {
		t.Fatal(err)
	}
	if !a.Placed || a.StartMs < 4_500 || a.StartMs > 5_500 {
		t.Fatalf("answer %+v", a)
	}
}

// whisper-cli reading "-f -" names its output "-" unless told otherwise, and
// then prints no result lines at all, so every quote read as not heard.
func TestDefaultWhisperArgsPrintResults(t *testing.T) {
	i := slices.Index(DefaultWhisperArgs, "-of")
	if i < 0 || i+1 >= len(DefaultWhisperArgs) || DefaultWhisperArgs[i+1] == "-" {
		t.Fatalf("no output name for stdin input: %v", DefaultWhisperArgs)
	}
	for _, f := range []string{"-otxt", "-ocsv", "-osrt", "-ovtt", "-ojson", "-ojf", "-owts", "-olrc"} {
		if slices.Contains(DefaultWhisperArgs, f) {
			t.Errorf("%s would write a file", f)
		}
	}
}

// Nothing the quote finder handles is written to disk or logged: no file
// creation and no log or print call in its source.
func TestQuoteFinderSourceWritesNoFiles(t *testing.T) {
	files, _ := filepath.Glob("*.go")
	files = append(files, "../api/quote.go", "../relay/audio.go", "../../cmd/smserver/quote.go")
	banned := []string{"os.Create(", "os.WriteFile(", "os.CreateTemp(", "os.OpenFile(", "os.MkdirTemp(",
		"ioutil.WriteFile(", "ioutil.TempFile(", "log.Print", "log.Fatal", "fmt.Print", "fmt.Fprint"}
	scanned := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		data, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		scanned++
		for _, b := range banned {
			if bytes.Contains(data, []byte(b)) {
				t.Errorf("%s calls %s", f, b)
			}
		}
	}
	if scanned < 7 {
		t.Fatalf("scanned only %d files", scanned)
	}
}

// Only an address a web page may play goes back to the browser.
func TestPlayableAddress(t *testing.T) {
	for raw, want := range map[string]string{
		"https://cdn.example/final.mp3?token=a": "https://cdn.example/final.mp3?token=a",
		"https://cdn.example:8443/a.mp3":        "https://cdn.example:8443/a.mp3",
		"http://cdn.example/a.mp3":              "",
		"HTTPS://cdn.example/a.mp3":             "https://cdn.example/a.mp3",
		"https://user:pw@cdn.example/a.mp3":     "",
		"https:///a.mp3":                        "",
		"/a.mp3":                                "",
		"javascript:alert(1)":                   "",
		"":                                      "",
		"https://cdn.example/%zz":               "",
	} {
		if got := PlayableAddress(raw); got != want {
			t.Errorf("%q: got %q, want %q", raw, got, want)
		}
	}
}
