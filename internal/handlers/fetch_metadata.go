package handlers

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"golang.org/x/net/html"
)

type ogMetadata struct {
	OGTitle       string `json:"og_title"`
	OGDescription string `json:"og_description"`
	OGImage       string `json:"og_image"`
	Title         string `json:"title"`
}

var cgnatCIDR = func() *net.IPNet {
	_, cidr, _ := net.ParseCIDR("100.64.0.0/10")
	return cidr
}()

// isPrivateOrReservedIP reports whether ip falls in a private, loopback,
// link-local, CGNAT, or other non-routable range — including the cloud metadata
// address 169.254.169.254 — that fetch-metadata must never be allowed to reach.
func isPrivateOrReservedIP(ip net.IP) bool {
	if ip4 := ip.To4(); ip4 != nil {
		ip = ip4
	}
	if ip.IsLoopback() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() ||
		ip.IsUnspecified() || ip.IsPrivate() || ip.IsMulticast() {
		return true
	}
	if cgnatCIDR != nil && cgnatCIDR.Contains(ip) {
		return true
	}
	return false
}

// safeMetadataDialer resolves the hostname itself and connects directly to the
// validated IP, so a host that resolves to a private IP (or rebinds DNS between
// our check and the real connection) can never be reached via this client.
func safeMetadataDialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}

	ips, err := net.DefaultResolver.LookupIP(ctx, "ip", host)
	if err != nil {
		return nil, err
	}

	var target net.IP
	for _, ip := range ips {
		if !isPrivateOrReservedIP(ip) {
			target = ip
			break
		}
	}
	if target == nil {
		return nil, errors.New("no routable public IP found for host")
	}

	dialer := &net.Dialer{Timeout: 5 * time.Second}
	return dialer.DialContext(ctx, network, net.JoinHostPort(target.String(), port))
}

var metadataHTTPClient = &http.Client{
	Transport: &http.Transport{
		DialContext: safeMetadataDialContext,
	},
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 3 {
			return errors.New("too many redirects")
		}
		if req.URL.Scheme != "http" && req.URL.Scheme != "https" {
			return errors.New("unsupported redirect scheme")
		}
		if port := req.URL.Port(); port != "" && port != "80" && port != "443" {
			return errors.New("unsupported redirect port")
		}
		return nil
	},
}

// FetchURLMetadata fetches OG metadata from a URL and returns it as JSON.
// Used by the frontend to auto-fill OG fields when a destination URL is entered.
// Returns an empty object on any error so the user flow is never blocked.
func (h *Handler) FetchURLMetadata(c *gin.Context) {
	rawURL := c.Query("url")
	if rawURL == "" {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}

	parsed, err := url.ParseRequestURI(rawURL)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Hostname() == "" {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}
	if port := parsed.Port(); port != "" && port != "80" && port != "443" {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}
	if ip := net.ParseIP(parsed.Hostname()); ip != nil && isPrivateOrReservedIP(ip) {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}

	safeURL := (&url.URL{
		Scheme:   parsed.Scheme,
		Host:     parsed.Host,
		Path:     parsed.Path,
		RawPath:  parsed.RawPath,
		RawQuery: parsed.RawQuery,
	}).String()

	ctx, cancel := context.WithTimeout(c.Request.Context(), 5*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, safeURL, nil)
	if err != nil {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (compatible; TruncBot/1.0)")
	req.Header.Set("Accept", "text/html,application/xhtml+xml")

	resp, err := metadataHTTPClient.Do(req)
	if err != nil || resp.StatusCode < 200 || resp.StatusCode >= 300 {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}
	defer resp.Body.Close()

	// Limit body read to 512 KB to avoid reading huge pages
	body, err := io.ReadAll(io.LimitReader(resp.Body, 512*1024))
	if err != nil {
		c.JSON(http.StatusOK, ogMetadata{})
		return
	}

	meta := parseOGMetadata(body)
	c.JSON(http.StatusOK, meta)
}

func parseOGMetadata(body []byte) ogMetadata {
	var meta ogMetadata
	tokenizer := html.NewTokenizer(strings.NewReader(string(body)))

	for {
		tt := tokenizer.Next()
		if tt == html.ErrorToken {
			break
		}

		token := tokenizer.Token()

		switch tt {
		case html.StartTagToken, html.SelfClosingTagToken:
			switch token.Data {
			case "meta":
				var property, name, content string
				for _, attr := range token.Attr {
					switch attr.Key {
					case "property":
						property = attr.Val
					case "name":
						name = attr.Val
					case "content":
						content = attr.Val
					}
				}
				switch property {
				case "og:title":
					if meta.OGTitle == "" {
						meta.OGTitle = content
					}
				case "og:description":
					if meta.OGDescription == "" {
						meta.OGDescription = content
					}
				case "og:image":
					if meta.OGImage == "" {
						meta.OGImage = content
					}
				}
				// twitter:title / twitter:description as fallbacks
				if property == "twitter:title" && meta.OGTitle == "" {
					meta.OGTitle = content
				}
				if name == "description" && meta.OGDescription == "" {
					meta.OGDescription = content
				}

			case "title":
				if meta.Title == "" {
					// Read the text content of the <title> tag
					tokenizer.Next()
					t := tokenizer.Token()
					if t.Type == html.TextToken {
						meta.Title = strings.TrimSpace(t.Data)
					}
				}

			case "head":
				// skip — just keep parsing

			case "body":
				// Stop once we hit the body — all OG tags are in <head>
				return meta
			}
		}
	}
	return meta
}
