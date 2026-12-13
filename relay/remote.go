package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path"
	"strconv"
	"time"
)

// Unlike the local helper, the standalone forwarder never receives the
// pairing authority, Mac API credential, a configured Mac destination.
type publicConfig struct {
	Bind               string
	PhonePort, MacPort int
	Gateway            []byte
}

type remoteConfig struct {
	Host      string
	MacPort   int
	Key, Peer []byte
}

func publicCommand(args []string) error {
	if len(args) == 2 && args[0] == "--new-relay-key" {
		key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if err != nil {
			return err
		}
		raw, err := key.Bytes()
		if err != nil {
			return err
		}
		f, err := os.OpenFile(args[1], os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			return err
		}
		_, err = f.Write(raw)
		if closeErr := f.Close(); err == nil {
			err = closeErr
		}
		if err != nil {
			return err
		}
		point, err := key.PublicKey.Bytes()
		if err != nil {
			return err
		}
		fmt.Println(base64.StdEncoding.EncodeToString(point))
		return nil
	}
	if len(args) != 3 || args[0] != "--public-relay" {
		return errors.New("expected --public-relay CONFIG KEY")
	}
	file, err := os.Open(args[1])
	if err != nil {
		return err
	}
	defer file.Close()
	var cfg publicConfig
	dec := json.NewDecoder(io.LimitReader(file, 4096))
	dec.DisallowUnknownFields()
	if dec.Decode(&cfg) != nil || dec.Decode(&struct{}{}) != io.EOF || cfg.PhonePort < 1 || cfg.MacPort < 1 || cfg.PhonePort == cfg.MacPort {
		return errors.New("invalid public relay configuration")
	}
	addr, err := netip.ParseAddr(cfg.Bind)
	if err != nil || !addr.Is4() || (!addr.IsGlobalUnicast() && !addr.IsLoopback()) || addr.IsPrivate() {
		return errors.New("invalid public listener address")
	}
	key, err := os.ReadFile(args[2])
	if err != nil {
		return err
	}
	options, err := reverseTLS(config{Role: "relay", Key: key, Peer: cfg.Gateway})
	if err != nil {
		return err
	}
	return publicServer(cfg.Bind, cfg.PhonePort, cfg.MacPort, options)
}

// Bound simultaneous connections, new connections per source and aggregate
// arrivals. Use fixed-duration windows so the address table is also bounded.
type publicListener struct {
	net.Listener
	slots  chan struct{}
	reset  time.Time
	counts map[string]int
	total  int
}

func (l *publicListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		host, _, err := net.SplitHostPort(c.RemoteAddr().String())
		if err != nil {
			c.Close()
			continue
		}
		if now := time.Now(); !now.Before(l.reset) {
			l.reset = now.Add(10 * time.Second)
			l.counts = make(map[string]int)
			l.total = 0
		}
		if l.total >= 160 || l.counts[host] >= 48 {
			c.Close()
			continue
		}
		l.total++
		l.counts[host]++
		select {
		case l.slots <- struct{}{}:
			return &counted{Conn: c, release: func() { <-l.slots }}, nil
		default:
			c.Close()
		}
	}
}

func publicServer(bind string, phonePort, macPort int, options *tls.Config) error {
	listen := func(port int) (net.Listener, error) {
		l, err := net.Listen("tcp4", net.JoinHostPort(bind, strconv.Itoa(port)))
		if err != nil {
			return nil, err
		}
		return &publicListener{Listener: l, slots: make(chan struct{}, 40)}, nil
	}
	phones, err := listen(phonePort)
	if err != nil {
		return err
	}
	defer phones.Close()
	mac, err := listen(macPort)
	if err != nil {
		return err
	}
	defer mac.Close()
	return serveRemote(mac, options, phones)
}

// Each authenticated idle Mac connection competes for the next phone socket.
// Heartbeats remove stale connections after sleep or a network change. Do not
// send phone bytes until the Mac acknowledges assignment of this connection.
func serveRemote(mac net.Listener, options *tls.Config, phones net.Listener) error {
	queue := make(chan net.Conn)
	failed := make(chan error, 2)
	done := make(chan struct{})
	defer close(done)
	go func() {
		for {
			phone, err := phones.Accept()
			if err != nil {
				failed <- err
				return
			}
			go func() {
				select {
				case queue <- phone:
					return
				case <-time.After(3 * time.Second):
				case <-done:
				}
				phone.Close()
			}()
		}
	}()
	go func() {
		for {
			c, err := mac.Accept()
			if err != nil {
				failed <- err
				return
			}
			go func() {
				defer c.Close()
				lane := tls.Server(c, options)
				lane.SetDeadline(time.Now().Add(6 * time.Second))
				if lane.Handshake() != nil {
					return
				}
				for {
					var phone net.Conn
					var marker byte
					select {
					case phone = <-queue:
						marker = 1
						defer phone.Close()
					case <-time.After(20 * time.Second):
					case <-done:
						return
					}
					lane.SetDeadline(time.Now().Add(6 * time.Second))
					if _, err := lane.Write([]byte{marker}); err != nil {
						return
					}
					var ack [1]byte
					if _, err := io.ReadFull(lane, ack[:]); err != nil || ack[0] != marker {
						return
					}
					if phone != nil {
						deadline := time.Now().Add(5 * time.Minute)
						phone.SetDeadline(deadline)
						lane.SetDeadline(deadline)
						stopped := make(chan struct{}, 2)
						copyOne := func(out, in net.Conn) { io.Copy(out, in); stopped <- struct{}{} }
						go copyOne(phone, lane)
						go copyOne(lane, phone)
						<-stopped
						return
					}
				}
			}()
		}
	}()
	fmt.Println("ready")
	return <-failed
}

func (r remoteConfig) endpoint() (string, *tls.Config, error) {
	ip, err := netip.ParseAddr(r.Host)
	if err != nil || !ip.Is4() || (!ip.IsGlobalUnicast() && !ip.IsLoopback()) || ip.IsPrivate() || r.MacPort < 1 || r.MacPort > 65535 {
		return "", nil, errors.New("invalid internet relay endpoint")
	}
	opt, err := reverseTLS(config{Role: "gateway", Key: r.Key, Peer: r.Peer})
	return net.JoinHostPort(ip.String(), strconv.Itoa(r.MacPort)), opt, err
}

// Discard pairing attempts even with a valid client certificate. A public
// connection cannot create, redeem, or upgrade a pairing.
func pairedOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if path.Clean(r.URL.Path) == "/v1/pair" {
			http.Error(w, "Pair locally", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func remoteGateway(ctx context.Context, addr string, pins, inner *tls.Config, server *http.Server) error {
	secure := inner.Clone()
	secure.ClientAuth = tls.RequireAndVerifyClientCert
	lanes := make(chan net.Conn)
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	for range 8 {
		go reserveRemote(ctx, addr, pins, lanes)
	}
	endpoint := &http.Server{ReadHeaderTimeout: server.ReadHeaderTimeout, ReadTimeout: server.ReadTimeout, WriteTimeout: server.WriteTimeout,
		IdleTimeout: server.IdleTimeout, MaxHeaderBytes: server.MaxHeaderBytes, ErrorLog: server.ErrorLog, Handler: pairedOnly(server.Handler)}
	return endpoint.Serve(tls.NewListener(&incoming{lanes, ctx, cancel}, secure))
}

func reserveRemote(ctx context.Context, addr string, pins *tls.Config, lanes chan net.Conn) {
	dial := tls.Dialer{Config: pins, NetDialer: &net.Dialer{Timeout: 7 * time.Second}}
	retry := time.Second
	for ctx.Err() == nil {
		c, err := dial.DialContext(ctx, "tcp4", addr)
		if err == nil {
			stop := context.AfterFunc(ctx, func() { c.Close() })
			assigned := false
			for {
				var marker [1]byte
				c.SetDeadline(time.Now().Add(35 * time.Second))
				if _, err = io.ReadFull(c, marker[:]); err != nil || marker[0] > 1 {
					break
				}
				if _, err = c.Write(marker[:]); err != nil {
					break
				}
				retry = time.Second
				if marker[0] == 1 {
					stop()
					c.SetDeadline(time.Time{})
					select {
					case lanes <- c:
						assigned = true
					case <-ctx.Done():
					}
					break
				}
			}
			stop()
			if assigned {
				continue
			}
			c.Close()
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(retry):
		}
		if retry < 16*time.Second {
			retry *= 2
		}
	}
}
