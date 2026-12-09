package email

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestSMTPBuildMessage_Base64AndHeaderSanitization(t *testing.T) {
	p := NewSMTPProvider(EmailConfig{
		FromName:  "Trunc\r\nBcc: evil@example.com",
		FromEmail: "noreply@trunc.io",
	})

	textBody := "Hello\r\n--fake-boundary\r\nWorld"
	htmlBody := "<p>Hello\r\n.\r\nWorld</p>"
	msg := p.buildMessage(
		"noreply@trunc.io",
		"user@example.com",
		"Hello\r\nBcc: attacker@example.com",
		htmlBody,
		textBody,
	)

	if strings.Contains(msg, "\nBcc:") {
		t.Fatalf("expected CR/LF header injection to be stripped, got:\n%s", msg)
	}
	if !strings.Contains(msg, "Content-Transfer-Encoding: base64") {
		t.Fatalf("expected base64 encoding, got:\n%s", msg)
	}
	if strings.Contains(msg, "--fake-boundary") {
		t.Fatalf("expected raw boundary string not to appear in encoded body, got:\n%s", msg)
	}
	wantText := base64.StdEncoding.EncodeToString([]byte(textBody))
	if !strings.Contains(msg, wantText) {
		t.Fatalf("expected base64 text body %q in message, got:\n%s", wantText, msg)
	}
}

func TestRandomMIMEBoundary_Unique(t *testing.T) {
	b1 := randomMIMEBoundary()
	b2 := randomMIMEBoundary()
	if b1 == "" || b1 == b2 {
		t.Fatalf("expected distinct random boundaries, got %q and %q", b1, b2)
	}
}
