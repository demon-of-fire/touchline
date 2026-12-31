package main

import (
	"crypto/rand"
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
	code      string
	clients   [2]*Client
	mu        sync.Mutex
	created   time.Time
	buffer    [][]byte
	bufferMu  sync.Mutex
}

const (
	maxBuffer      = 50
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
		buffer:  make([][]byte, 0, maxBuffer),
	}
}

func (r *Room) addClient(c *Client) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for i := range r.clients {
		if r.clients[i] == nil {
			r.clients[i] = c
			return i, nil
		}
	}
	return -1, fmt.Errorf("room full")
}

func (r *Room) removeClient(c *Client) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for i := range r.clients {
		if r.clients[i] == c {
			r.clients[i] = nil
		}
	}
}

func (r *Room) other(c *Client) *Client {
	r.mu.Lock()
	defer r.mu.Unlock()
	for _, cl := range r.clients {
		if cl != nil && cl != c {
			return cl
		}
	}
	return nil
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

func (r *Room) pushBuffer(msg []byte) {
	r.bufferMu.Lock()
	defer r.bufferMu.Unlock()
	if len(r.buffer) >= maxBuffer {
		r.buffer = r.buffer[1:]
	}
	cp := make([]byte, len(msg))
	copy(cp, msg)
	r.buffer = append(r.buffer, cp)
}

func (r *Room) drainBuffer() [][]byte {
	r.bufferMu.Lock()
	defer r.bufferMu.Unlock()
	out := make([][]byte, len(r.buffer))
	copy(out, r.buffer)
	return out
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
