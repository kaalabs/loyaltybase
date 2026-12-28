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
	ClientReady  bool     `json:"clientReady,omitempty"`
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
	lower := strings.ToLower(trimmed)
	if lower == "tagged-devices" || strings.HasPrefix(lower, "tagged-devices@") {
		return false
	}
	if fqdn != "" && strings.EqualFold(trimmed, strings.TrimSuffix(fqdn, ".")) {
		return false
	}
	if strings.HasSuffix(lower, ".ts.net") && !strings.Contains(trimmed, "@") {
		return false
	}
	return true
}

func ownerLoginFromStatus(st *ipnstate.Status, fqdn string) string {
	if st == nil || st.Self == nil || st.Self.IsTagged() {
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

func bindClientProxyServer(
	ctx context.Context,
	sockPath string,
	edgeSecret string,
	transport http.RoundTripper,
	allowInsecureHTTP bool,
) (*http.Server, net.Listener, func(), error) {
	cleanPath := strings.TrimSpace(sockPath)
	if dir := filepath.Dir(cleanPath); dir != "" && dir != "." {
		_ = os.MkdirAll(dir, 0o700)
	}
	_ = os.Remove(cleanPath)
	ln, err := net.Listen("unix", cleanPath)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("bind client proxy socket: %w", err)
	}
	if err := os.Chmod(cleanPath, 0o600); err != nil {
		_ = ln.Close()
		_ = os.Remove(cleanPath)
		return nil, nil, nil, fmt.Errorf("chmod client proxy socket: %w", err)
	}

	handler := newClientProxyHandler(edgeSecret, transport, allowInsecureHTTP)
	srv := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		// WriteTimeout is intentionally 0 so long-lived SSE (/api/v1/events) streams stay open.
	}
	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdownCtx)
	}()
	cleanup := func() {
		_ = ln.Close()
		_ = os.Remove(cleanPath)
	}
	return srv, ln, cleanup, nil
}

func validateModeFlags(normMode string, logout bool, stateDir, upstreamUnix, proxyUnix string) error {
	if normMode != "server" && normMode != "client" && normMode != "both" {
		return errors.New("--mode must be 'server', 'client', or 'both'")
	}
	if strings.TrimSpace(stateDir) == "" {
		return errors.New("--state-dir is required")
	}
	if !logout && (normMode == "server" || normMode == "both") && strings.TrimSpace(upstreamUnix) == "" {
		return errors.New("--upstream-unix is required in server/both mode")
	}
	if !logout && (normMode == "client" || normMode == "both") && strings.TrimSpace(proxyUnix) == "" {
		return errors.New("--proxy-unix is required in client/both mode")
	}
	return nil
}

func acquireStateDirLock(ctx context.Context, stateDir string, waitTimeout time.Duration) (*os.File, error) {
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return nil, fmt.Errorf("create state dir: %w", err)
	}
	lockPath := filepath.Join(stateDir, ".tsnet-edge.lock")
	f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, fmt.Errorf("open state lock: %w", err)
	}
	deadline := time.Now().Add(waitTimeout)
	for {
		err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			_ = f.Truncate(0)
			_, _ = f.Seek(0, 0)
			_, _ = fmt.Fprintf(f, "%d\n", os.Getpid())
			return f, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) && !errors.Is(err, syscall.EAGAIN) {
			_ = f.Close()
			return nil, fmt.Errorf("lock state dir: %w", err)
		}
		if time.Now().After(deadline) {
			_ = f.Close()
			return nil, errors.New("another LoyaltyBase Tailscale process is already using this state directory")
		}
		select {
		case <-ctx.Done():
			_ = f.Close()
			return nil, ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

func releaseStateDirLock(f *os.File) {
	if f == nil {
		return
	}
	_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
	_ = f.Close()
}

func main() {
	var (
		mode         = flag.String("mode", "server", "Operating mode: server, client, or both")
		upstreamUnix = flag.String("upstream-unix", "", "Path to LoyaltyBase local Unix domain socket (server/both mode)")
		proxyUnix    = flag.String("proxy-unix", "", "Path to local Unix domain socket for outbound tailnet proxy (client/both mode)")
		stateDir     = flag.String("state-dir", "", "Directory for persistent Tailscale node state")
		hostname     = flag.String("hostname", "loyaltybase", "Tailnet device hostname")
		controlURL   = flag.String("control-url", "", "Optional custom control server URL (e.g. Headscale)")
		logout       = flag.Bool("logout", false, "Sign out the Tailscale node and exit")
	)
	flag.Parse()

	emitter := newEventEmitter(os.Stdout)
	normMode := strings.ToLower(strings.TrimSpace(*mode))
	if err := validateModeFlags(normMode, *logout, *stateDir, *upstreamUnix, *proxyUnix); err != nil {
		emitter.emit(statusEvent{Event: "error", Message: err.Error()})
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

	// Prevent two tsnet-edge processes from opening the same state directory concurrently
	// (which causes Tailscale "duplicate node key" conflicts during mode switches or restarts).
	lockFile, err := acquireStateDirLock(ctx, strings.TrimSpace(*stateDir), 5*time.Second)
	if err != nil {
		if ctx.Err() != nil {
			return
		}
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Tailscale state lock failed: %v", err)})
		os.Exit(1)
	}
	defer releaseStateDirLock(lockFile)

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
		tsClient := srv.HTTPClient()
		clientServer, clientLn, cleanupClient, err := bindClientProxyServer(ctx, *proxyUnix, edgeSecret, tsClient.Transport, false)
		if err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to start client proxy: %v", err)})
			os.Exit(1)
		}
		defer cleanupClient()

		emitter.emit(statusEvent{
			Event:        "running",
			FQDN:         fqdn,
			OwnerLogin:   ownerLogin,
			HTTPSEnabled: false,
			ClientReady:  true,
			TailscaleIPs: ips,
		})

		if err := clientServer.Serve(clientLn); err != nil && !errors.Is(err, http.ErrServerClosed) {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Client proxy server error: %v", err)})
			os.Exit(1)
		}
		return
	}

	// Start outbound client proxy first in unified dual mode (`both`) so client sync works even if HTTPS certs are disabled.
	var clientErrCh chan error
	if normMode == "both" {
		tsClient := srv.HTTPClient()
		clientServer, clientLn, cleanupClient, err := bindClientProxyServer(ctx, *proxyUnix, edgeSecret, tsClient.Transport, false)
		if err != nil {
			emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Failed to start unified client proxy: %v", err)})
			os.Exit(1)
		}
		defer cleanupClient()
		clientErrCh = make(chan error, 1)
		go func() {
			err := clientServer.Serve(clientLn)
			if err != nil && !errors.Is(err, http.ErrServerClosed) {
				clientErrCh <- err
			} else {
				clientErrCh <- nil
			}
		}()
	}

	if len(domains) == 0 {
		msg := "Enable MagicDNS and HTTPS Certificates in your Tailscale admin console to allow secure incoming connections."
		if normMode == "both" {
			msg = "Enable MagicDNS and HTTPS Certificates in your Tailscale admin console for Tailscale Server. Outbound Tailscale Client sync remains active."
		}
		emitter.emit(statusEvent{
			Event:        "https_disabled",
			OwnerLogin:   ownerLogin,
			HTTPSEnabled: false,
			ClientReady:  normMode == "both",
			TailscaleIPs: ips,
			Message:      msg,
		})
		if clientErrCh != nil {
			select {
			case <-ctx.Done():
			case cerr := <-clientErrCh:
				if cerr != nil {
					emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Client proxy server error: %v", cerr)})
					os.Exit(1)
				}
			}
		} else {
			<-ctx.Done()
		}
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

	// Pre-warm the Let's Encrypt certificate in the background so the first iOS/desktop TLS handshake is fast.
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
		ClientReady:  normMode == "both",
		TailscaleIPs: ips,
	})

	if clientErrCh != nil {
		serverErrCh := make(chan error, 1)
		go func() {
			err := httpServer.Serve(ln)
			if err != nil && !errors.Is(err, http.ErrServerClosed) {
				serverErrCh <- err
			} else {
				serverErrCh <- nil
			}
		}()
		select {
		case serr := <-serverErrCh:
			stopSignals()
			if serr != nil {
				emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("HTTPS server error: %v", serr)})
				os.Exit(1)
			}
		case cerr := <-clientErrCh:
			stopSignals()
			if cerr != nil {
				emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("Client proxy server error: %v", cerr)})
				os.Exit(1)
			}
		}
		return
	}

	if err := httpServer.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
		emitter.emit(statusEvent{Event: "error", Message: fmt.Sprintf("HTTPS server error: %v", err)})
		os.Exit(1)
	}
}
