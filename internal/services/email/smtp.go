package email

import (
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"log"
	"mime"
	"net/mail"
	"net/smtp"
	"strings"
	"time"
)

// SMTPProvider implements email sending via SMTP
type SMTPProvider struct {
	config EmailConfig
}

// NewSMTPProvider creates a new SMTP provider
func NewSMTPProvider(config EmailConfig) *SMTPProvider {
	return &SMTPProvider{
		config: config,
	}
}

// SendEmail sends an email via SMTP with retry logic
func (s *SMTPProvider) SendEmail(to, subject, htmlBody, textBody string) error {
	maxRetries := 3
	retryDelay := 1 * time.Second

	var lastErr error
	for attempt := 1; attempt <= maxRetries; attempt++ {
		err := s.sendEmailAttempt(to, subject, htmlBody, textBody)
		if err == nil {
			if attempt > 1 {
				log.Printf("INFO [SMTP] Email sent successfully to %s on attempt %d/%d", to, attempt, maxRetries)
			}
			return nil
		}

		lastErr = err
		if attempt < maxRetries {
			log.Printf("WARN [SMTP] Failed to send email to %s (attempt %d/%d): %v - retrying in %v",
				to, attempt, maxRetries, err, retryDelay)
			time.Sleep(retryDelay)
			retryDelay *= 2 // Exponential backoff
		}
	}

	log.Printf("ERROR [SMTP] Failed to send email to %s after %d attempts: %v", to, maxRetries, lastErr)
	return fmt.Errorf("failed to send email after %d attempts: %w", maxRetries, lastErr)
}

func sanitizeHeaderValue(v string) string {
	return strings.NewReplacer("\r", "", "\n", "").Replace(v)
}

func encodeBase64MIME(s string) string {
	encoded := base64.StdEncoding.EncodeToString([]byte(s))
	var b strings.Builder
	for i := 0; i < len(encoded); i += 76 {
		end := i + 76
		if end > len(encoded) {
			end = len(encoded)
		}
		b.WriteString(encoded[i:end])
		if end < len(encoded) {
			b.WriteString("\r\n")
		}
	}
	return b.String()
}

func randomMIMEBoundary() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return fmt.Sprintf("----=_Part_%d", time.Now().UnixNano())
	}
	return "----=_Part_" + hex.EncodeToString(b)
}

// sendEmailAttempt performs a single attempt to send an email
func (s *SMTPProvider) sendEmailAttempt(to, subject, htmlBody, textBody string) error {
	if strings.ContainsAny(to, "\r\n") {
		return fmt.Errorf("invalid recipient address")
	}
	parsedTo, err := mail.ParseAddress(to)
	if err != nil {
		return fmt.Errorf("invalid recipient address: %w", err)
	}
	cleanTo := sanitizeHeaderValue(parsedTo.Address)
	cleanSubject := mime.QEncoding.Encode("utf-8", sanitizeHeaderValue(subject))
	cleanFrom := sanitizeHeaderValue(s.config.FromEmail)
	if parsedFrom, err := mail.ParseAddress(cleanFrom); err == nil {
		cleanFrom = sanitizeHeaderValue(parsedFrom.Address)
	}

	// Build email message
	msg := s.buildMessage(cleanFrom, cleanTo, cleanSubject, htmlBody, textBody)

	// Setup authentication
	auth := smtp.PlainAuth("", s.config.SMTPUsername, s.config.SMTPPassword, s.config.SMTPHost)

	// Connect to SMTP server
	addr := fmt.Sprintf("%s:%d", s.config.SMTPHost, s.config.SMTPPort)

	// For TLS connections (port 465)
	if s.config.SMTPPort == 465 {
		return s.sendWithTLS(addr, auth, cleanFrom, cleanTo, msg)
	}

	// For STARTTLS connections (port 587, 25)
	return smtp.SendMail(addr, auth, cleanFrom, []string{cleanTo}, []byte(msg))
}

// sendWithTLS sends email using direct TLS connection
func (s *SMTPProvider) sendWithTLS(addr string, auth smtp.Auth, from, to, msg string) error {
	// Create TLS config
	tlsconfig := &tls.Config{
		ServerName: s.config.SMTPHost,
		MinVersion: tls.VersionTLS12,
	}

	// Connect to server
	conn, err := tls.Dial("tcp", addr, tlsconfig)
	if err != nil {
		return fmt.Errorf("failed to connect to SMTP server: %w", err)
	}
	defer conn.Close()

	// Create SMTP client
	client, err := smtp.NewClient(conn, s.config.SMTPHost)
	if err != nil {
		return fmt.Errorf("failed to create SMTP client: %w", err)
	}
	defer client.Quit()

	// Authenticate
	if auth != nil {
		if err = client.Auth(auth); err != nil {
			return fmt.Errorf("SMTP authentication failed: %w", err)
		}
	}

	// Set sender
	if err = client.Mail(from); err != nil {
		return fmt.Errorf("failed to set sender: %w", err)
	}

	// Set recipient
	if err = client.Rcpt(to); err != nil {
		return fmt.Errorf("failed to set recipient: %w", err)
	}

	// Send email body
	w, err := client.Data()
	if err != nil {
		return fmt.Errorf("failed to open data connection: %w", err)
	}

	_, err = w.Write([]byte(msg))
	if err != nil {
		return fmt.Errorf("failed to write email body: %w", err)
	}

	err = w.Close()
	if err != nil {
		return fmt.Errorf("failed to close data connection: %w", err)
	}

	return nil
}

// buildMessage builds the email message with MIME multipart
func (s *SMTPProvider) buildMessage(from, to, subject, htmlBody, textBody string) string {
	fromHeader := fmt.Sprintf("%s <%s>", sanitizeHeaderValue(s.config.FromName), sanitizeHeaderValue(from))

	var msg strings.Builder

	// Headers
	msg.WriteString(fmt.Sprintf("From: %s\r\n", fromHeader))
	msg.WriteString(fmt.Sprintf("To: %s\r\n", sanitizeHeaderValue(to)))
	msg.WriteString(fmt.Sprintf("Subject: %s\r\n", sanitizeHeaderValue(subject)))
	msg.WriteString("MIME-Version: 1.0\r\n")

	// Multipart alternative boundary
	boundary := randomMIMEBoundary()
	msg.WriteString(fmt.Sprintf("Content-Type: multipart/alternative; boundary=\"%s\"\r\n", boundary))
	msg.WriteString("\r\n")

	// Plain text part
	if textBody != "" {
		msg.WriteString(fmt.Sprintf("--%s\r\n", boundary))
		msg.WriteString("Content-Type: text/plain; charset=UTF-8\r\n")
		msg.WriteString("Content-Transfer-Encoding: base64\r\n")
		msg.WriteString("\r\n")
		msg.WriteString(encodeBase64MIME(textBody))
		msg.WriteString("\r\n\r\n")
	}

	// HTML part
	if htmlBody != "" {
		msg.WriteString(fmt.Sprintf("--%s\r\n", boundary))
		msg.WriteString("Content-Type: text/html; charset=UTF-8\r\n")
		msg.WriteString("Content-Transfer-Encoding: base64\r\n")
		msg.WriteString("\r\n")
		msg.WriteString(encodeBase64MIME(htmlBody))
		msg.WriteString("\r\n\r\n")
	}

	// End boundary
	msg.WriteString(fmt.Sprintf("--%s--\r\n", boundary))

	return msg.String()
}
