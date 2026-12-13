package main

import (
	"encoding/base64"
	"encoding/json"
	"io"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"golang.org/x/time/rate"
)

const maxSnapshot = 128 << 10

// A pairing has at most one opaque snapshot. Session frames and commands never enter this store.
type snapshots struct {
	mu           sync.Mutex
	entries      map[string]*cachedPage
	size, budget int
	ttl          time.Duration
}
type cachedPage struct {
	data  []byte
	until time.Time
	timer *time.Timer
}

func (s *snapshots) erase(channel string) {
	if old := s.entries[channel]; old != nil {
		old.timer.Stop()
		s.size -= len(old.data)
		delete(s.entries, channel)
	}
}

func (s *snapshots) replace(channel string, data []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.erase(channel)
	if len(data) == 0 || len(data) > maxSnapshot || len(data) > s.budget {
		return
	}
	for s.size+len(data) > s.budget || len(s.entries) >= 512 {
		var oldest string
		for key, v := range s.entries {
			if oldest == "" || v.until.Before(s.entries[oldest].until) {
				oldest = key
			}
		}
		s.erase(oldest)
	}
	page := &cachedPage{data: data, until: time.Now().Add(s.ttl)}
	s.entries[channel] = page
	s.size += len(data)
	page.timer = time.AfterFunc(s.ttl, func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.entries[channel] == page {
			s.erase(channel)
		}
	})
}

func (s *snapshots) read(channel string) []byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	if page := s.entries[channel]; page != nil {
		if time.Now().Before(page.until) {
			return page.data
		}
		s.erase(channel)
	}
	return nil
}

func (r *room) control(macSocket *websocket.Conn, src io.Reader, bandwidth *rate.Limiter) bool {
	raw, err := io.ReadAll(io.LimitReader(src, maxSnapshot+1))
	if err != nil || len(raw) > maxSnapshot || !bandwidth.AllowN(time.Now(), len(raw)) {
		return false
	}
	var env struct{ Type, Data string }
	if json.Unmarshal(raw, &env) != nil {
		return false
	}
	var sealed []byte
	switch env.Type {
	case "forget":
	case "snapshot":
		decoded, err := base64.StdEncoding.Strict().DecodeString(env.Data)
		if err != nil || len(decoded) < 29 {
			return false
		}
		sealed, _ = json.Marshal(map[string]string{"type": "snapshot", "data": env.Data})
	default:
		return false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if macSocket != r.peers[mac] {
		return false
	}
	r.store.replace(r.channel, sealed)
	return true
}

func (r *room) sendSnapshot() {
	if r.peers[phone] == nil || !r.readSnapshots {
		return
	}
	if data := r.store.read(r.channel); data != nil {
		p := r.peers[phone]
		p.SetWriteDeadline(time.Now().Add(5 * time.Second))
		if p.WriteMessage(websocket.TextMessage, data) != nil {
			p.Close()
		}
	}
}
