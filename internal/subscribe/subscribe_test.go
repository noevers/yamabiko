// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package subscribe

import (
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestParseURI(t *testing.T) {
	n, err := ParseURI("tsubasa://p%40ss@1.2.3.4:443?obfs=tls&transport=tcp&sni=www.bing.com#Tokyo")
	if err != nil {
		t.Fatal(err)
	}
	if n.Password != "p@ss" {
		t.Errorf("password = %q, want p@ss", n.Password)
	}
	if n.Server != "1.2.3.4:443" || n.Transport != "tcp" || n.SNI != "www.bing.com" {
		t.Errorf("node = %+v", n)
	}
	if !n.Obfs || n.ObfsPrefix != "tls" || n.Name != "Tokyo" {
		t.Errorf("node = %+v", n)
	}
}

func TestParseURIPreservesColonPasswordAndUniqueFallbackName(t *testing.T) {
	n, err := ParseURI("tsubasa://user:secret@example.com:443")
	if err != nil {
		t.Fatal(err)
	}
	if n.Password != "user:secret" {
		t.Fatalf("password = %q, want user:secret", n.Password)
	}
	if n.Name != "example.com:443" {
		t.Fatalf("fallback name = %q, want host:port", n.Name)
	}
}

func TestURIRoundTrip(t *testing.T) {
	for _, want := range []Node{
		{Name: "Osaka", Server: "ex.example:15300", Password: "s3cr3t", Transport: "udp"},
		{Name: "TLS-443", Server: "1.1.1.1:443", Password: "p@ss w/sym", Transport: "tcp", Obfs: true, ObfsPrefix: "tls", SNI: "a.b.com"},
		{Name: "FakeTCP", Server: "2.2.2.2:15300", Password: "pw", Transport: "faketcp"},
		{Name: "FakeTCPAuto", Server: "3.3.3.3:15300", Password: "pw", Transport: "faketcp-auto"},
	} {
		got, err := ParseURI(want.URI())
		if err != nil {
			t.Fatalf("re-parse %q: %v", want.URI(), err)
		}
		if got != want {
			t.Errorf("round-trip\n got=%+v\nwant=%+v\n(uri=%s)", got, want, want.URI())
		}
	}
}

func TestParseURIRejects(t *testing.T) {
	for _, s := range []string{
		"other://abc",                    // wrong scheme
		"tsubasa://?x=1",                 // no host
		"tsubasa://p@example.com#nop",    // no port
		"tsubasa://p@example.com:70000",  // bad port
		"tsubasa://p@h:1?transport=quic", // bad transport
		"tsubasa://p@h:1?obfs=bogus",     // bad obfs mode
		"://////",                        // garbage
	} {
		if _, err := ParseURI(s); err == nil {
			t.Errorf("ParseURI(%q) should error", s)
		}
	}
}

func TestRealityURIFieldsRoundTrip(t *testing.T) {
	want := Node{
		Name: "Reality", Server: "reality.example:443", Password: "p@ss",
		Transport: "reality", SNI: "www.example.com",
		PublicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", ShortID: "0123456789abcdef",
		Fingerprint: "chrome",
	}
	got, err := ParseURI(want.URI())
	if err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Fatalf("round trip got %+v, want %+v (uri %s)", got, want, want.URI())
	}
}

func TestParseSubscription(t *testing.T) {
	plain := "tsubasa://a@h1:443#n1\n" +
		"# a comment line, ignored\n" +
		"tsubasa://b@h2:15300?transport=udp#n2\n"
	// Plaintext.
	nodes, err := ParseSubscription([]byte(plain))
	if err != nil || len(nodes) != 2 {
		t.Fatalf("plaintext: %d nodes err=%v", len(nodes), err)
	}
	if nodes[0].Name != "n1" || nodes[1].Name != "n2" {
		t.Errorf("names = %q,%q", nodes[0].Name, nodes[1].Name)
	}
	// Base64-wrapped (the common subscription format).
	b64 := base64.StdEncoding.EncodeToString([]byte(plain))
	nodes, err = ParseSubscription([]byte(b64))
	if err != nil || len(nodes) != 2 {
		t.Fatalf("base64: %d nodes err=%v", len(nodes), err)
	}
	// Empty / no nodes -> error.
	if _, err := ParseSubscription([]byte("nothing here")); err == nil {
		t.Error("expected error for a body with no nodes")
	}
}

func TestParseSubscriptionRejectsMalformedTsubasaLine(t *testing.T) {
	body := "tsubasa://a@h1:443#ok\n" +
		"other://ignored\n" +
		"tsubasa://bad@host:443?transport=quic#bad\n"
	if _, err := ParseSubscription([]byte(body)); err == nil {
		t.Fatal("expected malformed tsubasa node to fail the import")
	}
}

func TestParseSubscriptionRejectsTooManyNodes(t *testing.T) {
	line := "tsubasa://pw@127.0.0.1:443#node\n"
	body := strings.Repeat(line, maxSubscriptionNodes+1)
	if _, err := ParseSubscription([]byte(body)); err == nil {
		t.Fatal("expected excessive node count to fail")
	}
}

func TestFetch(t *testing.T) {
	body := base64.StdEncoding.EncodeToString([]byte(
		"tsubasa://a@h1:443#Tokyo\ntsubasa://b@h2:443#Osaka\n"))
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(body))
	}))
	defer srv.Close()

	nodes, err := Fetch(context.Background(), srv.URL)
	if err != nil {
		t.Fatal(err)
	}
	if len(nodes) != 2 || nodes[0].Name != "Tokyo" || nodes[1].Name != "Osaka" {
		t.Errorf("fetched %+v", nodes)
	}
}

func TestFetchRejectsOversizedBody(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(strings.Repeat("x", maxSubscriptionBody+1)))
	}))
	defer srv.Close()

	if _, err := Fetch(context.Background(), srv.URL); err == nil {
		t.Fatal("expected oversized subscription error")
	}
}
