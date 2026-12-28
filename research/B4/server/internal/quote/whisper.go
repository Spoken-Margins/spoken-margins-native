package quote

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
)

// Whisper transcribes on this box with two programs joined by pipes only, so
// no audio or text ever touches the disk: ffmpeg decodes the MP3 bytes on its
// stdin to 16 kHz mono 16-bit WAV on its stdout, and whisper.cpp's
// whisper-cli reads that WAV on its stdin and prints one word per line:
//
//	[00:00:01.230 --> 00:00:01.560]   word
//
// The argument lists are configurable (smserver serve -quote-*-args) because
// nobody has yet run them on the box, where the installed build may differ.
// "{model}" in
// WhisperArgs is replaced with Model. Neither program gets this process's
// environment, and their stderr is discarded.
type Whisper struct {
	FFmpeg      string
	FFmpegArgs  []string
	Bin         string
	Model       string
	WhisperArgs []string
	// MaxOutput caps whisper-cli's stdout. Zero means 1 MB.
	MaxOutput int
}

// DefaultFFmpegArgs decodes MP3 on stdin to WAV on stdout.
var DefaultFFmpegArgs = []string{"-hide_banner", "-loglevel", "error", "-f", "mp3", "-i", "pipe:0",
	"-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", "-f", "wav", "pipe:1"}

// DefaultWhisperArgs read WAV on stdin ("-f -"), one word per segment
// ("-ml 1 -sow"), results only ("-np").
//
// "-of words" is what makes whisper-cli print at all: without it the output
// name is the input's, "-", which means "formats to stdout", and with no
// format flag it then prints no result lines. It writes no file, because none
// of -otxt/-osrt/-ovtt/-ojson are given.
//
// Greedy decoding ("-bs 1 -bo 1") and one thread ("-t 1") are for speed on
// the one core smserver.service allows (#6505 has the timings).
var DefaultWhisperArgs = []string{"-m", "{model}", "-f", "-", "-of", "words", "-ml", "1", "-sow", "-np",
	"-bs", "1", "-bo", "1", "-t", "1", "-l", "auto"}

func (w *Whisper) Transcribe(ctx context.Context, audio []byte) ([]Word, error) {
	if w.FFmpeg == "" || w.Bin == "" || w.Model == "" {
		return nil, errors.New("quote: transcriber not configured")
	}
	ffArgs := w.FFmpegArgs
	if ffArgs == nil {
		ffArgs = DefaultFFmpegArgs
	}
	whArgs := append([]string(nil), w.WhisperArgs...)
	if w.WhisperArgs == nil {
		whArgs = append(whArgs, DefaultWhisperArgs...)
	}
	for i, a := range whArgs {
		whArgs[i] = strings.ReplaceAll(a, "{model}", w.Model)
	}
	limit := w.MaxOutput
	if limit <= 0 {
		limit = 1 << 20
	}

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	ff := exec.CommandContext(ctx, w.FFmpeg, ffArgs...)
	wh := exec.CommandContext(ctx, w.Bin, whArgs...)
	ff.Env, wh.Env = []string{}, []string{}
	ff.Stdin = bytes.NewReader(audio)
	// An anonymous pipe between the two: kernel memory, not a file.
	pr, pw, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	ff.Stdout, wh.Stdin = pw, pr
	out := &cappedBuffer{limit: limit}
	wh.Stdout = out
	if err := ff.Start(); err != nil {
		pr.Close()
		pw.Close()
		return nil, err
	}
	if err := wh.Start(); err != nil {
		pr.Close()
		pw.Close()
		cancel()
		ff.Wait()
		return nil, err
	}
	// The children hold their own ends now.
	pr.Close()
	pw.Close()
	ffErr := ff.Wait()
	whErr := wh.Wait()
	if ffErr != nil {
		return nil, errors.New("quote: ffmpeg failed")
	}
	if whErr != nil {
		return nil, errors.New("quote: whisper-cli failed")
	}
	if out.over {
		return nil, errors.New("quote: transcript too long")
	}
	return ParseWhisper(bytes.NewReader(out.buf.Bytes()))
}

type cappedBuffer struct {
	buf   bytes.Buffer
	limit int
	over  bool
}

func (c *cappedBuffer) Write(p []byte) (int, error) {
	if room := c.limit - c.buf.Len(); len(p) > room {
		c.over = true
		c.buf.Write(p[:max(0, room)])
		return len(p), nil
	}
	return c.buf.Write(p)
}

var whisperLine = regexp.MustCompile(`^\[(\d+):(\d{2}):(\d{2})[.,](\d{3}) --> [^\]]*\]\s*(.*)$`)

// ParseWhisper reads whisper-cli's result lines into words. Lines that are not
// results are skipped.
func ParseWhisper(r io.Reader) ([]Word, error) {
	var words []Word
	scanner := bufio.NewScanner(r)
	scanner.Buffer(make([]byte, 0, 4096), 64<<10)
	for scanner.Scan() {
		m := whisperLine.FindStringSubmatch(strings.TrimSpace(scanner.Text()))
		if m == nil {
			continue
		}
		text := strings.TrimSpace(m[5])
		if text == "" {
			continue
		}
		h, _ := strconv.Atoi(m[1])
		mi, _ := strconv.Atoi(m[2])
		s, _ := strconv.Atoi(m[3])
		ms, _ := strconv.Atoi(m[4])
		words = append(words, Word{Text: text, StartMs: ((h*60+mi)*60+s)*1000 + ms})
	}
	return words, scanner.Err()
}
