package services

import (
	"strings"
	"testing"
)

// Both shortener implementations must accept the same custom slugs: 3-15
// letters or numbers, matching the VARCHAR(15) short_code columns.
func TestValidateCustomCode(t *testing.T) {
	cases := []struct {
		code string
		want error
	}{
		{"abc", nil},
		{"christmasgame", nil},
		{strings.Repeat("a", 15), nil},
		{"Launch2026", nil},
		{"ab", ErrInvalidCustomCodeLength},
		{strings.Repeat("a", 16), ErrInvalidCustomCodeLength},
		{"launch-party", ErrInvalidCustomCodeCharacters},
		{"my link", ErrInvalidCustomCodeCharacters},
		{"Dashboard", ErrReservedCustomCode},
	}

	validators := map[string]func(string) error{
		"ShortenerService":          (&ShortenerService{}).validateCustomCode,
		"OptimizedShortenerService": (&OptimizedShortenerService{}).validateCustomCode,
	}

	for name, validate := range validators {
		for _, tc := range cases {
			if got := validate(tc.code); got != tc.want {
				t.Errorf("%s.validateCustomCode(%q) = %v, want %v", name, tc.code, got, tc.want)
			}
		}
	}
}
