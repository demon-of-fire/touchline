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
	updates := newUpdates(envOr("UPDATES_DIR", "./updates"), envOr("ZSIGN", "./zsign"),
		envOr("PUBLIC_URL", "https://132-145-17-30.sslip.io"))
	updates.routes(mux)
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
			updates.Cleanup()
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

func envOr(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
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

	serveClient(room, conn, name)
}

// serveClient runs one player's connection until it closes.
func serveClient(room *Room, conn *websocket.Conn, name string) {
	client := &Client{conn: conn, name: name, send: make(chan []byte, 64)}
	if err := room.join(client); err != nil {
		conn.WriteJSON(map[string]string{"type": "roomFull"})
		conn.Close()
		return
	}
	defer room.leave(client)

	// Writer goroutine: owns all writes to conn.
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

	conn.SetReadLimit(maxMessageSize)
	conn.SetReadDeadline(time.Now().Add(pongTimeout))
	conn.SetPongHandler(func(string) error {
		conn.SetReadDeadline(time.Now().Add(pongTimeout))
		return nil
	})
	for {
		_, msg, err := conn.ReadMessage()
		if err != nil {
			return
		}
		conn.SetReadDeadline(time.Now().Add(pongTimeout))
		room.relay(client, msg)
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

	serveClient(room, conn, name)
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
