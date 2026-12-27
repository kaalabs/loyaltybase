package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

const (
	headerEdgeSecret     = "X-LB-Edge-Secret"
	headerTargetURL      = "X-LB-Target-URL"
	headerTSUserLogin    = "X-LB-TS-User-Login"
	headerTSUserID       = "X-LB-TS-User-ID"
	headerTSNodeID       = "X-LB-TS-Node-ID"
	headerTSNodeName     = "X-LB-TS-Node-Name"
	headerTSIsTagged     = "X-LB-TS-Is-Tagged"
	maxRequestBodyBytes  = 26 * 1024 * 1024
)

type statusEvent struct {
	Event        string   `json:"event"`
	AuthURL      string   `json:"authURL,omitempty"`
	FQDN         string   `json:"fqdn,omitempty"`
	OwnerLogin   string   `json:"ownerLogin,omitempty"`
	HTTPSEnabled bool     `json:"httpsEnabled,omitempty"`
	TailscaleIPs []string `json:"tailscaleIPs,omitempty"`
	Message      string   `json:"message,omitempty"`
}

type eventEmitter struct {
	mu  sync.Mutex
	enc *json.Encoder
}

func newEventEmitter(w io.Writer) *eventEmitter {
	return &eventEmitter{enc: json.NewEncoder(w)}
}

func (e *eventEmitter) emit(ev statusEvent) {
	e.mu.Lock()
	defer e.mu.Unlock()
	_ = e.enc.Encode(ev)
}

type peerIdentity struct {
	UserLogin string
	UserID    string
	NodeID    string
	NodeName  string
	IsTagged  bool
}

type whoIsFunc func(ctx context.Context, remoteAddr string) (peerIdentity, error)

func newEdgeProxyHandler(upstreamUnixPath, edgeSecret string, lookup whoIsFunc) http.Handler {
	targetURL, _ := url.Parse("http://loyaltybase.local")
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "unix", upstreamUnixPath)
		},
		MaxIdleConns:          16,
		IdleConnTimeout:       60 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
		DisableCompression:    true,
	}

	proxy := &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(targetURL)
			pr.Out.Host = "loyaltybase.local"
		},
		Transport:     transport,
		FlushInterval: -1, // Immediate flushing for SSE (/api/v1/events).
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			if errors.Is(err, context.Canceled) {
				return
			}
			fmt.Fprintf(os.Stderr, "upstream proxy error: %v\n", err)
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.WriteHeader(http.StatusBadGateway)
			_, _ = w.Write([]byte(`{"error":"upstream_unavailable","message":"LoyaltyBase server is unavailable."}`))
		},
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		identity, err := lookup(r.Context(), r.RemoteAddr)
		if err != nil {
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte(`{"error":"whois_failed","message":"Unable to verify Tailscale peer identity."}`))
			return
		}

		// Strip any client-supplied X-LB-* headers before injecting verified edge headers.
		cloned := r.Clone(r.Context())
		for key := range cloned.Header {
			if strings.HasPrefix(strings.ToLower(key), "x-lb-") {
				cloned.Header.Del(key)
			}
		}
		cloned.Header.Set(headerEdgeSecret, edgeSecret)
		cloned.Header.Set(headerTSUserLogin, identity.UserLogin)
		cloned.Header.Set(headerTSUserID, identity.UserID)
		cloned.Header.Set(headerTSNodeID, identity.NodeID)
		cloned.Header.Set(headerTSNodeName, identity.NodeName)
		cloned.Header.Set(headerTSIsTagged, strconv.FormatBool(identity.IsTagged))

		if cloned.Body != nil {
			cloned.Body = http.MaxBytesReader(w, cloned.Body, maxRequestBodyBytes)
		}

		proxy.ServeHTTP(w, cloned)
	})
}

func newClientProxyHandler(edgeSecret string, transport http.RoundTripper, allowInsecureHTTP bool) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		supplied := strings.TrimSpace(r.Header.Get(headerEdgeSecret))
		if edgeSecret == "" || subtle.ConstantTimeCompare([]byte(supplied), []byte(edgeSecret)) != 1 {
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte(`{"error":{"code":"forbidden","message":"Invalid edge proxy secret."}}`))
			return
		}

		rawTarget := strings.TrimSpace(r.Header.Get(headerTargetURL))
		targetURL, err := url.Parse(rawTarget)
		schemeValid := err == nil && (strings.EqualFold(targetURL.Scheme, "https") || (allowInsecureHTTP && strings.EqualFold(targetURL.Scheme, "http")))
		if !schemeValid || strings.TrimSpace(targetURL.Host) == "" {
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			w.WriteHeader(http.StatusBadRequest)
			_, _ = w.Write([]byte(`{"error":{"code":"invalid_target_url","message":"X-LB-Target-URL must be a valid https:// server URL."}}`))
			return
		}

		proxy := &httputil.ReverseProxy{
			Rewrite: func(pr *httputil.ProxyRequest) {
				pr.Out.URL.Scheme = targetURL.Scheme
				pr.Out.URL.Host = targetURL.Host
				pr.Out.Host = targetURL.Host
				pr.Out.Header.Del(headerEdgeSecret)
				pr.Out.Header.Del(headerTargetURL)
			},
			Transport:     transport,
			FlushInterval: -1, // Immediate flushing for SSE (/api/v1/events).
			ErrorHandler: func(rw http.ResponseWriter, _ *http.Request, perr error) {
				if errors.Is(perr, context.Canceled) {
					return
				}
				fmt.Fprintf(os.Stderr, "client proxy error: %v\n", perr)
				rw.Header().Set("Content-Type", "application/json; charset=utf-8")
				rw.WriteHeader(http.StatusBadGateway)
				_, _ = rw.Write([]byte(`{"error":{"code":"remote_unreachable","message":"Unable to reach LoyaltyBase server over Tailscale."}}`))
			},
		}

		if r.Body != nil {
			r.Body = http.MaxBytesReader(w, r.Body, maxRequestBodyBytes)
		}
		proxy.ServeHTTP(w, r)
	})
}

func peerIdentityFromWhoIs(resp *apitype.WhoIsResponse) (peerIdentity, error) {
	if resp == nil || resp.Node == nil {
		return peerIdentity{}, errors.New("empty WhoIs response")
	}
	var login, userID string
	if resp.UserProfile != nil {
		login = strings.TrimSpace(resp.UserProfile.LoginName)
		userID = strconv.FormatInt(int64(resp.UserProfile.ID), 10)
	}
	return peerIdentity{
		UserLogin: login,
		UserID:    userID,
		NodeID:    string(resp.Node.StableID),
		NodeName:  strings.TrimSuffix(resp.Node.ComputedName, "."),
		IsTagged:  resp.Node.IsTagged(),
	}, nil
}

func isValidOwnerLogin(login, fqdn string) bool {
	trimmed := strings.TrimSpace(login)
	if trimmed == "" {
		return false
	}
	if fqdn != "" && strings.EqualFold(trimmed, strings.TrimSuffix(fqdn, ".")) {
		return false
	}
	if strings.HasSuffix(strings.ToLower(trimmed), ".ts.net") && !strings.Contains(trimmed, "@") {
		return false
	}
	return true
}

func ownerLoginFromStatus(st *ipnstate.Status, fqdn string) string {
	if st == nil || st.Self == nil {
		return ""
	}
	if user, ok := st.User[st.Self.UserID]; ok {
		candidate := strings.TrimSpace(user.LoginName)
		if isValidOwnerLogin(candidate, fqdn) {
			return candidate
		}
	}
	return ""
}

func main() {
	var (
		mode         = flag.String("mode", "server", "Operating mode: server or client")
		upstreamUnix = flag.String("upstream-unix", "", "Path to LoyaltyBase local Unix domain socket (server mode)")
		proxyUnix    = flag.String("proxy-unix", "", "Path to local Unix domain socket for outbound tailnet proxy (client mode)")
		stateDir     = flag.String("state-dir", "", "Directory for persistent Tailscale node state")
		hostname     = flag.String("hostname", "loyaltybase", "Tailnet device hostname")
		controlURL   = flag.String("control-url", "", "Optional custom control server URL (e.g. Headscale)")
		logout       = flag.Bool("logout", false, "Sign out the Tailscale node and exit")
	)
	flag.Parse()

	emitter := newEventEmitter(os.Stdout)
	normMode := strings.ToLower(strings.TrimSpace(*mode))
	if normMode != "server" && normMode != "client" {
		emitter.emit(statusEvent{Event: "error", Message: "--mode must be 'server' or 'client'"})
		os.Exit(2)
	}

	if strings.TrimSpace(*stateDir) == "" {
		emitter.emit(statusEvent{Event: "error", Message: "--state-dir is required"})
		os.Exit(2)
	}
	if !*logout && normMode == "server" && strings.TrimSpace(*upstreamUnix) == "" {
		emitter.emit(statusEvent{Event: "error", Message: "--upstream-unix is required in server mode"})
		os.Exit(2)
	}
	if !*logout && normMode == "client" && strings.TrimSpace(*proxyUnix) == "" {
		emitter.emit(statusEvent{Event: "error", Message: "--proxy-unix is required in client mode"})
		os.Exit(2)
	}

	edgeSecret := strings.TrimSpace(os.Getenv("LB_EDGE_SECRET"))
	_ = os.Unsetenv("LB_EDGE_SECRET")
	authKey := strings.TrimSpace(os.Getenv("LB_TS_AUTHKEY"))
	_ = os.Unsetenv("LB_TS_AUTHKEY")

	if !*logout && edgeSecret == "" {
		emitter.emit(statusEvent{Event: "error", Message: "LB_EDGE_SECRET environment variable is required"})
		os.Exit(2)
	}

	ctx, stopSignals := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stopSignals()

	// Monitor parent stdin EOF so this helper never leaks as an orphan if LoyaltyBase.app crashes.
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		stopSignals()
	}()

	srv := &tsnet.Server{
		Hostname:   strings.TrimSpace(*hostname),
		Dir:        strings.TrimSpace(*stateDir),
		ControlURL: strings.TrimSpace(*controlURL),
		AuthKey:    authKey,
		Logf:       func(string, ...any) {},
		UserLogf:   func(string, ...any) {},
	}
	defer func() {
		_ = srv.Close()
	}()

	if *logout {
		if err := srv.Start(); err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to start Tailscale node: %v", err)})
			os.Exit(1)
		}
		lc, err := srv.LocalClient()
		if err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to open Tailscale local client: %v", err)})
			os.Exit(1)
		}
		logoutCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		if err := lc.Logout(logoutCtx); err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to sign out: %v", err)})
			os.Exit(1)
		}
		emitter.emit(statusEvent{Event: "logged_out"})
		return
	}

	emitter.emit(statusEvent{Event: "starting"})

	if err := srv.Start(); err != nil {
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to start Tailscale node: %v", err)})
		os.Exit(1)
	}

	lc, err := srv.LocalClient()
	if err != nil {
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to access Tailscale LocalClient: %v", err)})
		os.Exit(1)
	}

	// Watch the IPN bus to emit interactive LoginURL immediately when authentication is needed.
	watchCtx, cancelWatch := context.WithCancel(ctx)
	defer cancelWatch()
	go func() {
		watcher, err := lc.WatchIPNBus(watchCtx, ipn.NotifyInitialState|ipn.NotifyNoPrivateKeys)
		if err != nil {
			return
		}
		defer watcher.Close()
		var lastAuthURL string
		for {
			n, err := watcher.Next()
			if err != nil {
				return
			}
			if n.BrowseToURL != nil && *n.BrowseToURL != "" && *n.BrowseToURL != lastAuthURL {
				lastAuthURL = *n.BrowseToURL
				emitter.emit(statusEvent{
					Event:   "needs_login",
					AuthURL: lastAuthURL,
				})
			}
		}
	}()

	status, err := srv.Up(ctx)
	if err != nil {
		if ctx.Err() != nil {
			return
		}
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Tailscale node failed to come up: %v", err)})
		os.Exit(1)
	}

	domains := srv.CertDomains()
	fqdn := ""
	if len(domains) > 0 {
		fqdn = strings.TrimSuffix(domains[0], ".")
	}

	ownerLogin := ownerLoginFromStatus(status, fqdn)
	if ownerLogin == "" {
		// On warm restart from cached state, wait briefly for the live netmap user profile.
		deadline := time.Now().Add(4 * time.Second)
		for ownerLogin == "" && time.Now().Before(deadline) && ctx.Err() == nil {
			if len(status.TailscaleIPs) > 0 {
				if who, err := lc.WhoIs(ctx, net.JoinHostPort(status.TailscaleIPs[0].String(), "1")); err == nil && who != nil && who.UserProfile != nil {
					if candidate := strings.TrimSpace(who.UserProfile.LoginName); isValidOwnerLogin(candidate, fqdn) {
						ownerLogin = candidate
						break
					}
				}
			}
			if fresh, err := lc.Status(ctx); err == nil {
				if candidate := ownerLoginFromStatus(fresh, fqdn); candidate != "" {
					ownerLogin = candidate
					break
				}
			}
			time.Sleep(250 * time.Millisecond)
		}
	}

	var ips []string
	for _, ip := range status.TailscaleIPs {
		ips = append(ips, ip.String())
	}

	if normMode == "client" {
		sockPath := strings.TrimSpace(*proxyUnix)
		if dir := filepath.Dir(sockPath); dir != "" && dir != "." {
			_ = os.MkdirAll(dir, 0o700)
		}
		_ = os.Remove(sockPath)
		ln, err := net.Listen("unix", sockPath)
		if err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to bind client proxy socket: %v", err)})
			os.Exit(1)
		}
		defer func() {
			_ = ln.Close()
			_ = os.Remove(sockPath)
		}()
		if err := os.Chmod(sockPath, 0o600); err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to set client proxy socket permissions: %v", err)})
			os.Exit(1)
		}

		tsClient := srv.HTTPClient()
		handler := newClientProxyHandler(edgeSecret, tsClient.Transport, false)
		httpServer := &http.Server{
			Handler:           handler,
			ReadHeaderTimeout: 10 * time.Second,
			// WriteTimeout is intentionally 0 so long-lived SSE (/api/v1/events) streams stay open.
		}
		go func() {
			<-ctx.Done()
			shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			_ = httpServer.Shutdown(shutdownCtx)
		}()

		emitter.emit(statusEvent{
			Event:        "running",
			FQDN:         fqdn,
			OwnerLogin:   ownerLogin,
			HTTPSEnabled: false,
			TailscaleIPs: ips,
		})

		if err := httpServer.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Client proxy server error: %v", err)})
			os.Exit(1)
		}
		return
	}

	if len(domains) == 0 {
		emitter.emit(statusEvent{
			Event:        "https_disabled",
			OwnerLogin:   ownerLogin,
			HTTPSEnabled: false,
			TailscaleIPs: ips,
			Message:      "Enable MagicDNS and HTTPS Certificates in your Tailscale admin console to allow secure iOS connections.",
		})
		<-ctx.Done()
		return
	}

	ln, err := srv.ListenTLS("tcp", ":443")
	if err != nil {
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to bind Tailscale HTTPS listener: %v", err)})
		os.Exit(1)
	}
	defer func() {
		_ = ln.Close()
	}()

	// Pre-warm the Let's Encrypt certificate in the background so the first iOS TLS handshake is fast.
	go func() {
		warmCtx, cancel := context.WithTimeout(ctx, 45*time.Second)
		defer cancel()
		_, _, _ = lc.CertPair(warmCtx, fqdn)
	}()

	handler := newEdgeProxyHandler(*upstreamUnix, edgeSecret, func(reqCtx context.Context, remoteAddr string) (peerIdentity, error) {
		who, err := lc.WhoIs(reqCtx, remoteAddr)
		if err != nil {
			return peerIdentity{}, err
		}
		return peerIdentityFromWhoIs(who)
	})

	httpServer := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		// WriteTimeout is intentionally 0 so long-lived SSE (/api/v1/events) streams stay open.
	}

	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = httpServer.Shutdown(shutdownCtx)
	}()

	emitter.emit(statusEvent{
		Event:        "running",
		FQDN:         fqdn,
		OwnerLogin:   ownerLogin,
		HTTPSEnabled: true,
		TailscaleIPs: ips,
	})

	if err := httpServer.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("HTTPS server error: %v", err)})
		os.Exit(1)
	}
}
