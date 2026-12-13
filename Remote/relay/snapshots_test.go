package main

import (
	"bytes"
	"encoding/base64"
	"strings"
	"testing"
	"time"
)

func TestSnapshotsExpiryAndCapacity(t *testing.T) {
	store := snapshots{entries: make(map[string]*cachedPage), budget: 7, ttl: 70 * time.Millisecond}
	store.replace("a", []byte("old"))
	store.replace("b", []byte("keep"))
	store.replace("c", []byte("ok"))
	if store.read("a") != nil || string(store.read("b")) != "keep" {
		t.Fatal("wrong eviction")
	}
	store.replace("c", nil)
	if store.read("c") != nil {
		t.Fatal("revoked channel visible")
	}
	time.Sleep(120 * time.Millisecond)
	if store.read("b") != nil {
		t.Fatal("expired snapshot visible")
	}
}

func TestResumeAndOfflineSnapshot(t *testing.T) {
	h := newRelay(16)
	url := relayURL(t, "test-key", h)
	ch := strings.Repeat("a", 64)
	session := strings.Repeat("b", 64)
	m := client(t, url, "mac", ch, "test-key", "", 1)
	presence(t, m, false)
	first := client(t, url, "phone", ch, "", session, 1)
	presence(t, first, true)
	presence(t, m, true)
	closed(t, client(t, url, "phone", ch, "", strings.Repeat("c", 64), 1), 4009)
	p := client(t, url, "phone", ch, "", session, 1)
	presence(t, p, true)
	presence(t, m, true)
	frame(t, p, m, []byte("new session"))
	encrypted := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{7}, 32000))
	if err := m.WriteJSON(map[string]any{"type": "snapshot", "data": encrypted}); err != nil {
		t.Fatal(err)
	}
	frame(t, m, p, []byte("latest"))
	m.Close()
	presence(t, p, false)
	var page map[string]string
	if err := p.ReadJSON(&page); err != nil || page["type"] != "snapshot" || page["data"] != encrypted {
		t.Fatal("missing snapshot", err)
	}
	p.Close()
	if h.store.read(session) != nil {
		t.Fatal("wrong pairing")
	}
	next := client(t, url, "phone", ch, "", session, 1)
	presence(t, next, false)
	if err := next.ReadJSON(&page); err != nil || page["data"] != encrypted {
		t.Fatal("missing snapshot after rejoin")
	}
	if err := next.WriteJSON(map[string]string{"type": "forget"}); err != nil {
		t.Fatal(err)
	}
	closed(t, next, 1003)
	if h.store.read(ch) == nil {
		t.Fatal("phone erased cache")
	}
	mac2 := client(t, url, "mac", ch, "test-key", "", 1)
	presence(t, mac2, false)
	legacy := connect(t, url, "phone", ch, "")
	presence(t, legacy, true)
	presence(t, mac2, true)
	if err := mac2.WriteJSON(map[string]string{"type": "forget"}); err != nil {
		t.Fatal(err)
	}
	frame(t, mac2, legacy, []byte("after erase"))
	if h.store.read(ch) != nil {
		t.Fatal("old snapshot after revoke")
	}
}
