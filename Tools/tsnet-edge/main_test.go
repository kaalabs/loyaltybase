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
	"time"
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
		{"tagged-devices", "loyaltybase.tailb31ee7.ts.net", false},
		{"tagged-devices@tailnet", "loyaltybase.tailb31ee7.ts.net", false},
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

func TestValidateModeFlagsBothAndUnixClientProxy(t *testing.T) {
	if err := validateModeFlags("both", false, "/tmp/ts", "/tmp/up.sock", "/tmp/proxy.sock"); err != nil {
		t.Fatalf("expected valid both flags, got: %v", err)
	}
	if err := validateModeFlags("both", false, "/tmp/ts", "", "/tmp/proxy.sock"); err == nil {
		t.Fatalf("expected error when --upstream-unix missing in both mode")
	}
	if err := validateModeFlags("both", false, "/tmp/ts", "/tmp/up.sock", ""); err == nil {
		t.Fatalf("expected error when --proxy-unix missing in both mode")
	}
	if err := validateModeFlags("invalid", false, "/tmp/ts", "/tmp/up.sock", "/tmp/proxy.sock"); err == nil {
		t.Fatalf("expected error for invalid mode")
	}

	remote := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"dualMode":true}`))
	}))
	defer remote.Close()

	tmpDir, err := os.MkdirTemp("/tmp", "lb-dual-*")
	if err != nil {
		t.Fatalf("mkdir temp: %v", err)
	}
	defer os.RemoveAll(tmpDir)
	proxySock := filepath.Join(tmpDir, "client-proxy.sock")

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	srv, ln, cleanup, err := bindClientProxyServer(ctx, proxySock, "dual-secret", remote.Client().Transport, true)
	if err != nil {
		t.Fatalf("bindClientProxyServer: %v", err)
	}
	defer cleanup()
	go func() { _ = srv.Serve(ln) }()

	unixClient := &http.Client{
		Transport: &http.Transport{
			DialContext: func(dctx context.Context, _, _ string) (net.Conn, error) {
				var d net.Dialer
				return d.DialContext(dctx, "unix", proxySock)
			},
		},
	}
	req, err := http.NewRequest(http.MethodGet, "http://loyaltybase.local/api/v1/info", nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set(headerEdgeSecret, "dual-secret")
	req.Header.Set(headerTargetURL, remote.URL)
	resp, err := unixClient.Do(req)
	if err != nil {
		t.Fatalf("unix proxy request failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 OK over unified unix client proxy, got %d", resp.StatusCode)
	}
	body, _ := io.ReadAll(resp.Body)
	if string(body) != `{"dualMode":true}` {
		t.Fatalf("unexpected proxy body: %s", string(body))
	}
}

func TestStateDirLockPreventsConcurrentDuplicateNodeKeys(t *testing.T) {
	tmpDir, err := os.MkdirTemp("/tmp", "lb-lock-*")
	if err != nil {
		t.Fatalf("mkdir temp: %v", err)
	}
	defer os.RemoveAll(tmpDir)

	lock1, err := acquireStateDirLock(context.Background(), tmpDir, 500*time.Millisecond)
	if err != nil {
		t.Fatalf("first lock failed: %v", err)
	}

	// Second concurrent attempt must fail after timeout while lock1 is held
	if lock2, err := acquireStateDirLock(context.Background(), tmpDir, 200*time.Millisecond); err == nil {
		releaseStateDirLock(lock2)
		releaseStateDirLock(lock1)
		t.Fatalf("expected second lock attempt to fail while first is held")
	}

	// Once lock1 is released, lock2 succeeds immediately
	releaseStateDirLock(lock1)
	lock2, err := acquireStateDirLock(context.Background(), tmpDir, 500*time.Millisecond)
	if err != nil {
		t.Fatalf("lock after release failed: %v", err)
	}
	releaseStateDirLock(lock2)
}
