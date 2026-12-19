package quote

import "errors"

// Layout is what the server needs to turn a time into a byte offset in a
// constant-bitrate MP3 without reading the whole file. A port of SessionKit's
// MP3StreamLayout (docs/landmark-fingerprint.md, "Map time to bytes"): the
// ID3v2 tag is skipped, a Xing or VBRI header means variable bitrate and is
// refused, and an Info header (constant bitrate) is skipped as a frame.
type Layout struct {
	// AudioStart is the first byte of playable audio.
	AudioStart int64
	Header     FrameHeader
}

type FrameHeader struct {
	Bitrate         int // bits per second
	SampleRate      int
	SamplesPerFrame int
	Length          int
	MPEG1           bool
	Mono            bool
}

func (h FrameHeader) agrees(o FrameHeader) bool {
	return h.Bitrate == o.Bitrate && h.SampleRate == o.SampleRate && h.SamplesPerFrame == o.SamplesPerFrame
}

var (
	ErrNoFrame       = errors.New("quote: no MPEG layer III frame")
	ErrVariable      = errors.New("quote: variable bitrate")
	ErrInfoDisagrees = errors.New("quote: Info frame disagrees")
)

// ByteAt is the byte where ms of audio begins: AudioStart + ms × bitrate ÷ 8000.
func (l Layout) ByteAt(ms int64) int64 {
	return l.AudioStart + max(0, ms)*int64(l.Header.Bitrate)/8000
}

// MsAt is the time at a byte offset, the inverse of ByteAt.
func (l Layout) MsAt(offset int64) int64 {
	return (offset - l.AudioStart) * 8000 / int64(l.Header.Bitrate)
}

// ID3End is where audio may begin after an ID3v2 tag at the start of b: 0
// when there is none. It needs the first 10 bytes.
func ID3End(b []byte) int64 {
	if len(b) < 10 || b[0] != 'I' || b[1] != 'D' || b[2] != '3' {
		return 0
	}
	size := int64(b[6]&0x7F)<<21 | int64(b[7]&0x7F)<<14 | int64(b[8]&0x7F)<<7 | int64(b[9]&0x7F)
	end := 10 + size
	if b[5]&0x10 != 0 {
		end += 10
	}
	return end
}

// ParseLayout reads the layout from bytes that begin at file offset base and
// hold the first audio frame (from ID3End on). Only the first 8 KB after the
// tag are searched for it.
func ParseLayout(b []byte, base, id3End int64) (Layout, error) {
	from := int(id3End - base)
	if from < 0 || from > len(b) {
		return Layout{}, ErrNoFrame
	}
	offset, header, ok := FirstFrame(b, from, min(len(b), from+8192))
	if !ok {
		return Layout{}, ErrNoFrame
	}
	sideInfo := 17
	switch {
	case header.MPEG1 && !header.Mono:
		sideInfo = 32
	case !header.MPEG1 && header.Mono:
		sideInfo = 9
	}
	tag := ascii4(b, offset+4+sideInfo)
	if tag == "Xing" || ascii4(b, offset+36) == "VBRI" {
		return Layout{}, ErrVariable
	}
	audioStart := offset
	if tag == "Info" {
		audioStart = offset + header.Length
		next, ok := frameHeader(b, audioStart)
		if !ok || !next.agrees(header) {
			return Layout{}, ErrInfoDisagrees
		}
	}
	return Layout{AudioStart: base + int64(audioStart), Header: header}, nil
}

// FirstFrame is the first offset in b[from:limit] where two valid frame
// headers follow one another.
func FirstFrame(b []byte, from, limit int) (int, FrameHeader, bool) {
	end := min(limit, len(b))
	for offset := max(0, from); offset+4 <= end; offset++ {
		h, ok := frameHeader(b, offset)
		if !ok {
			continue
		}
		if next, ok := frameHeader(b, offset+h.Length); ok && next.SampleRate == h.SampleRate && next.MPEG1 == h.MPEG1 {
			return offset, h, true
		}
	}
	return 0, FrameHeader{}, false
}

// CheckedFrames walks frames from `from` to the end of b, and reports whether
// every whole frame agrees with h: a bitrate change in the middle (an
// inserted ad encoded differently) breaks the time formula.
func CheckedFrames(b []byte, from int, h FrameHeader) bool {
	count := 0
	for offset := from; offset+4 <= len(b); {
		frame, ok := frameHeader(b, offset)
		if !ok {
			return len(b)-offset < h.Length+4 && count > 0
		}
		if !frame.agrees(h) {
			return false
		}
		count++
		offset += frame.Length
	}
	return true
}

func frameHeader(b []byte, offset int) (FrameHeader, bool) {
	if offset < 0 || offset+4 > len(b) {
		return FrameHeader{}, false
	}
	b1, b2, b3 := b[offset+1], b[offset+2], b[offset+3]
	if b[offset] != 0xFF || b1&0xE0 != 0xE0 {
		return FrameHeader{}, false
	}
	version := (b1 >> 3) & 0x03 // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5, 1 reserved
	layer := (b1 >> 1) & 0x03   // 1 = layer III
	if version == 1 || layer != 1 {
		return FrameHeader{}, false
	}
	bitrateIndex := int(b2 >> 4)
	sampleRateIndex := int((b2 >> 2) & 0x03)
	if bitrateIndex == 0 || bitrateIndex >= 15 || sampleRateIndex >= 3 {
		return FrameHeader{}, false
	}
	mpeg1 := version == 3
	bitrates := [15]int{0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160}
	if mpeg1 {
		bitrates = [15]int{0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320}
	}
	rates := [3]int{44_100, 48_000, 32_000}
	shift := 0
	if !mpeg1 {
		shift = 1
		if version == 0 {
			shift = 2
		}
	}
	sampleRate := rates[sampleRateIndex] >> shift
	bitrate := bitrates[bitrateIndex] * 1000
	padding := int((b2 >> 1) & 0x01)
	k, spf := 72, 576
	if mpeg1 {
		k, spf = 144, 1152
	}
	length := k*bitrate/sampleRate + padding
	if length <= 4 {
		return FrameHeader{}, false
	}
	return FrameHeader{Bitrate: bitrate, SampleRate: sampleRate, SamplesPerFrame: spf, Length: length, MPEG1: mpeg1, Mono: b3>>6 == 3}, true
}

func ascii4(b []byte, offset int) string {
	if offset < 0 || offset+4 > len(b) {
		return ""
	}
	return string(b[offset : offset+4])
}
