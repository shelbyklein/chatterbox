package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func fresh(t *testing.T) (*ecdsa.PrivateKey, []byte, []byte) {
	t.Helper()
	k, e := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if e != nil {
		t.Fatal(e)
	}
	secret, e := k.Bytes()
	if e != nil {
		t.Fatal(e)
	}
	pub, e := k.PublicKey.Bytes()
	if e != nil {
		t.Fatal(e)
	}
	return k, secret, pub
}

func socket(t *testing.T) net.Listener {
	t.Helper()
	l, e := net.Listen("tcp4", local(0))
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { l.Close() })
	return l
}

func TestLocalOnly(t *testing.T) {
	for _, ip := range []string{"0.0.0.0", "100.101.0.1", "::", "203.0.113.1", "localhost"} {
		if private(ip) {
			t.Fatal(ip)
		}
	}
	for _, ip := range []string{"127.0.0.1", "10.0.0.1", "192.168.1.200", "172.16.1.4"} {
		if !private(ip) {
			t.Fatal(ip)
		}
	}
	_, key, peer := fresh(t)
	if run(config{Role: "relay", Hosts: []string{"0.0.0.0"}, Port: 1, Reverse: 1, Key: key, Peer: peer}) == nil {
		t.Fatal("wildcard binding")
	}
}

func TestGatewayAndRelay(t *testing.T) {
	var used, revoked atomic.Bool
	token := strings.Repeat("0", 64)
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Chatterbox-Gateway") != "only-from-gateway" {
			t.Error("gateway auth not replaced")
			w.WriteHeader(403)
			return
		}
		if r.URL.Path == "/v1/pair" {
			if used.Swap(true) {
				w.WriteHeader(403)
				return
			}
			io.WriteString(w, "{\"token\":\""+token+"\"}")
			return
		}
		if revoked.Load() {
			w.WriteHeader(401)
			return
		}
		if r.Header.Get(deviceHeader) != token {
			t.Error("unverified request reached API")
		}
		w.Header().Set("X-Chatterbox-Incarnation", "unchanged")
		if r.URL.Path == "/v1/large" {
			hash := sha256.New()
			n, err := io.Copy(hash, r.Body)
			if err != nil || n != 55_000_000 {
				t.Error("upload changed length")
			}
			w.Write(hash.Sum(nil))
			return
		}
		io.Copy(w, r.Body)
	}))
	defer backend.Close()
	ca, authority, _ := fresh(t)
	_, rk, rpub := fresh(t)
	_, gk, gpub := fresh(t)
	ingress := socket(t)
	relay, direct := socket(t), socket(t)
	reverseConfig := config{Role: "relay", Key: rk, Peer: gpub}
	gateway := config{Role: "gateway", Key: gk, Peer: rpub, Authority: authority, Access: "only-from-gateway",
		Backend: backend.Listener.Addr().(*net.TCPAddr).Port, Reverse: ingress.Addr().(*net.TCPAddr).Port}
	rTLS, err := reverseTLS(reverseConfig)
	if err != nil {
		t.Fatal(err)
	}
	gTLS, err := reverseTLS(gateway)
	if err != nil {
		t.Fatal(err)
	}
	go serveRelay(ingress, rTLS, []net.Listener{relay})
	internetIngress, internet := socket(t), socket(t)
	_, remoteKey, remotePoint := fresh(t)
	_, outboundKey, outboundPoint := fresh(t)
	forwarder, err := reverseTLS(config{Role: "relay", Key: remoteKey, Peer: outboundPoint})
	if err != nil {
		t.Fatal(err)
	}
	gateway.Remote = &remoteConfig{Host: "127.0.0.1", MacPort: internetIngress.Addr().(*net.TCPAddr).Port, Key: outboundKey, Peer: remotePoint}
	go serveRemote(internetIngress, forwarder, internet)
	go serveGateway(gateway, gTLS, []net.Listener{direct})
	phone, _, point := fresh(t)
	newClient := func(key *ecdsa.PrivateKey, cert []byte) *http.Client {
		root, err := issue(key, nil, &key.PublicKey, "Chatterbox", false)
		if err != nil {
			t.Fatal(err)
		}
		roots := x509.NewCertPool()
		roots.AddCert(root)
		opts := &tls.Config{RootCAs: roots, ServerName: "chatterbox.local", MinVersion: tls.VersionTLS13}
		if cert != nil {
			opts.Certificates = []tls.Certificate{{PrivateKey: phone, Certificate: [][]byte{cert}}}
		}
		return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{TLSClientConfig: opts, DisableKeepAlives: true}}
	}
	send := func(c *http.Client, l net.Listener, path, tok string, body []byte, want int) http.Header {
		t.Helper()
		req, _ := http.NewRequest("POST", "https://"+l.Addr().String()+path, bytes.NewReader(body))
		req.Header.Set("X-Device-Key", base64.StdEncoding.EncodeToString(point))
		req.Header.Set("X-Chatterbox-Gateway", "forged")
		req.Header.Set(deviceHeader, tok)
		resp, err := c.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if resp.StatusCode != want {
			t.Fatalf("%s got %d want %d", path, resp.StatusCode, want)
		}
		data, err := io.ReadAll(resp.Body)
		if err != nil {
			t.Fatal(err)
		}
		if path != "/v1/pair" && want == 200 && (!bytes.Equal(body, data) || resp.Header.Get("X-Chatterbox-Incarnation") != "unchanged") {
			t.Fatal("data or retry header changed")
		}
		return resp.Header
	}
	pair := newClient(ca, nil)
	h := send(pair, relay, "/v1/pair", "", nil, 200)
	send(pair, direct, "/v1/pair", "", nil, 403)
	send(pair, relay, "/v1/chats", token, nil, 403)
	cert, err := base64.StdEncoding.DecodeString(h.Get("X-Device-Certificate"))
	if err != nil {
		t.Fatal(err)
	}
	c := newClient(ca, cert)
	if _, err := pair.Get("https://" + internet.Addr().String() + "/v1/addresses"); err == nil {
		t.Fatal("internet accepted unpaired TLS client")
	}
	send(c, internet, "/v1/pair", "", nil, 403)
	send(c, internet, "/v1/chats", strings.Repeat("a", 64), nil, 403)
	send(c, internet, "/v1/chats", token, []byte("encrypted"), 200)
	t.Log("Internet route requires a paired identity and matching token, denies enrollment")
	data := make([]byte, 1<<20)
	rand.Read(data)
	send(c, direct, "/v1/chats", token, data, 200)
	for range 10 {
		send(c, relay, "/v1/chats", token, data, 200)
	}
	// Exercise the Dev upload budget while hashing in a stream on both ends.
	for _, route := range []net.Listener{relay, internet} {
		hash := sha256.New()
		req, _ := http.NewRequest("POST", "https://"+route.Addr().String()+"/v1/large",
			io.TeeReader(io.LimitReader(rand.Reader, 55_000_000), hash))
		req.ContentLength = 55_000_000
		req.Header.Set(deviceHeader, token)
		large, err := c.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		got, err := io.ReadAll(large.Body)
		large.Body.Close()
		if err != nil || large.StatusCode != 200 || !bytes.Equal(got, hash.Sum(nil)) {
			t.Fatal("upload hash mismatch")
		}
		t.Log("55 MB payload delivered intact over the relay")
	}
	req, _ := http.NewRequest("GET", "https://"+relay.Addr().String()+"/v1/chats", nil)
	req.Header.Add(deviceHeader, token)
	req.Header.Add(deviceHeader, strings.Repeat("a", 64))
	duplicate, err := c.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	duplicate.Body.Close()
	if duplicate.StatusCode != 403 {
		t.Fatal("ambiguous credentials accepted")
	}
	send(c, relay, "/v1/chats", strings.Repeat("a", 64), nil, 403)
	wrong, wrongKey, _ := fresh(t)
	if _, err := newClient(wrong, cert).Get("https://" + relay.Addr().String()); err == nil {
		t.Fatal("wrong Mac accepted")
	}
	bad, err := reverseTLS(config{Role: "gateway", Key: wrongKey, Peer: rpub})
	if err != nil {
		t.Fatal(err)
	}
	if intruder, err := tls.DialWithDialer(&net.Dialer{Timeout: time.Second}, "tcp4", ingress.Addr().String(), bad); err == nil {
		defer intruder.Close()
		intruder.SetReadDeadline(time.Now().Add(time.Second))
		if _, err := intruder.Read(make([]byte, 1)); err == nil {
			t.Fatal("untrusted connector received data")
		} else if e, ok := err.(net.Error); ok && e.Timeout() {
			t.Fatal("untrusted connector left waiting")
		}
	}
	relay.Close()
	send(c, direct, "/v1/chats", token, data[:32], 200)
	revoked.Store(true)
	send(c, internet, "/v1/chats", token, nil, 401)
	send(c, direct, "/v1/chats", token, nil, 401)
}

func TestInternetRelayConfiguration(t *testing.T) {
	keyfile := t.TempDir() + "/server-key"
	// Generate the test file directly to avoid printing any key material.
	_, secret, pub := fresh(t)
	if err := os.WriteFile(keyfile, secret, 0600); err != nil {
		t.Fatal(err)
	}
	if publicCommand([]string{"--new-relay-key", keyfile}) == nil {
		t.Fatal("rotated an existing key")
	}
	path := t.TempDir() + "/public.json"
	for _, cfg := range []string{
		`{"Bind":"0.0.0.0","PhonePort":1,"MacPort":2}`,
		`{"Bind":"127.0.0.1","PhonePort":1,"MacPort":2,"Authority":"no"}`,
		`{"Bind":"127.0.0.1","PhonePort":1,"MacPort":1}`,
	} {
		if err := os.WriteFile(path, []byte(cfg), 0600); err != nil {
			t.Fatal(err)
		}
		if publicCommand([]string{"--public-relay", path, keyfile}) == nil {
			t.Fatal("invalid public config accepted")
		}
	}
	for _, host := range []string{"localhost", "192.168.22.8", "0.0.0.0", "169.254.169.254", "8.8.8.8:80", "::1"} {
		if _, _, err := (remoteConfig{Host: host, MacPort: 1, Key: secret, Peer: pub}).endpoint(); err == nil {
			t.Fatalf("invalid endpoint %s", host)
		}
	}
}
