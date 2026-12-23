package quote

import (
	"strings"
	"unicode"
)

// latinBase folds U+00C0 to U+017F (Latin-1 Supplement letters and Latin
// Extended-A) to their unaccented ASCII letter, as Foundation's
// diacritic-insensitive folding does; '.' means the letter has no
// decomposition and is only lowercased. Generated from Unicode NFKD with the
// marks removed. golang.org/x/text is not allowed here (the box builds with
// GOPROXY=off), so this table stands in for it over the ranges English and
// most European transcripts use.
const latinBase = "" +
	"aaaaaa.ceeeeiiii.nooooo..uuuuy..aaaaaa.ceeeeiiii.nooooo..uuuuy.y" + // U+00C0–U+00FF
	"aaaaaaccccccccdd..eeeeeeeeeegggggggghh..iiiiiiiii...jjkk.llllll." + // U+0100–U+013F
	"...nnnnnn...oooooo..rrrrrrsssssssstttt..uuuuuuuuuuuuwwyyyzzzzzzs" //   U+0140–U+017F

// foldSpecial are the compatibility forms (NFKC) and multi-letter folds in
// the same ranges.
var foldSpecial = map[rune]string{
	0x00A0: " ", 0x00AA: "a", 0x00BA: "o", 0x00B2: "2", 0x00B3: "3", 0x00B9: "1",
	0x00BC: "1 4", 0x00BD: "1 2", 0x00BE: "3 4", 0x00B5: "μ",
	0x00DF: "ss", // ß: case folding
	0x0132: "ij", 0x0133: "ij", 0x013F: "l ", 0x0140: "l ", 0x0149: "n", 0x017F: "s",
}

// fold is TextFolding.folded without the final split: case, accents and
// width folded. Characters that are not letters or digits are left for the
// split.
func fold(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		switch {
		case foldSpecial[r] != "":
			b.WriteString(foldSpecial[r])
		case r >= 0xC0 && r <= 0x17F && latinBase[r-0xC0] != '.':
			b.WriteByte(latinBase[r-0xC0])
		case r >= 0xFF01 && r <= 0xFF5E: // fullwidth ASCII (NFKC)
			b.WriteRune(unicode.ToLower(r - 0xFEE0))
		case r == 0x3000: // ideographic space
			b.WriteByte(' ')
		case unicode.Is(unicode.Mn, r):
			// A combining accent on decomposed input: NFKC would have composed
			// it and the diacritic fold removed it.
		default:
			b.WriteRune(unicode.ToLower(r))
		}
	}
	return b.String()
}
