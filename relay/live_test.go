package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

// Opt-in pre-deployment check. The operator installs only the throwaway
// gateway public key on the new server. No local API or user identity is used.
func TestHostedRelay(t *testing.T) {
	host := os.Getenv("CHATTERBOX_TRIAL_RELAY")
	if host == "" {
		t.Skip("requires a dedicated trial relay")
	}
	peer, err := base64.StdEncoding.DecodeString(os.Getenv("CHATTERBOX_TRIAL_PEER"))
	if err != nil {
		t.Fatal("missing remote public key")
	}
	phonePort, macPort, name := "47425", 47426, "chatterbox-dev.local"
	switch os.Getenv("CHATTERBOX_TRIAL_FLAVOR") {
	case "", "dev":
	case "studio":
		phonePort, macPort, name = "47327", 47328, "chatterbox.local"
	case "production":
		phonePort, macPort, name = "443", 47326, "chatterbox.local"
	default:
		t.Fatal("unknown trial flavor")
	}
	_, private, public := fresh(t)
	remote := remoteConfig{Host: host, MacPort: macPort, Key: private, Peer: peer}
	addr, pins, err := remote.endpoint()
	if err != nil {
		t.Fatal(err)
	}
	ca, _, _ := fresh(t)
	root, err := issue(ca, nil, &ca.PublicKey, "Test root", false)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(root)
	identity := func(name string, client bool) tls.Certificate {
		k, _, _ := fresh(t)
		cert, err := issue(ca, root, &k.PublicKey, name, client)
		if err != nil {
			t.Fatal(err)
		}
		return tls.Certificate{Certificate: [][]byte{cert.Raw, root.Raw}, PrivateKey: k}
	}
	inner := &tls.Config{MinVersion: tls.VersionTLS13, ClientCAs: pool, Certificates: []tls.Certificate{identity(name, false)}}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	server := &http.Server{ReadHeaderTimeout: 5 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		sum := sha256.New()
		if _, err := io.Copy(sum, r.Body); err != nil {
			return
		}
		w.Write(sum.Sum(nil))
	})}
	// Coordination file contains a public point only, never the private key.
	if err := os.WriteFile(os.Getenv("CHATTERBOX_TRIAL_PUBLIC"), []byte(base64.StdEncoding.EncodeToString(public)), 0600); err != nil {
		t.Fatal(err)
	}
	go remoteGateway(ctx, addr, pins, inner, server)
	endpoint := "https://" + net.JoinHostPort(host, phonePort) + "/v1/trial"
	opts := &tls.Config{MinVersion: tls.VersionTLS13, ServerName: name, RootCAs: pool, Certificates: []tls.Certificate{identity("trial device", true)}}
	cli := &http.Client{Timeout: 12 * time.Second, Transport: &http.Transport{TLSClientConfig: opts, DisableKeepAlives: true}}
	deadline := time.Now().Add(65 * time.Second)
	for {
		resp, err := cli.Get(endpoint)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode != 200 {
				t.Fatal(resp.StatusCode)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("trial relay connection failed")
		}
		time.Sleep(time.Second)
	}
	noID := opts.Clone()
	noID.Certificates = nil
	unpaired := &http.Client{Timeout: 8 * time.Second, Transport: &http.Transport{TLSClientConfig: noID}}
	if resp, err := unpaired.Get(endpoint); err == nil {
		resp.Body.Close()
		t.Fatal("unpaired connection succeeded")
	}
	t.Log("Public connection established with mutual TLS, unauthenticated client denied")
	for i := range 2 {
		if i == 1 {
			time.Sleep(23 * time.Second)
		}
		data := []byte(strings.Repeat(fmt.Sprintf("sample%d", i), 150000))
		resp, err := cli.Post(endpoint, "application/octet-stream", bytes.NewReader(data))
		if err != nil {
			t.Fatal("round trip failed")
		}
		got, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		want := sha256.Sum256(data)
		if err != nil || !bytes.Equal(got, want[:]) {
			t.Fatal("payload hash changed")
		}
		t.Logf("Verified %d bytes through hosted relay", len(data))
	}
}
