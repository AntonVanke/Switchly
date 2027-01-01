package main

import (
	"bytes"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func watchPeer(t *testing.T, url, role, channel string, snapshots int) *websocket.Conn {
	t.Helper()
	conn, _, err := websocket.DefaultDialer.Dial(url, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	if err := conn.WriteJSON(map[string]any{"role": role, "channel": channel, "watchPair": 1, "snapshots": snapshots}); err != nil {
		t.Fatal(err)
	}
	return conn
}

func TestWatchExchange(t *testing.T) {
	url := testURL(t, "")
	channel := strings.Repeat("9", 64)
	normal := connect(t, url, "phone", channel, "")
	presence(t, normal, false)
	m := watchPeer(t, url, "mac", channel, 0)
	presence(t, m, false)
	closed(t, watchPeer(t, url, "phone", channel, 1), websocket.ClosePolicyViolation)
	w := watchPeer(t, url, "phone", channel, 0)
	presence(t, w, true)
	presence(t, m, true)
	closed(t, watchPeer(t, url, "phone", channel, 0), 4009)
	frame(t, m, w, bytes.Repeat([]byte{0x11}, 33))
	frame(t, w, m, bytes.Repeat([]byte{0x12}, 66))
	frame(t, m, w, bytes.Repeat([]byte{0x13}, 98))
	frame(t, m, w, bytes.Repeat([]byte{0x14}, 33))
	if err := m.WriteMessage(websocket.BinaryMessage, []byte{0}); err != nil {
		t.Fatal(err)
	}
	closed(t, m, websocket.ClosePolicyViolation)
	presence(t, w, false)
}

func TestWatchExpiresAndRequiresMacToken(t *testing.T) {
	hub := newRelay(10)
	hub.pairTTL = 100 * time.Millisecond
	url := relayURL(t, "secret", hub)
	channel := strings.Repeat("2", 64)
	closed(t, watchPeer(t, url, "mac", channel, 0), websocket.ClosePolicyViolation)
	peer := watchPeer(t, url, "phone", channel, 0)
	presence(t, peer, false)
	closed(t, peer, websocket.CloseGoingAway)
}
