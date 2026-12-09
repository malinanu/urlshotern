package handlers

import (
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
)

func TestIsPrivateOrReservedIP(t *testing.T) {
	cases := []struct {
		ip      string
		private bool
	}{
		{"127.0.0.1", true},
		{"10.0.0.1", true},
		{"172.16.0.1", true},
		{"192.168.1.1", true},
		{"169.254.169.254", true},
		{"100.64.0.1", true},
		{"::1", true},
		{"fe80::1", true},
		{"8.8.8.8", false},
		{"1.1.1.1", false},
	}

	for _, tc := range cases {
		ip := net.ParseIP(tc.ip)
		if ip == nil {
			t.Fatalf("failed to parse IP %s", tc.ip)
		}
		if got := isPrivateOrReservedIP(ip); got != tc.private {
			t.Errorf("isPrivateOrReservedIP(%s) = %v, want %v", tc.ip, got, tc.private)
		}
	}
}

func TestFetchURLMetadata_BlocksPrivateAndNonStandardPorts(t *testing.T) {
	gin.SetMode(gin.TestMode)
	h := &Handler{}

	blocked := []string{
		"http://127.0.0.1/admin",
		"http://169.254.169.254/latest/meta-data/",
		"http://100.64.0.1/",
		"https://example.com:8443/",
		"file:///etc/passwd",
	}

	for _, target := range blocked {
		w := httptest.NewRecorder()
		c, _ := gin.CreateTestContext(w)
		c.Request = httptest.NewRequest(http.MethodGet, "/api/metadata?url="+target, nil)
		h.FetchURLMetadata(c)
		if w.Code != http.StatusOK {
			t.Errorf("expected 200 empty metadata for %s, got %d", target, w.Code)
		}
		if body := w.Body.String(); body != `{"og_title":"","og_description":"","og_image":"","title":""}` {
			t.Errorf("expected empty metadata for %s, got %s", target, body)
		}
	}
}

func TestMetadataHTTPClient_BlocksUnsafeRedirects(t *testing.T) {
	req, _ := http.NewRequest(http.MethodGet, "https://example.com:8443/secret", nil)
	if err := metadataHTTPClient.CheckRedirect(req, []*http.Request{{}}); err == nil {
		t.Fatal("expected redirect to non-standard port 8443 to be blocked")
	}

	ftpReq, _ := http.NewRequest(http.MethodGet, "file:///etc/passwd", nil)
	if err := metadataHTTPClient.CheckRedirect(ftpReq, []*http.Request{{}}); err == nil {
		t.Fatal("expected redirect to file:// scheme to be blocked")
	}

	okReq, _ := http.NewRequest(http.MethodGet, "https://example.com/page", nil)
	if err := metadataHTTPClient.CheckRedirect(okReq, []*http.Request{{}}); err != nil {
		t.Fatalf("expected standard HTTPS redirect to be allowed, got %v", err)
	}
}
