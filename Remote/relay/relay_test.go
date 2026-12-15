package main

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"github.com/gorilla/websocket"
)

const origin = "https://relay.example.test"

func testURL(t *testing.T, token string) string {
	t.Helper()
	return relayURL(t, token, newRelay(16))
}

func relayURL(t *testing.T, token string, hub *relay) string {
	t.Helper()
	s := httptest.NewServer(routes(fstest.MapFS{}, origin, token, hub))
	t.Cleanup(s.Close)
	return "ws" + strings.TrimPrefix(s.URL, "http") + "/ws"
}

func connect(t *testing.T, url, role, channel, token string) *websocket.Conn {
	t.Helper()
	return client(t, url, role, channel, token, "", 0)
}
func client(t *testing.T, url, role, channel, token, resume string, version int) *websocket.Conn {
	t.Helper()
	h := http.Header{}
	if role == "phone" {
		h.Set("Origin", origin)
	}
	if token != "" {
		h.Set("Authorization", "Bearer "+token)
	}
	c, _, err := websocket.DefaultDialer.Dial(url, h)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	c.SetReadDeadline(time.Now().Add(10 * time.Second))
	c.SetWriteDeadline(time.Now().Add(10 * time.Second))
	if err := c.WriteJSON(map[string]any{"role": role, "channel": channel, "resume": resume, "snapshots": version}); err != nil {
		t.Fatal(err)
	}
	return c
}

func presence(t *testing.T, c *websocket.Conn, expected bool) {
	t.Helper()
	var status struct {
		Type   string
		Online *bool
	}
	if err := c.ReadJSON(&status); err != nil {
		t.Fatal(err)
	}
	if status.Type != "peer" || status.Online == nil || *status.Online != expected {
		t.Fatalf("expected peer %t, got %v", expected, status)
	}
}

func closed(t *testing.T, c *websocket.Conn, code int) {
	t.Helper()
	if _, _, err := c.ReadMessage(); !websocket.IsCloseError(err, code) {
		t.Fatalf("expected close code %d, got %v", code, err)
	}
}

func frame(t *testing.T, from, to *websocket.Conn, payload []byte) {
	t.Helper()
	done := make(chan error, 1)
	go func() { done <- from.WriteMessage(websocket.BinaryMessage, payload) }()
	typ, data, err := to.ReadMessage()
	if err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if typ != websocket.BinaryMessage || !bytes.Equal(data, payload) {
		t.Fatalf("wrong type or payload: %d (%d bytes)", typ, len(data))
	}
}

func TestPairIsolationReconnectAndStreaming(t *testing.T) {
	url := testURL(t, "")
	ch := strings.Repeat("0a", 32)
	m := connect(t, url, "mac", ch, "")
	presence(t, m, false)
	other := connect(t, url, "phone", strings.Repeat("a", 64), "")
	presence(t, other, false)
	p := connect(t, url, "phone", ch, "")
	presence(t, p, true)
	presence(t, m, true)
	closed(t, connect(t, url, "phone", ch, ""), 4009)
	frame(t, m, p, []byte{0, 255, 0, 12, 3})
	frame(t, p, m, bytes.Repeat([]byte{0, 1, 2, 3, 4, 5, 6, 7}, maxFrame/8))
	p.Close()
	presence(t, m, false)
	p = connect(t, url, "phone", ch, "")
	presence(t, m, true)
	presence(t, p, true)
	frame(t, p, m, []byte{241, 0, 243})
	m.Close()
	presence(t, p, false)
}

func TestPublicRelayKeepsNewAndExistingDevicesIsolated(t *testing.T) {
	url := testURL(t, "")
	a, b := strings.Repeat("a", 64), strings.Repeat("b", 64)
	fresh := connect(t, url, "mac", a, "")
	previous := connect(t, url, "mac", b, "retired")
	presence(t, fresh, false)
	presence(t, previous, false)
	first := connect(t, url, "phone", a, "")
	second := connect(t, url, "phone", b, "")
	for _, c := range []*websocket.Conn{fresh, previous, first, second} {
		presence(t, c, true)
	}
	frame(t, fresh, first, []byte("first pair"))
	frame(t, previous, second, []byte("second pair"))
	frame(t, second, previous, []byte("second reply"))
	frame(t, first, fresh, []byte("first reply"))
}

func TestRejectInvalidInput(t *testing.T) {
	url := testURL(t, "test-access")
	for _, o := range []string{"https://foreign.example.test", "http://relay.example.test", "null"} {
		_, resp, err := websocket.DefaultDialer.Dial(url, http.Header{"Origin": {o}})
		if err == nil || resp == nil || resp.StatusCode != http.StatusForbidden {
			t.Fatalf("accepted origin %s", o)
		}
		resp.Body.Close()
	}
	ch := strings.Repeat("c", 64)
	closed(t, connect(t, url, "phone", "short", ""), 1008)
	closed(t, connect(t, url, "phone", strings.Repeat("z", 64), ""), 1008)
	closed(t, connect(t, url, "unknown", ch, ""), 1008)
	closed(t, connect(t, url, "mac", ch, ""), 1008)
	closed(t, connect(t, url, "mac", ch, "wrong"), 1008)
	p := connect(t, url, "phone", ch, "")
	presence(t, p, false)
	m := connect(t, url, "mac", ch, "test-access")
	presence(t, m, true)
	presence(t, p, true)
	if err := p.WriteJSON(map[string]any{"type": "peer", "online": false}); err != nil {
		t.Fatal(err)
	}
	closed(t, p, 1003)
	presence(t, m, false)
}

func TestConnectionCapacityAndRelease(t *testing.T) {
	hub := newRelay(2)
	url := relayURL(t, "", hub)
	ch := strings.Repeat("a", 64)
	m := connect(t, url, "mac", ch, "")
	presence(t, m, false)
	p := connect(t, url, "phone", ch, "")
	presence(t, p, true)
	presence(t, m, true)
	if c, resp, err := websocket.DefaultDialer.Dial(url, nil); err == nil {
		c.Close()
		t.Fatal("accepted a third socket")
	} else if resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("unexpected response for a full relay: %v", err)
	} else {
		resp.Body.Close()
	}
	p.Close()
	presence(t, m, false)
	for end := time.Now().Add(time.Second); len(hub.slots) != 1 && time.Now().Before(end); {
		time.Sleep(time.Millisecond)
	}
	presence(t, connect(t, url, "phone", ch, ""), true)
	presence(t, m, true)
}

func TestUnresponsivePeerReleasesRole(t *testing.T) {
	hub := newRelay(8)
	hub.heartbeat, hub.idle = 80*time.Millisecond, 600*time.Millisecond
	url := relayURL(t, "", hub)
	ch := strings.Repeat("c", 64)
	m := connect(t, url, "mac", ch, "")
	presence(t, m, false)
	stale := connect(t, url, "phone", ch, "")
	presence(t, stale, true)
	presence(t, m, true)
	closed(t, connect(t, url, "phone", ch, ""), 4009)
	// The stale phone stops reading, so only the Mac replies to heartbeats.
	presence(t, m, false)
	replacement := connect(t, url, "phone", ch, "")
	presence(t, replacement, true)
	presence(t, m, true)
	frame(t, replacement, m, []byte("rejoined"))
}

func TestFragmentedUploadOutlastsIdleTimeout(t *testing.T) {
	hub := newRelay(8)
	hub.heartbeat, hub.idle = 80*time.Millisecond, 600*time.Millisecond
	url := relayURL(t, "", hub)
	ch := strings.Repeat("d", 64)
	m := connect(t, url, "mac", ch, "")
	presence(t, m, false)
	p := connect(t, url, "phone", ch, "")
	presence(t, p, true)
	presence(t, m, true)
	part := bytes.Repeat([]byte{4, 2}, 32<<10)
	done := make(chan error, 1)
	go func() {
		writer, err := p.NextWriter(websocket.BinaryMessage)
		if err == nil {
			_, err = writer.Write(part)
		}
		if err == nil {
			err = p.WriteControl(websocket.PongMessage, nil, time.Now().Add(time.Second))
		}
		if err == nil {
			time.Sleep(hub.idle + 200*time.Millisecond)
			_, err = writer.Write(part)
		}
		if err == nil {
			err = writer.Close()
		}
		done <- err
	}()
	kind, full, err := m.ReadMessage()
	if err != nil || kind != websocket.BinaryMessage || !bytes.Equal(full, bytes.Repeat(part, 2)) {
		t.Fatalf("interrupted attachment: %d bytes, %v", len(full), err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	frame(t, m, p, []byte("received"))
}

func TestStaticAssetsAndOrigin(t *testing.T) {
	assets := fstest.MapFS{
		"index.html":                &fstest.MapFile{Data: []byte("home")},
		"preview.html":              &fstest.MapFile{Data: []byte("preview")},
		"assets/script.js":          &fstest.MapFile{Data: []byte("script")},
		"assets/index-K0pQ_Y-v.css": &fstest.MapFile{Data: []byte("hashed")},
		"assets/index-6a2fSer1.js":  &fstest.MapFile{Data: []byte("hashed")},
		".env":                      &fstest.MapFile{Data: []byte("secret")},
	}
	handler := routes(assets, origin, "", newRelay(8))
	for target, expected := range map[string]string{
		"/": "home", "/preview.html": "preview", "/projects/1": "home", "/assets/script.js": "script", "/healthz": "ok\n",
		"/assets/index-K0pQ_Y-v.css": "hashed", "/assets/index-6a2fSer1.js": "hashed",
		"/missing.js": "", "/assets/missing-ABCDEFGH.js": "", "/.env": "",
	} {
		req := httptest.NewRequest("GET", target, nil)
		req.Header.Set("Accept", "text/html")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		cache := "no-cache"
		if expected == "hashed" {
			cache = "public, max-age=31536000, immutable"
		} else if target == "/healthz" {
			cache = "no-store"
		}
		if value := w.Header().Get("Cache-Control"); value != cache {
			t.Fatalf("%s cache control: got %q, expected %q", target, value, cache)
		}
		if expected == "" {
			if w.Code != 404 {
				t.Fatalf("bad missing file response %s: %d", target, w.Code)
			}
			continue
		}
		if w.Code != 200 || w.Body.String() != expected {
			t.Fatalf("%s %d %q", target, w.Code, w.Body.String())
		}
		policy := w.Header().Get("Content-Security-Policy")
		if expected == "preview" && (!strings.Contains(policy, "sandbox allow-scripts; frame-ancestors "+origin) ||
			strings.Contains(policy, "allow-same-origin") || !strings.Contains(policy, "connect-src 'none'")) {
			t.Fatal("preview must be isolated")
		}
		if expected == "home" && (w.Header().Get("X-Frame-Options") != "DENY" || strings.Contains(policy, "script-src 'unsafe-inline'")) {
			t.Fatal("main page CSP changed")
		}
		if expected == "home" && !strings.Contains(w.Header().Get("Content-Security-Policy"), "wss://relay.example.test") {
			t.Fatal("missing connect-src")
		}
	}
	if originFor("localhost:8080") != "http://localhost:8080" || originFor("example.test/abc") != "" || originFor("relay.example.test") != origin {
		t.Fatal("invalid origin derivation")
	}
}
