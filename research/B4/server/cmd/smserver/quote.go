package main

import (
	"errors"
	"flag"
	"strings"

	"spokenmargins.dev/bridge/internal/quote"
)

// quoteFlags configure the web listener's quote finder (#6376, internal/api/quote.go). The route
// also needs the owner's "quote" switch, off by default, and -relay-origins. Leave these unset until
// a session has measured transcription speed on the box.
type quoteFlags struct {
	ffmpeg, whisper, model  string
	ffmpegArgs, whisperArgs string
	perIP, perAddress       int
	minutesPerDay, inFlight int
}

func (q *quoteFlags) register(fs *flag.FlagSet) {
	fs.StringVar(&q.ffmpeg, "quote-ffmpeg", "", "absolute path to ffmpeg for the quote finder (#6376); with -quote-whisper and -quote-model, enables transcription")
	fs.StringVar(&q.whisper, "quote-whisper", "", "absolute path to whisper.cpp's whisper-cli for the quote finder")
	fs.StringVar(&q.model, "quote-model", "", "absolute path to the whisper.cpp model file (ggml .bin)")
	fs.StringVar(&q.ffmpegArgs, "quote-ffmpeg-args", "", "space-separated ffmpeg arguments, MP3 on stdin to 16 kHz mono WAV on stdout; empty uses the built-in list")
	fs.StringVar(&q.whisperArgs, "quote-whisper-args", "", "space-separated whisper-cli arguments, WAV on stdin, one word per line on stdout; {model} is replaced with -quote-model; empty uses the built-in list")
	fs.IntVar(&q.perIP, "quote-per-ip-per-hour", 20, "quote finds per client network per hour")
	fs.IntVar(&q.perAddress, "quote-per-address-per-hour", 30, "quote finds per audio address per hour")
	fs.IntVar(&q.minutesPerDay, "quote-minutes-per-day", 300, "minutes of audio the quote finder may transcribe per UTC day")
	fs.IntVar(&q.inFlight, "quote-concurrent", 1, "quote finds transcribing at once")
}

// transcriber is nil, with the route answering "unconfigured", unless all three paths are set.
func (q *quoteFlags) transcriber() (quote.Transcriber, error) {
	if q.ffmpeg == "" && q.whisper == "" && q.model == "" {
		return nil, nil
	}
	if q.ffmpeg == "" || q.whisper == "" || q.model == "" {
		return nil, errors.New("quote: -quote-ffmpeg, -quote-whisper and -quote-model go together")
	}
	if q.perIP <= 0 || q.perAddress <= 0 || q.minutesPerDay <= 0 || q.inFlight <= 0 || q.inFlight > 2 {
		return nil, errors.New("quote: limits must be positive, and -quote-concurrent 1 or 2")
	}
	w := &quote.Whisper{FFmpeg: q.ffmpeg, Bin: q.whisper, Model: q.model}
	if q.ffmpegArgs != "" {
		w.FFmpegArgs = strings.Fields(q.ffmpegArgs)
	}
	if q.whisperArgs != "" {
		w.WhisperArgs = strings.Fields(q.whisperArgs)
	}
	return w, nil
}
