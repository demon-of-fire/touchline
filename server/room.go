package main

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"math/big"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

type Client struct {
	conn *websocket.Conn
	name string
	send chan []byte
}

type Room struct {
	code    string
	clients [2]*Client
	mu      sync.Mutex
	created time.Time
	// Messages waiting for the player in each slot while they are away.
	pending [2][][]byte
}

const (
	maxPending     = 20
	roomTTL        = 30 * time.Minute
	writeTimeout   = 30 * time.Second
	pongTimeout    = 60 * time.Second
	pingInterval   = 30 * time.Second
	maxMessageSize = 4 * 1024 * 1024
)

func newRoom(code string) *Room {
	return &Room{
		code:    code,
		created: time.Now(),
	}
}

func (r *Room) join(c *Client) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	slot := -1
	for i := range r.clients {
		if r.clients[i] == nil {
			slot = i
			break
		}
	}
	if slot < 0 {
		return fmt.Errorf("room full")
	}
	r.clients[slot] = c

	role := "host"
	if slot == 1 {
		role = "guest"
	}
	c.queue(notice(map[string]string{"type": "hello", "name": c.name, "role": role}))
	if other := r.clients[1-slot]; other != nil {
		other.queue(notice(map[string]string{"type": "opponentJoined", "name": c.name}))
		c.queue(notice(map[string]string{"type": "opponentJoined", "name": other.name}))
	}
	for _, msg := range r.pending[slot] {
		c.queue(msg)
	}
	r.pending[slot] = nil
	return nil
}

func (r *Room) leave(c *Client) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for i := range r.clients {
		if r.clients[i] == c {
			r.clients[i] = nil
			if other := r.clients[1-i]; other != nil {
				other.queue(notice(map[string]string{"type": "opponentLeft"}))
			}
		}
	}
	// Closed under the lock, so nobody can queue to it afterwards.
	close(c.send)
}

// relay passes msg to the other player, or keeps it until they are back.
func (r *Room) relay(from *Client, msg []byte) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for i := range r.clients {
		if r.clients[i] != from {
			continue
		}
		to := 1 - i
		if other := r.clients[to]; other != nil {
			other.queue(msg)
			return
		}
		if len(r.pending[to]) >= maxPending {
			r.pending[to] = r.pending[to][1:]
		}
		r.pending[to] = append(r.pending[to], msg)
		return
	}
}

// queue never blocks: a client too slow to keep up loses the message.
func (c *Client) queue(msg []byte) {
	select {
	case c.send <- msg:
	default:
	}
}

func notice(fields map[string]string) []byte {
	msg, _ := json.Marshal(fields)
	return msg
}

func (r *Room) clientCount() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	n := 0
	for _, c := range r.clients {
		if c != nil {
			n++
		}
	}
	return n
}

func (r *Room) expired() bool {
	return time.Since(r.created) > roomTTL && r.clientCount() == 0
}

// RoomManager holds all active rooms.
type RoomManager struct {
	rooms sync.Map
}

func (rm *RoomManager) create() *Room {
	for {
		code := randomCode()
		r := newRoom(code)
		if _, loaded := rm.rooms.LoadOrStore(code, r); !loaded {
			return r
		}
	}
}

func (rm *RoomManager) get(code string) *Room {
	v, ok := rm.rooms.Load(code)
	if !ok {
		return nil
	}
	return v.(*Room)
}

func (rm *RoomManager) getOrCreate(key string) *Room {
	r := newRoom(key)
	v, _ := rm.rooms.LoadOrStore(key, r)
	return v.(*Room)
}

func (rm *RoomManager) cleanup() {
	rm.rooms.Range(func(key, value any) bool {
		r := value.(*Room)
		if r.expired() {
			rm.rooms.Delete(key)
		}
		return true
	})
}

func randomCode() string {
	const digits = "0123456789"
	code := make([]byte, 6)
	for i := range code {
		n, _ := rand.Int(rand.Reader, big.NewInt(10))
		code[i] = digits[n.Int64()]
	}
	return string(code)
}
