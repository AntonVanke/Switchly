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
	s := httptest.NewServer(routes(fstest.MapFS{}, origin, token))
	t.Cleanup(s.Close)
	return "ws" + strings.TrimPrefix(s.URL, "http") + "/ws"
}

func connect(t *testing.T, url, role, channel, token string) *websocket.Conn {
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
	if err := c.WriteJSON(map[string]string{"role": role, "channel": channel}); err != nil {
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

func TestStaticAssetsAndOrigin(t *testing.T) {
	assets := fstest.MapFS{"index.html": &fstest.MapFile{Data: []byte("home")}, "assets/script.js": &fstest.MapFile{Data: []byte("script")}, ".env": &fstest.MapFile{Data: []byte("secret")}}
	handler := routes(assets, origin, "")
	for target, expected := range map[string]string{"/": "home", "/projects/1": "home", "/assets/script.js": "script", "/healthz": "ok\n", "/missing.js": "", "/.env": ""} {
		req := httptest.NewRequest("GET", target, nil)
		req.Header.Set("Accept", "text/html")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if expected == "" {
			if w.Code != 404 {
				t.Fatalf("bad missing file response %s: %d", target, w.Code)
			}
			continue
		}
		if w.Code != 200 || w.Body.String() != expected {
			t.Fatalf("%s %d %q", target, w.Code, w.Body.String())
		}
		if expected == "home" && !strings.Contains(w.Header().Get("Content-Security-Policy"), "wss://relay.example.test") {
			t.Fatal("missing connect-src")
		}
	}
	if originFor("localhost:8080") != "http://localhost:8080" || originFor("example.test/abc") != "" || originFor("relay.example.test") != origin {
		t.Fatal("invalid origin derivation")
	}
}
