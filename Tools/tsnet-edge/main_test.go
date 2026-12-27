package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestEdgeProxyStripsSpoofedHeadersAndInjectsVerifiedWhoIs(t *testing.T) {
	tmpDir, err := os.MkdirTemp("/tmp", "lb-edge-*")
	if err != nil {
		t.Fatalf("mkdir temp: %v", err)
	}
	defer os.RemoveAll(tmpDir)
	sockPath := filepath.Join(tmpDir, "u.sock")
	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		t.Fatalf("listen unix: %v", err)
	}
	defer ln.Close()

	var receivedHeaders http.Header
	upstream := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			receivedHeaders = r.Header.Clone()
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"ok":true}`))
		}),
	}
	go func() { _ = upstream.Serve(ln) }()
	defer upstream.Close()

	handler := newEdgeProxyHandler(sockPath, "real-edge-secret", func(_ context.Context, _ string) (peerIdentity, error) {
		return peerIdentity{
			UserLogin: "owner@example.com",
			UserID:    "42",
			NodeID:    "node-stable-1",
			NodeName:  "iphone",
			IsTagged:  false,
		}, nil
	})

	req := httptest.NewRequest(http.MethodGet, "https://loyaltybase.tail.ts.net/api/v1/info", nil)
	// Attempt to spoof edge headers from the client side.
	req.Header.Set("X-LB-Edge-Secret", "spoofed-secret")
	req.Header.Set("X-LB-TS-User-Login", "attacker@example.com")
	req.Header.Set("X-LB-Extra-Spoof", "evil")
	req.Header.Set("Authorization", "Bearer my-device-token")

	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 OK, got %d (%s)", rec.Code, rec.Body.String())
	}
	if got := receivedHeaders.Get(headerEdgeSecret); got != "real-edge-secret" {
		t.Fatalf("expected verified edge secret, got %q", got)
	}
	if got := receivedHeaders.Get(headerTSUserLogin); got != "owner@example.com" {
		t.Fatalf("expected verified login, got %q", got)
	}
	if got := receivedHeaders.Get(headerTSNodeID); got != "node-stable-1" {
		t.Fatalf("expected node ID, got %q", got)
	}
	if got := receivedHeaders.Get(headerTSIsTagged); got != "false" {
		t.Fatalf("expected isTagged=false, got %q", got)
	}
	if got := receivedHeaders.Get("X-LB-Extra-Spoof"); got != "" {
		t.Fatalf("expected spoofed X-LB-* header to be stripped, got %q", got)
	}
	if got := receivedHeaders.Get("Authorization"); got != "Bearer my-device-token" {
		t.Fatalf("expected Authorization header to pass through, got %q", got)
	}
}

func TestEdgeProxyFailsClosedWhenWhoIsErrors(t *testing.T) {
	handler := newEdgeProxyHandler("/nonexistent.sock", "secret", func(_ context.Context, _ string) (peerIdentity, error) {
		return peerIdentity{}, errors.New("whois lookup failed")
	})

	req := httptest.NewRequest(http.MethodGet, "https://loyaltybase.tail.ts.net/api/v1/info", nil)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 Forbidden on WhoIs failure, got %d", rec.Code)
	}
	body, _ := io.ReadAll(rec.Result().Body)
	if len(body) == 0 {
		t.Fatalf("expected JSON error body")
	}
}

func TestIsValidOwnerLogin(t *testing.T) {
	cases := []struct {
		login string
		fqdn  string
		want  bool
	}{
		{"kaalabs@github", "loyaltybase.tailb31ee7.ts.net", true},
		{"alice@example.com", "loyaltybase.tailb31ee7.ts.net", true},
		{"loyaltybase.tailb31ee7.ts.net", "loyaltybase.tailb31ee7.ts.net", false},
		{"other.tailb31ee7.ts.net", "loyaltybase.tailb31ee7.ts.net", false},
		{"", "loyaltybase.tailb31ee7.ts.net", false},
		{"   ", "loyaltybase.tailb31ee7.ts.net", false},
	}
	for _, tc := range cases {
		if got := isValidOwnerLogin(tc.login, tc.fqdn); got != tc.want {
			t.Errorf("isValidOwnerLogin(%q, %q) = %v, want %v", tc.login, tc.fqdn, got, tc.want)
		}
	}
}

func TestClientProxyValidatesSecretAndTargetAndForwardsRequests(t *testing.T) {
	var seenAuth string
	var seenSecret string
	var seenTarget string
	var seenPath string
	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenAuth = r.Header.Get("Authorization")
		seenSecret = r.Header.Get(headerEdgeSecret)
		seenTarget = r.Header.Get(headerTargetURL)
		seenPath = r.URL.RequestURI()
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"latestRevision":9}`))
	}))
	defer remote.Close()

	handler := newClientProxyHandler("client-edge-secret", remote.Client().Transport, true)

	// Missing secret -> 403
	reqBad := httptest.NewRequest(http.MethodGet, "/api/v1/info", nil)
	reqBad.Header.Set(headerTargetURL, remote.URL)
	recBad := httptest.NewRecorder()
	handler.ServeHTTP(recBad, reqBad)
	if recBad.Code != http.StatusForbidden {
		t.Fatalf("expected 403 Forbidden for missing secret, got %d", recBad.Code)
	}

	// Invalid target URL -> 400
	reqNoTarget := httptest.NewRequest(http.MethodGet, "/api/v1/info", nil)
	reqNoTarget.Header.Set(headerEdgeSecret, "client-edge-secret")
	reqNoTarget.Header.Set(headerTargetURL, "ftp://invalid")
	recNoTarget := httptest.NewRecorder()
	handler.ServeHTTP(recNoTarget, reqNoTarget)
	if recNoTarget.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 Bad Request for invalid target URL, got %d", recNoTarget.Code)
	}

	// Valid request forwards Authorization and path while stripping internal proxy headers
	reqOK := httptest.NewRequest(http.MethodGet, "/api/v1/changes?since=4", nil)
	reqOK.Header.Set(headerEdgeSecret, "client-edge-secret")
	reqOK.Header.Set(headerTargetURL, remote.URL)
	reqOK.Header.Set("Authorization", "Bearer dev-token-123")
	recOK := httptest.NewRecorder()
	handler.ServeHTTP(recOK, reqOK)
	if recOK.Code != http.StatusOK {
		t.Fatalf("expected 200 OK, got %d (%s)", recOK.Code, recOK.Body.String())
	}
	if seenAuth != "Bearer dev-token-123" {
		t.Fatalf("expected Authorization header forwarded, got %q", seenAuth)
	}
	if seenSecret != "" || seenTarget != "" {
		t.Fatalf("expected internal proxy headers stripped, got secret=%q target=%q", seenSecret, seenTarget)
	}
	if seenPath != "/api/v1/changes?since=4" {
		t.Fatalf("expected path/query preserved, got %q", seenPath)
	}
}
