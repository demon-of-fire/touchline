package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func setupServerT(t *testing.T) *httptest.Server {
	worlds = newWorldStore(t.TempDir())
	rooms = &RoomManager{}

	mux := http.NewServeMux()
	mux.HandleFunc("POST /rooms", handleCreateRoom)
	mux.HandleFunc("GET /rooms/{code}/ws", handleWS)
	mux.HandleFunc("PUT /worlds/{id}", handlePutWorld)
	mux.HandleFunc("GET /worlds/{id}", handleGetWorld)
	mux.HandleFunc("DELETE /worlds/{id}", handleDeleteWorld)
	mux.HandleFunc("GET /worlds/{id}/ws", handleWorldWS)
	return httptest.NewServer(mux)
}

func createRoom(t *testing.T, baseURL string) string {
	resp, err := http.Post(baseURL+"/rooms", "", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("create room: got %d", resp.StatusCode)
	}
	var body map[string]string
	json.NewDecoder(resp.Body).Decode(&body)
	code := body["code"]
	if len(code) != 6 {
		t.Fatalf("expected 6-digit code, got %q", code)
	}
	return code
}

func connectWS(t *testing.T, baseURL, code, name string) *websocket.Conn {
	wsURL := "ws" + strings.TrimPrefix(baseURL, "http") + "/rooms/" + code + "/ws?name=" + name
	conn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("ws connect: %v", err)
	}
	return conn
}

func readJSON(t *testing.T, conn *websocket.Conn) map[string]any {
	conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var msg map[string]any
	if err := conn.ReadJSON(&msg); err != nil {
		t.Fatalf("read json: %v", err)
	}
	return msg
}

func TestCreateRoomAndRelay(t *testing.T) {
	srv := setupServerT(t)
	defer srv.Close()

	code := createRoom(t, srv.URL)

	// Host connects.
	host := connectWS(t, srv.URL, code, "Alice")
	defer host.Close()
	hello := readJSON(t, host)
	if hello["type"] != "hello" || hello["role"] != "host" {
		t.Fatalf("host hello: %v", hello)
	}

	// Guest connects.
	guest := connectWS(t, srv.URL, code, "Bob")
	defer guest.Close()
	guestHello := readJSON(t, guest)
	if guestHello["type"] != "hello" || guestHello["role"] != "guest" {
		t.Fatalf("guest hello: %v", guestHello)
	}

	// Host sees opponent joined.
	joined := readJSON(t, host)
	if joined["type"] != "opponentJoined" || joined["name"] != "Bob" {
		t.Fatalf("host opponentJoined: %v", joined)
	}

	// Guest sees opponent joined.
	guestJoined := readJSON(t, guest)
	if guestJoined["type"] != "opponentJoined" || guestJoined["name"] != "Alice" {
		t.Fatalf("guest opponentJoined: %v", guestJoined)
	}

	// Host sends a message, guest receives it.
	host.WriteJSON(map[string]string{"type": "ping"})
	msg := readJSON(t, guest)
	if msg["type"] != "ping" {
		t.Fatalf("relay host->guest: %v", msg)
	}

	// Guest sends a message, host receives it.
	guest.WriteJSON(map[string]string{"type": "pong"})
	msg2 := readJSON(t, host)
	if msg2["type"] != "pong" {
		t.Fatalf("relay guest->host: %v", msg2)
	}
}

func TestRoomMaxTwoClients(t *testing.T) {
	srv := setupServerT(t)
	defer srv.Close()

	code := createRoom(t, srv.URL)

	c1 := connectWS(t, srv.URL, code, "P1")
	defer c1.Close()
	readJSON(t, c1) // hello

	c2 := connectWS(t, srv.URL, code, "P2")
	defer c2.Close()
	readJSON(t, c2) // hello

	// Third client connects and should get roomFull.
	c3 := connectWS(t, srv.URL, code, "P3")
	defer c3.Close()
	msg := readJSON(t, c3)
	if msg["type"] != "roomFull" {
		t.Fatalf("expected roomFull, got %v", msg)
	}
}

func TestWorldStorage(t *testing.T) {
	srv := setupServerT(t)
	defer srv.Close()

	payload := `{"clubs":[],"season":"2024"}`

	// PUT
	req, _ := http.NewRequest("PUT", srv.URL+"/worlds/test-1", strings.NewReader(payload))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("put: %d", resp.StatusCode)
	}

	// GET
	resp, err = http.Get(srv.URL + "/worlds/test-1")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != payload {
		t.Fatalf("get: %q", string(body))
	}

	// DELETE
	req, _ = http.NewRequest("DELETE", srv.URL+"/worlds/test-1", nil)
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("delete: %d", resp.StatusCode)
	}

	// GET after delete -> 404
	resp, err = http.Get(srv.URL + "/worlds/test-1")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 404 {
		t.Fatalf("get after delete: %d", resp.StatusCode)
	}
}

func TestOpponentLeftNotification(t *testing.T) {
	srv := setupServerT(t)
	defer srv.Close()

	code := createRoom(t, srv.URL)

	host := connectWS(t, srv.URL, code, "Alice")
	defer host.Close()
	readJSON(t, host) // hello

	guest := connectWS(t, srv.URL, code, "Bob")
	readJSON(t, guest) // hello
	readJSON(t, host)  // opponentJoined
	readJSON(t, guest) // opponentJoined

	// Guest disconnects.
	guest.Close()
	time.Sleep(100 * time.Millisecond)

	// Host should get opponentLeft.
	msg := readJSON(t, host)
	if msg["type"] != "opponentLeft" {
		t.Fatalf("expected opponentLeft, got %v", msg)
	}
}

func TestReconnectGetsOnlyMissedMessages(t *testing.T) {
	srv := setupServerT(t)
	defer srv.Close()
	code := createRoom(t, srv.URL)

	host := connectWS(t, srv.URL, code, "Alice")
	defer host.Close()
	readJSON(t, host) // hello
	guest := connectWS(t, srv.URL, code, "Bob")
	readJSON(t, guest) // hello
	readJSON(t, guest) // opponentJoined
	readJSON(t, host)  // opponentJoined

	guest.WriteJSON(map[string]string{"type": "ready"})
	readJSON(t, host)
	host.WriteJSON(map[string]string{"type": "seen"})
	readJSON(t, guest)

	guest.Close()
	if msg := readJSON(t, host); msg["type"] != "opponentLeft" {
		t.Fatalf("expected opponentLeft, got %v", msg)
	}
	host.WriteJSON(map[string]string{"type": "missed"})
	time.Sleep(100 * time.Millisecond)

	guest = connectWS(t, srv.URL, code, "Bob")
	defer guest.Close()
	for _, want := range []string{"hello", "opponentJoined", "missed"} {
		if msg := readJSON(t, guest); msg["type"] != want {
			t.Fatalf("expected %s, got %v", want, msg)
		}
	}
	readJSON(t, host) // opponentJoined
	host.WriteJSON(map[string]string{"type": "after"})
	if msg := readJSON(t, guest); msg["type"] != "after" {
		t.Fatalf("replayed an old message: %v", msg)
	}
}

func TestWorldRoomConnectsBothPlayers(t *testing.T) {
	srv := setupServerT(t)
	defer srv.Close()
	dial := func(name string) *websocket.Conn {
		url := "ws" + strings.TrimPrefix(srv.URL, "http") + "/worlds/w-1/ws?name=" + name
		conn, _, err := websocket.DefaultDialer.Dial(url, nil)
		if err != nil {
			t.Fatal(err)
		}
		return conn
	}
	a := dial("Alice")
	defer a.Close()
	readJSON(t, a)
	b := dial("Bob")
	defer b.Close()
	readJSON(t, b)
	if msg := readJSON(t, a); msg["type"] != "opponentJoined" || msg["name"] != "Bob" {
		t.Fatalf("got %v", msg)
	}
}
