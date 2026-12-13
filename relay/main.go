// Chatterbox runs two independent processes. Only the Mac gateway receives
// the pairing authority and the secret authorizing requests to the local API.
// The relay copies nested TLS records. It has no HTTP parser or device keys.
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"strconv"
	"sync"
	"time"
)

type config struct {
	InternetProtocol       bool
	Dev                    bool
	Role                   string
	Hosts                  []string
	Port, Reverse, Backend int
	Key, Peer, Authority   []byte
	Access                 string
	Remote                 *remoteConfig
}

func main() {
	if len(os.Args) > 1 {
		if err := publicCommand(os.Args[1:]); err != nil {
			log.Fatal(err)
		}
		return
	}
	// Anonymous pipe from the supervising daemon. EOF ends the service.
	input := bufio.NewReader(os.Stdin)
	var cfg config
	line, err := input.ReadBytes('\n')
	if err != nil || len(line) > 8192 || json.Unmarshal(line, &cfg) != nil {
		log.Fatal("Invalid local configuration")
	}
	go func() { io.Copy(io.Discard, input); os.Exit(0) }()
	if err := run(cfg); err != nil {
		log.Fatal(err)
	}
}

func local(port int) string { return net.JoinHostPort("127.0.0.1", strconv.Itoa(port)) }
func private(s string) bool {
	ip, err := netip.ParseAddr(s)
	return err == nil && ip.Is4() && (ip.IsPrivate() || ip.IsLoopback())
}

func run(cfg config) error {
	if len(cfg.Hosts) == 0 || cfg.Port < 1 || cfg.Reverse < 1 {
		return errors.New("invalid port or addresses")
	}
	reverse, err := reverseTLS(cfg)
	if err != nil {
		return err
	}
	// Bind only the selected private IPv4 interfaces, never a wildcard address.
	var listeners []net.Listener
	for _, host := range cfg.Hosts {
		if !private(host) {
			return errors.New("non-local interface refused")
		}
		l, err := net.Listen("tcp4", net.JoinHostPort(host, strconv.Itoa(cfg.Port)))
		if err != nil {
			return err
		}
		defer l.Close()
		listeners = append(listeners, &restricted{Listener: l, slots: make(chan struct{}, 48)})
	}
	switch cfg.Role {
	case "relay":
		if len(cfg.Authority) != 0 || cfg.Access != "" || cfg.Remote != nil {
			return errors.New("relay cannot receive device secrets")
		}
		ingress, err := net.Listen("tcp4", local(cfg.Reverse))
		if err != nil {
			return err
		}
		defer ingress.Close()
		if cfg.InternetProtocol {
			if len(cfg.Hosts) != 1 || cfg.Hosts[0] != "127.0.0.1" {
				return errors.New("simulation requires loopback")
			}
			return serveRemote(ingress, reverse, listeners[0])
		}
		return serveRelay(ingress, reverse, listeners)
	case "gateway":
		if cfg.Backend < 1 || len(cfg.Access) < 32 {
			return errors.New("no local API configured")
		}
		return serveGateway(cfg, reverse, listeners)
	}
	return errors.New("invalid role")
}

type restricted struct {
	net.Listener
	slots chan struct{}
}
type counted struct {
	net.Conn
	once    sync.Once
	release func()
}

func (c *counted) Close() error { c.once.Do(c.release); return c.Conn.Close() }
func (l *restricted) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		if !private(c.RemoteAddr().(*net.TCPAddr).IP.String()) {
			c.Close()
			continue
		}
		select {
		case l.slots <- struct{}{}:
			return &counted{Conn: c, release: func() { <-l.slots }}, nil
		default:
			c.Close()
		}
	}
}

func issue(key *ecdsa.PrivateKey, issuer *x509.Certificate, pub *ecdsa.PublicKey, name string, client bool) (*x509.Certificate, error) {
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 126))
	if err != nil {
		return nil, err
	}
	now := time.Now()
	tpl := &x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: name},
		NotBefore: now.Add(-5 * time.Minute), NotAfter: now.AddDate(1, 0, 0),
		BasicConstraintsValid: true, KeyUsage: x509.KeyUsageDigitalSignature}
	if issuer == nil {
		tpl.IsCA = true
		tpl.KeyUsage |= x509.KeyUsageCertSign
		tpl.NotAfter = now.AddDate(10, 0, 0)
		issuer = tpl
	} else if client {
		tpl.ExtKeyUsage = []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth}
	} else {
		tpl.ExtKeyUsage = []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}
		tpl.DNSNames = []string{name}
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, issuer, pub, key)
	if err != nil {
		return nil, err
	}
	return x509.ParseCertificate(der)
}

// The local link uses ephemeral keys. The internet link uses separately provisioned pins.
func reverseTLS(cfg config) (*tls.Config, error) {
	key, err := ecdsa.ParseRawPrivateKey(elliptic.P256(), cfg.Key)
	if err != nil {
		return nil, err
	}
	if _, err := ecdsa.ParseUncompressedPublicKey(elliptic.P256(), cfg.Peer); err != nil {
		return nil, errors.New("missing peer pin")
	}
	cert, err := issue(key, nil, &key.PublicKey, "Dev lane", false)
	if err != nil {
		return nil, err
	}
	options := &tls.Config{MinVersion: tls.VersionTLS13, SessionTicketsDisabled: true,
		Certificates: []tls.Certificate{{Certificate: [][]byte{cert.Raw}, PrivateKey: key}},
		// No public CA or DNS identity. Require exactly the public key from the parent.
		InsecureSkipVerify: true, VerifyConnection: func(state tls.ConnectionState) error {
			if len(state.PeerCertificates) == 1 {
				if key, ok := state.PeerCertificates[0].PublicKey.(*ecdsa.PublicKey); ok {
					raw, err := key.Bytes()
					if err == nil && subtle.ConstantTimeCompare(raw, cfg.Peer) == 1 {
						return nil
					}
				}
			}
			return errors.New("unknown relay peer")
		}}
	if cfg.Role == "relay" {
		options.ClientAuth = tls.RequireAnyClientCert
	}
	return options, nil
}

func serveRelay(listener net.Listener, reverse *tls.Config, fronts []net.Listener) error {
	waiting := make(chan net.Conn, 12)
	stop := make(chan error, 1)
	for _, front := range fronts {
		go func(front net.Listener) {
			for {
				c, err := front.Accept()
				if err != nil {
					stop <- err
					return
				}
				go func(c net.Conn) {
					defer c.Close()
					select {
					case tunnel := <-waiting:
						defer tunnel.Close()
						deadline := time.Now().Add(5 * time.Minute)
						c.SetDeadline(deadline)
						tunnel.SetDeadline(deadline)
						if _, err := tunnel.Write([]byte{1}); err != nil {
							return
						}
						done := make(chan struct{}, 2)
						copyStream := func(to, from net.Conn) { io.Copy(to, from); done <- struct{}{} }
						go copyStream(c, tunnel)
						go copyStream(tunnel, c)
						<-done
					case <-time.After(2 * time.Second):
						return
					}
				}(c)
			}
		}(front)
	}
	go func() {
		slots := make(chan struct{}, 24)
		for {
			raw, err := listener.Accept()
			if err != nil {
				stop <- err
				return
			}
			select {
			case slots <- struct{}{}:
			default:
				raw.Close()
				continue
			}
			go func() {
				defer func() { <-slots }()
				c := tls.Server(raw, reverse)
				c.SetDeadline(time.Now().Add(4 * time.Second))
				if c.Handshake() != nil {
					c.Close()
					return
				}
				c.SetDeadline(time.Time{})
				select {
				case waiting <- c:
				default:
					c.Close()
				}
			}()
		}
	}()
	fmt.Println("ready")
	return <-stop
}

// A small pool allows simultaneous photos, polling and chat. Connections are
// replenished on assignment, so a slow upload cannot hold all waiting sockets.
func reserve(ctx context.Context, addr string, options *tls.Config, lanes chan net.Conn) {
	for ctx.Err() == nil {
		dial := tls.Dialer{Config: options, NetDialer: &net.Dialer{Timeout: 4 * time.Second}}
		c, err := dial.DialContext(ctx, "tcp4", addr)
		if err == nil {
			closeOnCancel := context.AfterFunc(ctx, func() { c.Close() })
			var marker [1]byte
			_, err = io.ReadFull(c, marker[:])
			closeOnCancel()
			if err == nil && marker[0] == 1 {
				select {
				case lanes <- c:
					continue
				case <-ctx.Done():
					c.Close()
					return
				}
			}
			c.Close()
		}
		select {
		case <-time.After(time.Second):
		case <-ctx.Done():
			return
		}
	}
}

type incoming struct {
	lanes  chan net.Conn
	ctx    context.Context
	cancel context.CancelFunc
}

func (i *incoming) Accept() (net.Conn, error) {
	select {
	case c := <-i.lanes:
		return c, nil
	case <-i.ctx.Done():
		return nil, net.ErrClosed
	}
}
func (i *incoming) Close() error   { i.cancel(); return nil }
func (i *incoming) Addr() net.Addr { return &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)} }

func serveGateway(cfg config, reverse *tls.Config, direct []net.Listener) error {
	authority, err := ecdsa.ParseRawPrivateKey(elliptic.P256(), cfg.Authority)
	if err != nil {
		return err
	}
	name, host := "Chatterbox", "chatterbox.local"
	if cfg.Dev {
		name, host = "Chatterbox Dev", "chatterbox-dev.local"
	}
	root, err := issue(authority, nil, &authority.PublicKey, name, false)
	if err != nil {
		return err
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	leaf, err := issue(authority, root, &key.PublicKey, host, false)
	if err != nil {
		return err
	}
	roots := x509.NewCertPool()
	roots.AddCert(root)
	options := &tls.Config{MinVersion: tls.VersionTLS13, ClientCAs: roots,
		ClientAuth: tls.VerifyClientCertIfGiven, SessionTicketsDisabled: true,
		Certificates: []tls.Certificate{{Certificate: [][]byte{leaf.Raw, root.Raw}, PrivateKey: key}}}
	server := &http.Server{ReadHeaderTimeout: 8 * time.Second, ReadTimeout: 200 * time.Second, WriteTimeout: 240 * time.Second,
		IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384, ErrorLog: log.New(io.Discard, "", 0),
		Handler: api(cfg, authority, root)}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	lanes := make(chan net.Conn)
	for range 8 {
		go reserve(ctx, local(cfg.Reverse), reverse, lanes)
	}
	stop := make(chan error, 1)
	if cfg.Remote != nil {
		addr, pins, err := cfg.Remote.endpoint()
		if err != nil {
			return err
		}
		go func() { stop <- remoteGateway(ctx, addr, pins, options, server) }()
	}
	for _, l := range append(direct, &incoming{lanes, ctx, cancel}) {
		go func() { stop <- server.Serve(tls.NewListener(l, options)) }()
	}
	fmt.Println("ready")
	return <-stop
}

const deviceHeader = "X-Chatterbox-Token"

func digest(token string) string { d := sha256.Sum256([]byte(token)); return hex.EncodeToString(d[:]) }

func api(cfg config, authority *ecdsa.PrivateKey, root *x509.Certificate) http.Handler {
	target := &url.URL{Scheme: "http", Host: local(cfg.Backend)}
	transport := &http.Transport{DisableCompression: true, DisableKeepAlives: true}
	proxy := &httputil.ReverseProxy{Transport: transport, Rewrite: func(p *httputil.ProxyRequest) {
		p.SetURL(target)
		p.Out.Header.Set("X-Chatterbox-Gateway", cfg.Access)
		p.Out.Header.Del("Expect")
		p.Out.Header.Del("X-Device-Key")
		p.Out.Header.Del("Accept-Encoding")
	}}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reject := func() { http.Error(w, "Device authentication failed", http.StatusForbidden) }
		if r.TLS == nil || r.URL.IsAbs() || r.URL.RawPath != "" || r.ContentLength < 0 || r.ContentLength > 80_000_000 ||
			r.Header.Get("Upgrade") != "" || r.Method == "CONNECT" {
			reject()
			return
		}
		if r.URL.Path == "/v1/pair" && r.Method == "POST" {
			if r.ContentLength > 4096 {
				reject()
				return
			}
			raw, err := base64.StdEncoding.DecodeString(r.Header.Get("X-Device-Key"))
			if err != nil {
				reject()
				return
			}
			pub, err := ecdsa.ParseUncompressedPublicKey(elliptic.P256(), raw)
			if err != nil {
				reject()
				return
			}
			// Only the daemon can redeem an invitation. Bind this certificate to the
			// exact resulting device record, never to another phone's bearer token.
			pair := *proxy
			pair.ModifyResponse = func(resp *http.Response) error {
				if resp.StatusCode != 200 {
					return nil
				}
				data, err := io.ReadAll(io.LimitReader(resp.Body, 65536))
				resp.Body.Close()
				var result struct{ Token string }
				if err != nil || json.Unmarshal(data, &result) != nil || len(result.Token) != 64 {
					return errors.New("invalid pair response")
				}
				cert, err := issue(authority, root, pub, digest(result.Token), true)
				if err != nil {
					return err
				}
				resp.Header.Set("X-Device-Certificate", base64.StdEncoding.EncodeToString(cert.Raw))
				resp.Body = io.NopCloser(bytes.NewReader(data))
				return nil
			}
			pair.ServeHTTP(w, r)
			return
		}
		if len(r.TLS.VerifiedChains) == 0 || len(r.TLS.PeerCertificates) < 1 || r.TLS.PeerCertificates[0].IsCA ||
			len(r.Header.Values(deviceHeader)) != 1 || len(r.Header.Get(deviceHeader)) != 64 || digest(r.Header.Get(deviceHeader)) != r.TLS.PeerCertificates[0].Subject.CommonName {
			reject()
			return
		}
		proxy.ServeHTTP(w, r)
	})
}
