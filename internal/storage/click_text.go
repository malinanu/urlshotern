package storage

import (
	"strings"
	"unicode/utf8"

	"github.com/URLshorter/url-shortener/internal/models"
)

// Byte caps for the client-supplied headers stored with each click. Real
// User-Agent strings are well under 512 bytes, and 2048 is the conventional
// practical URL length. Anything longer is junk or abuse; storing it whole only
// bloats click_events.
const (
	maxClickUserAgentBytes = 1024
	maxClickReferrerBytes  = 2048
)

// clickHeaders returns event's User-Agent and Referer made safe to store. It
// does not modify event: RecordClick shares the same event with other
// goroutines (enhanced analytics), so writing to it here would race.
func clickHeaders(event *models.ClickEvent) (userAgent, referrer string) {
	return clampText(event.UserAgent, maxClickUserAgentBytes),
		clampText(event.Referrer, maxClickReferrerBytes)
}

// clampText returns s as text Postgres will accept in a TEXT column: at most
// maxBytes bytes, valid UTF-8 and free of NUL bytes, cut on a rune boundary.
//
// Postgres rejects invalid UTF-8 and NUL ("invalid byte sequence for encoding
// UTF8"), and net/http passes header bytes 0x80-0xFF through as they are, so a
// raw header can fail the insert and lose the click. Invalid sequences become
// U+FFFD; NUL bytes are dropped.
func clampText(s string, maxBytes int) string {
	if maxBytes <= 0 {
		return ""
	}
	if len(s) > maxBytes {
		// Cut first, so the scans below are bounded by maxBytes rather than by
		// the header size. Step back off a multi-byte rune split by the cut.
		cut := maxBytes
		for i := 0; i < utf8.UTFMax-1 && cut > 0 && !utf8.RuneStart(s[cut]); i++ {
			cut--
		}
		s = s[:cut]
	}
	if strings.IndexByte(s, 0) >= 0 {
		s = strings.ReplaceAll(s, "\x00", "")
	}
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "�")
		// A replacement is 3 bytes, so s can now be longer than maxBytes. It is
		// valid UTF-8 at this point, so stepping back to a rune start is enough.
		if len(s) > maxBytes {
			cut := maxBytes
			for !utf8.RuneStart(s[cut]) {
				cut--
			}
			s = s[:cut]
		}
	}
	return s
}
