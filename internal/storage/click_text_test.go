package storage

import (
	"math/rand"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/URLshorter/url-shortener/internal/models"
)

func TestClampText(t *testing.T) {
	tests := []struct {
		name string
		in   string
		max  int
		want string
	}{
		{"empty", "", 10, ""},
		{"short ascii unchanged", "Mozilla/5.0", 64, "Mozilla/5.0"},
		{"exactly max unchanged", "abcdef", 6, "abcdef"},
		{"long ascii cut to max", "abcdefgh", 6, "abcdef"},
		{"valid multibyte unchanged", "héllo 日本", 64, "héllo 日本"},
		// "日" is 3 bytes: a cut at 4 or 5 would split the second rune.
		{"cut backs off split 3-byte rune (4)", "日本語", 4, "日"},
		{"cut backs off split 3-byte rune (5)", "日本語", 5, "日"},
		{"cut on rune boundary keeps rune", "日本語", 6, "日本"},
		// "😀" is 4 bytes.
		{"cut backs off split 4-byte rune", "a😀b", 4, "a"},
		{"invalid bytes replaced", "Mozilla\xff\xfeX", 64, "Mozilla�X"},
		{"lone continuation byte replaced", "a\x80b", 64, "a�b"},
		{"truncated rune at end replaced", "ab\xe6\x97", 64, "ab�"},
		{"NUL dropped", "a\x00b\x00", 64, "ab"},
		{"NUL and invalid", "\x00\xff", 64, "�"},
		// Each \xff becomes a 3-byte U+FFFD, so 4 input bytes grow to 6+ and
		// must be cut back to max on a rune boundary.
		{"replacement growth recut", "a\xffb\xff", 4, "a�"},
		{"zero max", "abc", 0, ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := clampText(tt.in, tt.max)
			if got != tt.want {
				t.Errorf("clampText(%q, %d) = %q, want %q", tt.in, tt.max, got, tt.want)
			}
		})
	}
}

// Whatever the input, the result must be storable: within the cap, valid
// UTF-8, no NUL. Checked against random bytes, biased towards bytes that
// break UTF-8 (continuation, lead and invalid bytes) and towards NUL.
func TestClampTextAlwaysStorable(t *testing.T) {
	rng := rand.New(rand.NewSource(1)) //nolint:gosec // fixed seed so a failure reproduces; not security-sensitive
	alphabet := []byte{0x00, 'a', 'Z', '/', 0x7f, 0x80, 0xbf, 0xc2, 0xe6, 0xf0, 0xf4, 0xf8, 0xfe, 0xff}
	for i := 0; i < 20000; i++ {
		n := rng.Intn(64)
		b := make([]byte, n)
		for j := range b {
			if rng.Intn(3) == 0 {
				b[j] = byte(rng.Intn(256))
			} else {
				b[j] = alphabet[rng.Intn(len(alphabet))]
			}
		}
		maxBytes := rng.Intn(40) + 1
		got := clampText(string(b), maxBytes)
		if len(got) > maxBytes {
			t.Fatalf("clampText(%q, %d): len %d > max", b, maxBytes, len(got))
		}
		if !utf8.ValidString(got) {
			t.Fatalf("clampText(%q, %d) = %q: invalid UTF-8", b, maxBytes, got)
		}
		if strings.IndexByte(got, 0) >= 0 {
			t.Fatalf("clampText(%q, %d) = %q: contains NUL", b, maxBytes, got)
		}
		// Valid, NUL-free input within the cap must come back untouched.
		if utf8.Valid(b) && len(b) <= maxBytes && strings.IndexByte(string(b), 0) < 0 && got != string(b) {
			t.Fatalf("clampText(%q, %d) = %q: changed a value that was already storable", b, maxBytes, got)
		}
	}
}

// A 1 MB header (net/http's default limit) is cut before it is scanned.
func TestClickHeadersCapsHugeHeaders(t *testing.T) {
	huge := strings.Repeat("\xff", 1<<20)
	event := &models.ClickEvent{UserAgent: huge, Referrer: "https://example.com/?q=" + huge}

	ua, ref := clickHeaders(event)

	if len(ua) > maxClickUserAgentBytes || !utf8.ValidString(ua) {
		t.Errorf("user agent: len %d, valid %v", len(ua), utf8.ValidString(ua))
	}
	if len(ref) > maxClickReferrerBytes || !utf8.ValidString(ref) {
		t.Errorf("referrer: len %d, valid %v", len(ref), utf8.ValidString(ref))
	}
	if !strings.HasPrefix(ref, "https://example.com/?q=") {
		t.Errorf("referrer lost its prefix: %q", ref[:40])
	}
	// clickHeaders must not write to the shared event.
	if event.UserAgent != huge || event.Referrer != "https://example.com/?q="+huge {
		t.Error("clickHeaders modified the event")
	}
}

func BenchmarkClampTextTypicalUserAgent(b *testing.B) {
	ua := "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
	for i := 0; i < b.N; i++ {
		_ = clampText(ua, maxClickUserAgentBytes)
	}
}
