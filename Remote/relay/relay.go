package main

import (
	"encoding/json"
	"io"
	"net/http"
	"regexp"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"golang.org/x/time/rate"
)

const (
	maxFrame      = 16 << 20
	mac           = 0
	phone         = 1
	transferLimit = 60 * time.Second
)

var channelPattern = regexp.MustCompile("^[0-9a-f]{64}$")

type relay struct {
	mu        sync.Mutex
	rooms     map[string]*room
	slots     chan struct{}
	upgrades  *rate.Limiter
	bandwidth *rate.Limiter
	pairTTL   time.Duration
	heartbeat time.Duration
	idle      time.Duration
	store     snapshots
}

type room struct {
	refs          int // Protected by relay.mu to keep all socket I/O outside the global lock.
	mu            sync.Mutex
	peers         [2]*websocket.Conn
	resume        [2]string
	channel       string
	store         *snapshots
	readSnapshots bool
}

func newRelay(maxConnections int) *relay {
	return &relay{
		rooms:     make(map[string]*room),
		store:     snapshots{entries: make(map[string]*cachedPage), budget: 64 << 20, ttl: 30 * time.Minute},
		slots:     make(chan struct{}, maxConnections),
		upgrades:  rate.NewLimiter(32, 128),
		bandwidth: rate.NewLimiter(16<<20, 4*maxFrame),
		pairTTL:   5 * time.Minute,
		heartbeat: 12 * time.Second,
		idle:      36 * time.Second,
	}
}

func (h *relay) acquire(channel string) (*room, func()) {
	h.mu.Lock()
	defer h.mu.Unlock()
	r := h.rooms[channel]
	if r == nil {
		r = &room{channel: channel, store: &h.store}
		h.rooms[channel] = r
	}
	r.refs++
	return r, func() {
		h.mu.Lock()
		defer h.mu.Unlock()
		r.refs--
		if r.refs == 0 {
			delete(h.rooms, channel)
		}
	}
}

func reject(ws *websocket.Conn, code int, reason string) {
	ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(code, reason), time.Now().Add(time.Second))
}

func status(ws *websocket.Conn, online bool) bool {
	ws.SetWriteDeadline(time.Now().Add(4 * time.Second))
	if err := ws.WriteJSON(map[string]any{"type": "peer", "online": online, "snapshots": 1, "snapshotLimit": maxSnapshot}); err != nil {
		ws.Close()
		return false
	}
	return true
}

func (r *room) join(role int, ws *websocket.Conn, resume string, snapshots bool) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if prev := r.peers[role]; prev != nil {
		if resume == "" || r.resume[role] != resume {
			reject(ws, 4009, "role occupied")
			return false
		}
		prev.Close()
	}
	other := r.peers[1-role]
	if !status(ws, other != nil) {
		return false
	}
	r.peers[role] = ws
	r.resume[role] = resume
	if role == phone {
		r.readSnapshots = snapshots
		r.sendSnapshot()
	}
	if other != nil {
		status(other, true)
	}
	return true
}

func (r *room) leave(role int, ws *websocket.Conn) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.peers[role] != ws {
		return
	}
	r.peers[role] = nil
	r.resume[role] = ""
	if other := r.peers[1-role]; other != nil {
		status(other, false)
		if role == mac {
			r.sendSnapshot()
		}
	}
}

// Serialize status changes and binary messages per pair. Streaming bounds memory
// and applies backpressure to the sender even for large encrypted attachments.
func (r *room) forward(role int, ws *websocket.Conn, src io.Reader, limit *rate.Limiter, buf []byte) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.peers[role] != ws {
		return false
	}
	other := r.peers[1-role]
	if other == nil {
		return true
	}
	other.SetWriteDeadline(time.Now().Add(transferLimit))
	dst, err := other.NextWriter(websocket.BinaryMessage)
	if err != nil {
		other.Close()
		return false
	}
	for {
		n, readErr := src.Read(buf)
		if n > 0 {
			if !limit.AllowN(time.Now(), n) {
				reject(r.peers[role], websocket.CloseTryAgainLater, "rate limited")
				other.Close()
				return false
			}
			if _, err := dst.Write(buf[:n]); err != nil {
				other.Close()
				return false
			}
		}
		if readErr == io.EOF {
			return dst.Close() == nil
		}
		if readErr != nil {
			// An incomplete authenticated frame must never be delivered as complete.
			other.Close()
			return false
		}
	}
}

func (h *relay) ping(ws *websocket.Conn, done <-chan struct{}) {
	ticker := time.NewTicker(h.heartbeat)
	defer ticker.Stop()
	for {
		select {
		case <-done:
			return
		case <-ticker.C:
			if ws.WriteControl(websocket.PingMessage, nil, time.Now().Add(transferLimit)) != nil {
				ws.Close()
				return
			}
		}
	}
}

func (h *relay) connect(w http.ResponseWriter, req *http.Request, authorized bool) {
	if !h.upgrades.Allow() {
		http.Error(w, "rate limited", http.StatusTooManyRequests)
		return
	}
	select {
	case h.slots <- struct{}{}:
		defer func() { <-h.slots }()
	default:
		http.Error(w, "busy", http.StatusServiceUnavailable)
		return
	}
	upgrader := websocket.Upgrader{
		HandshakeTimeout: 5 * time.Second,
		CheckOrigin:      func(*http.Request) bool { return true }, // Validated against the configured public origin in routes.
	}
	ws, err := upgrader.Upgrade(w, req, nil)
	if err != nil {
		return
	}
	defer ws.Close()
	ws.SetReadDeadline(time.Now().Add(8 * time.Second))
	ws.SetReadLimit(1024)
	kind, data, err := ws.ReadMessage()
	var hello struct {
		Role, Channel, Resume string
		Snapshots, WatchPair  int
	}
	if err != nil || kind != websocket.TextMessage || json.Unmarshal(data, &hello) != nil ||
		!channelPattern.MatchString(hello.Channel) || (hello.Resume != "" && !channelPattern.MatchString(hello.Resume)) || (hello.Role != "phone" && hello.Role != "mac") {
		reject(ws, websocket.ClosePolicyViolation, "invalid handshake")
		return
	}
	role := phone
	if hello.Role == "mac" {
		if !authorized {
			reject(ws, websocket.ClosePolicyViolation, "authorization required")
			return
		}
		role = mac
	}
	// A watch rendezvous only carries the four short pairing messages. Never
	// admit a normal session or a snapshot reader to this temporary room.
	pair := hello.WatchPair == 1
	if (hello.WatchPair != 0 && !pair) || (pair && (hello.Snapshots != 0 || hello.Resume != "")) {
		reject(ws, websocket.ClosePolicyViolation, "invalid watch pairing")
		return
	}
	if pair {
		hello.Channel = "watch/" + hello.Channel
		expiry := time.AfterFunc(h.pairTTL, func() {
			reject(ws, websocket.CloseGoingAway, "pairing expired")
			ws.Close()
		})
		defer expiry.Stop()
	}
	r, release := h.acquire(hello.Channel)
	defer release()
	if !r.join(role, ws, hello.Resume, hello.Snapshots == 1) {
		return
	}
	defer r.leave(role, ws)
	if pair {
		ws.SetReadLimit(128)
	} else {
		ws.SetReadLimit(maxFrame)
	}
	// Gorilla dispatches pong handlers on the reader, including between fragments.
	// A pong during an upload must not shorten its frame deadline.
	transferring := false
	ws.SetPongHandler(func(string) error {
		if transferring {
			return nil
		}
		return ws.SetReadDeadline(time.Now().Add(h.idle))
	})
	done := make(chan struct{})
	defer close(done)
	go h.ping(ws, done)
	messages := rate.NewLimiter(180, 360)
	var buf []byte
	framesLeft := 1
	if role == mac {
		framesLeft = 3
	}
	for {
		ws.SetReadDeadline(time.Now().Add(h.idle))
		kind, src, err := ws.NextReader()
		if err != nil {
			return
		}
		if kind == websocket.TextMessage && role == mac && hello.Snapshots == 1 {
			if !messages.Allow() || !r.control(ws, src, h.bandwidth) {
				reject(ws, websocket.CloseUnsupportedData, "invalid snapshot")
				return
			}
			continue
		}
		if kind != websocket.BinaryMessage {
			reject(ws, websocket.CloseUnsupportedData, "expected binary")
			return
		}
		if !messages.Allow() {
			reject(ws, websocket.CloseTryAgainLater, "rate limited")
			return
		}
		if pair {
			if framesLeft == 0 {
				reject(ws, websocket.ClosePolicyViolation, "pairing finished")
				return
			}
			framesLeft--
			if buf == nil {
				buf = make([]byte, 128)
			}
		}
		if buf == nil {
			buf = make([]byte, 32<<10)
		}
		transferring = true
		ws.SetReadDeadline(time.Now().Add(transferLimit))
		if !r.forward(role, ws, src, h.bandwidth, buf) {
			return
		}
		transferring = false
	}
}
