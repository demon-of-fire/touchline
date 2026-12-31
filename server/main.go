package main

import (
	"context"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
)

var upgrader = websocket.Upgrader{
	CheckOrigin: func(r *http.Request) bool { return true },
}

var rooms = &RoomManager{}
var worlds *WorldStore

func main() {
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	worldsDir := os.Getenv("WORLDS_DIR")
	if worldsDir == "" {
		worldsDir = "./worlds"
	}
	worlds = newWorldStore(worldsDir)

	mux := http.NewServeMux()
	mux.HandleFunc("POST /rooms", handleCreateRoom)
	mux.HandleFunc("GET /rooms/{code}/ws", handleWS)
	mux.HandleFunc("PUT /worlds/{id}", handlePutWorld)
	mux.HandleFunc("GET /worlds/{id}", handleGetWorld)
	mux.HandleFunc("DELETE /worlds/{id}", handleDeleteWorld)
	mux.HandleFunc("GET /worlds/{id}/ws", handleWorldWS)
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("ok"))
	})

	srv := &http.Server{Addr: ":" + port, Handler: mux}

	// Room cleanup every 60 seconds.
	go func() {
		for {
			time.Sleep(60 * time.Second)
			rooms.cleanup()
		}
	}()

	// World cleanup every hour: delete saves older than 7 days.
	go func() {
		worlds.Cleanup()
		for {
			time.Sleep(1 * time.Hour)
			worlds.Cleanup()
		}
	}()

	// Graceful shutdown.
	go func() {
		sig := make(chan os.Signal, 1)
		signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
		<-sig
		log.Println("shutting down")
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		srv.Shutdown(ctx)
	}()

	log.Printf("touchline relay listening on :%s", port)
	if err := srv.ListenAndServe(); err != http.ErrServerClosed {
		log.Fatal(err)
	}
}

// POST /rooms -> {"code": "123456"}
func handleCreateRoom(w http.ResponseWriter, r *http.Request) {
	room := rooms.create()
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]string{"code": room.code})
}

// GET /rooms/:code/ws?name=Player
func handleWS(w http.ResponseWriter, r *http.Request) {
	code := r.PathValue("code")
	name := r.URL.Query().Get("name")
	if name == "" {
		name = "Player"
	}

	room := rooms.get(code)
	if room == nil {
		http.Error(w, `{"error":"room not found"}`, http.StatusNotFound)
		return
	}

	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("upgrade error: %v", err)
		return
	}

	client := &Client{conn: conn, name: name, send: make(chan []byte, 64)}
	slot, err := room.addClient(client)
	if err != nil {
		conn.WriteJSON(map[string]string{"type": "roomFull"})
		conn.Close()
		return
	}

	// Writer goroutine: owns all writes to conn. Start before any sends.
	go func() {
		ticker := time.NewTicker(pingInterval)
		defer ticker.Stop()
		defer conn.Close()
		for {
			select {
			case msg, ok := <-client.send:
				if !ok {
					return
				}
				conn.SetWriteDeadline(time.Now().Add(writeTimeout))
				if err := conn.WriteMessage(websocket.TextMessage, msg); err != nil {
					return
				}
			case <-ticker.C:
				conn.SetWriteDeadline(time.Now().Add(writeTimeout))
				if err := conn.WriteMessage(websocket.PingMessage, nil); err != nil {
					return
				}
			}
		}
	}()

	// Tell the new client their role.
	role := "host"
	if slot == 1 {
		role = "guest"
	}
	helloMsg, _ := json.Marshal(map[string]string{"type": "hello", "name": name, "role": role})
	client.send <- helloMsg

	// If there's already an opponent, tell both sides.
	if other := room.other(client); other != nil {
		ojMsg, _ := json.Marshal(map[string]string{"type": "opponentJoined", "name": name})
		select {
		case other.send <- ojMsg:
		default:
		}
		myMsg, _ := json.Marshal(map[string]string{"type": "opponentJoined", "name": other.name})
		client.send <- myMsg
	}

	// Send buffered messages to reconnecting clients.
	if slot == 1 {
		for _, msg := range room.drainBuffer() {
			client.send <- msg
		}
	}

	// Reader loop: forward messages to the other client.
	conn.SetReadLimit(maxMessageSize)
	conn.SetReadDeadline(time.Now().Add(pongTimeout))
	conn.SetPongHandler(func(string) error {
		conn.SetReadDeadline(time.Now().Add(pongTimeout))
		return nil
	})

	defer func() {
		room.removeClient(client)
		close(client.send)
		if other := room.other(client); other != nil {
			msg, _ := json.Marshal(map[string]string{"type": "opponentLeft"})
			select {
			case other.send <- msg:
			default:
			}
		}
	}()

	for {
		_, msg, err := conn.ReadMessage()
		if err != nil {
			return
		}
		conn.SetReadDeadline(time.Now().Add(pongTimeout))

		room.pushBuffer(msg)

		if other := room.other(client); other != nil {
			select {
			case other.send <- msg:
			default:
			}
		}
	}
}

// GET /worlds/:id/ws?name=Player
// Auto-creates a room for this world ID. Both players connect here to resume.
func handleWorldWS(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validWorldID(id) {
		http.Error(w, `{"error":"invalid id"}`, http.StatusBadRequest)
		return
	}
	name := r.URL.Query().Get("name")
	if name == "" {
		name = "Player"
	}

	roomKey := "world:" + id
	room := rooms.getOrCreate(roomKey)

	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("upgrade error: %v", err)
		return
	}

	client := &Client{conn: conn, name: name, send: make(chan []byte, 64)}
	slot, err := room.addClient(client)
	if err != nil {
		conn.WriteJSON(map[string]string{"type": "roomFull"})
		conn.Close()
		return
	}

	role := "host"
	if slot == 1 {
		role = "guest"
	}
	// Writer goroutine: owns all writes to conn. Start before any sends.
	go func() {
		ticker := time.NewTicker(pingInterval)
		defer ticker.Stop()
		defer conn.Close()
		for {
			select {
			case msg, ok := <-client.send:
				if !ok {
					return
				}
				conn.SetWriteDeadline(time.Now().Add(writeTimeout))
				if err := conn.WriteMessage(websocket.TextMessage, msg); err != nil {
					return
				}
			case <-ticker.C:
				conn.SetWriteDeadline(time.Now().Add(writeTimeout))
				if err := conn.WriteMessage(websocket.PingMessage, nil); err != nil {
					return
				}
			}
		}
	}()

	helloMsg, _ := json.Marshal(map[string]string{"type": "hello", "name": name, "role": role})
	client.send <- helloMsg

	if other := room.other(client); other != nil {
		ojMsg, _ := json.Marshal(map[string]string{"type": "opponentJoined", "name": name})
		select {
		case other.send <- ojMsg:
		default:
		}
		myMsg, _ := json.Marshal(map[string]string{"type": "opponentJoined", "name": other.name})
		client.send <- myMsg
	}

	if slot == 1 {
		for _, msg := range room.drainBuffer() {
			client.send <- msg
		}
	}

	conn.SetReadLimit(maxMessageSize)
	conn.SetReadDeadline(time.Now().Add(pongTimeout))
	conn.SetPongHandler(func(string) error {
		conn.SetReadDeadline(time.Now().Add(pongTimeout))
		return nil
	})

	defer func() {
		room.removeClient(client)
		close(client.send)
		if other := room.other(client); other != nil {
			msg, _ := json.Marshal(map[string]string{"type": "opponentLeft"})
			select {
			case other.send <- msg:
			default:
			}
		}
	}()

	for {
		_, msg, err := conn.ReadMessage()
		if err != nil {
			return
		}
		conn.SetReadDeadline(time.Now().Add(pongTimeout))
		room.pushBuffer(msg)
		if other := room.other(client); other != nil {
			select {
			case other.send <- msg:
			default:
			}
		}
	}
}

// PUT /worlds/:id
func handlePutWorld(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validWorldID(id) {
		http.Error(w, `{"error":"invalid id"}`, http.StatusBadRequest)
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, int64(maxWorldSize)+1))
	if err != nil {
		http.Error(w, `{"error":"read failed"}`, http.StatusInternalServerError)
		return
	}
	if err := worlds.Put(id, body); err != nil {
		http.Error(w, `{"error":"`+err.Error()+`"}`, http.StatusBadRequest)
		return
	}
	w.WriteHeader(http.StatusOK)
}

// GET /worlds/:id
func handleGetWorld(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validWorldID(id) {
		http.Error(w, `{"error":"invalid id"}`, http.StatusBadRequest)
		return
	}
	data, err := worlds.Get(id)
	if err != nil {
		http.Error(w, `{"error":"not found"}`, http.StatusNotFound)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Write(data)
}

// DELETE /worlds/:id
func handleDeleteWorld(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !validWorldID(id) {
		http.Error(w, `{"error":"invalid id"}`, http.StatusBadRequest)
		return
	}
	worlds.Delete(id)
	w.WriteHeader(http.StatusOK)
}

func validWorldID(id string) bool {
	if id == "" || len(id) > 64 {
		return false
	}
	for _, c := range id {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			return false
		}
	}
	return !strings.Contains(id, "..")
}
