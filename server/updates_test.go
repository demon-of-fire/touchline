package main

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Stands in for zsign: checks the password, then copies the token out as the "IPA".
const fakeZsign = `#!/bin/sh
while [ $# -gt 1 ]; do case "$1" in -p) pw="$2"; shift;; -o) out="$2"; shift;; -b) b="$2"; shift;; -k|-m|-t|-z) shift;; esac; shift; done
[ "$pw" = "right" ] || { echo "bad password $pw"; exit 1; }
printf '%s|' "$b" > "$out"; cat "$1"/Payload/Touchline.app/UpdateToken.txt >> "$out"
`

func updateServer(t *testing.T) (*Updates, *httptest.Server) {
	t.Helper()
	dir := t.TempDir()
	tool := filepath.Join(dir, "zsign")
	if err := os.WriteFile(tool, []byte(fakeZsign), 0o755); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	u := newUpdates(filepath.Join(dir, "updates"), tool, srv.URL)
	u.routes(mux)

	var ipa bytes.Buffer
	zw := zip.NewWriter(&ipa)
	f, _ := zw.Create("Payload/Touchline.app/Info.plist")
	f.Write([]byte("plist"))
	zw.Close()
	os.WriteFile(filepath.Join(u.dir, "release", "Touchline.ipa"), ipa.Bytes(), 0o600)
	os.WriteFile(filepath.Join(u.dir, "release", "release.json"), []byte(`{"version":"5.1.0","build":42}`), 0o600)
	return u, srv
}

func enroll(t *testing.T, srv *httptest.Server, password, bundle string) (int, installReply) {
	t.Helper()
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	f, _ := mw.CreateFormFile("p12", "a.p12")
	f.Write([]byte("SECRETKEY"))
	f, _ = mw.CreateFormFile("profile", "a.mobileprovision")
	f.Write([]byte("<key>ExpirationDate</key>\n<date>2027-05-01T00:00:00Z</date>"))
	mw.WriteField("password", password)
	mw.WriteField("bundle", bundle)
	mw.Close()
	res, err := http.Post(srv.URL+"/updates/enroll", mw.FormDataContentType(), &body)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	var out installReply
	json.NewDecoder(res.Body).Decode(&out)
	return res.StatusCode, out
}

func postJSON(t *testing.T, target string, body any) (int, installReply) {
	t.Helper()
	data, _ := json.Marshal(body)
	res, err := http.Post(target, "application/json", bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	var out installReply
	json.NewDecoder(res.Body).Decode(&out)
	return res.StatusCode, out
}

func get(t *testing.T, target string) (int, string) {
	t.Helper()
	res, err := http.Get(target)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(res.Body)
	return res.StatusCode, string(data)
}

func TestSetUpThenUpdate(t *testing.T) {
	u, srv := updateServer(t)
	code, first := enroll(t, srv, "right", "com.example.mine")
	if code != 200 || first.Token == "" || first.Build != 42 || first.Expires != "2027-05-01T00:00:00Z" {
		t.Fatalf("enroll: %d %+v", code, first)
	}
	code, next := postJSON(t, srv.URL+"/updates/install", map[string]string{"token": first.Token, "bundle": "com.example.mine"})
	if code != 200 {
		t.Fatalf("install: %d", code)
	}
	link, _ := url.Parse(next.Install)
	if link.Scheme != "itms-services" {
		t.Fatalf("link %q", next.Install)
	}
	code, plist := get(t, link.Query().Get("url"))
	if code != 200 || !strings.Contains(plist, "<string>com.example.mine</string>") {
		t.Fatalf("manifest: %d %s", code, plist)
	}
	_, ipa := get(t, strings.Replace(link.Query().Get("url"), "manifest.plist", "Touchline.ipa", 1))
	if ipa != "com.example.mine|"+first.Token {
		t.Fatalf("the app did not get its token: %q", ipa)
	}
	// Nothing readable, and no key, is left on disk.
	filepath.Walk(filepath.Join(u.dir, "signers"), func(p string, i os.FileInfo, _ error) error {
		if !i.IsDir() {
			data, _ := os.ReadFile(p)
			if bytes.Contains(data, []byte("SECRETKEY")) || bytes.Contains(data, []byte("right")) || strings.Contains(first.Token, string(data)) {
				t.Error("certificate stored in the clear")
			}
		}
		return nil
	})
}

func TestBadCertificateIsNotStored(t *testing.T) {
	u, srv := updateServer(t)
	if code, _ := enroll(t, srv, "wrong", ""); code != 400 {
		t.Fatalf("got %d", code)
	}
	if left, _ := os.ReadDir(filepath.Join(u.dir, "signers")); len(left) != 0 {
		t.Fatal("stored a certificate that does not work")
	}
	if code, _ := enroll(t, srv, "right", "../../etc"); code != 400 {
		t.Fatalf("bad bundle: got %d", code)
	}
}

func TestTokensAreCheckedAndForgotten(t *testing.T) {
	_, srv := updateServer(t)
	_, mine := enroll(t, srv, "right", "")
	_, other := enroll(t, srv, "right", "")
	id, _, _ := strings.Cut(mine.Token, ".")
	_, wrongKey, _ := strings.Cut(other.Token, ".")
	for _, token := range []string{"", "x", "../../release/release.json.abc", id + "." + wrongKey} {
		if code, _ := postJSON(t, srv.URL+"/updates/install", map[string]string{"token": token}); code != 401 {
			t.Errorf("token %q: got %d", token, code)
		}
		if code, _ := postJSON(t, srv.URL+"/updates/forget", map[string]string{"token": token}); code != 401 {
			t.Errorf("forget %q: got %d", token, code)
		}
	}
	if code, _ := postJSON(t, srv.URL+"/updates/forget", map[string]string{"token": mine.Token}); code != 200 {
		t.Fatalf("forget: %d", code)
	}
	if code, _ := postJSON(t, srv.URL+"/updates/install", map[string]string{"token": mine.Token}); code != 401 {
		t.Fatalf("forgotten token still works: %d", code)
	}
}

func TestUpdateCleanup(t *testing.T) {
	u, srv := updateServer(t)
	_, out := enroll(t, srv, "right", "")
	old := time.Now().Add(-2 * time.Hour)
	installs, _ := filepath.Glob(filepath.Join(u.dir, "installs", "*"))
	os.Chtimes(installs[0], old, old)
	u.Cleanup()
	link, _ := url.Parse(out.Install)
	if code, _ := get(t, link.Query().Get("url")); code != 404 {
		t.Fatalf("old install still served: %d", code)
	}
	if code, _ := postJSON(t, srv.URL+"/updates/install", map[string]string{"token": out.Token}); code != 200 {
		t.Fatalf("certificate deleted too early: %d", code)
	}
}

// Runs in CI against the real signing tool, a real build and a throwaway certificate.
func TestRealZsign(t *testing.T) {
	tool, dir := os.Getenv("REAL_ZSIGN"), os.Getenv("REAL_FILES")
	if tool == "" {
		t.Skip("REAL_ZSIGN is not set")
	}
	read := func(name string) []byte {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	u := newUpdates(t.TempDir(), tool, "https://example.test")
	os.WriteFile(filepath.Join(u.dir, "release", "Touchline.ipa"), read("Touchline.ipa"), 0o600)
	os.WriteFile(filepath.Join(u.dir, "release", "release.json"), []byte(`{"version":"5.1.0","build":42}`), 0o600)
	s := signer{P12: read("k.p12"), Profile: read("p.mobileprovision"), Password: "ci-only"}
	out, err := u.sign(context.Background(), s, "the-token", defaultBundle)
	if err != nil {
		t.Fatal(err)
	}
	if out.Expires != "2030-01-01T00:00:00Z" {
		t.Errorf("expiry %q", out.Expires)
	}
	made, _ := filepath.Glob(filepath.Join(u.dir, "installs", "*", "Touchline.ipa"))
	zr, err := zip.OpenReader(made[0])
	if err != nil {
		t.Fatal(err)
	}
	defer zr.Close()
	found := map[string]bool{}
	for _, f := range zr.File {
		found[strings.TrimPrefix(f.Name, "Payload/Touchline.app/")] = true
	}
	for _, name := range []string{"Touchline", "Info.plist", "UpdateToken.txt", "embedded.mobileprovision", "_CodeSignature/CodeResources"} {
		if !found[name] {
			t.Errorf("signed app has no %s", name)
		}
	}
	if err := copyFile(made[0], filepath.Join(dir, "signed.ipa")); err != nil {
		t.Fatal(err)
	}
	s.Password = "wrong"
	if _, err := u.sign(context.Background(), s, "the-token", defaultBundle); err == nil {
		t.Error("signed with the wrong password")
	}
}

func TestRelativeToolPath(t *testing.T) {
	u, _ := updateServer(t)
	home, _ := os.Getwd()
	os.Chdir(filepath.Dir(u.zsign))
	defer os.Chdir(home)
	u.zsign = newUpdates(u.dir, "./zsign", "").zsign
	if _, err := u.sign(context.Background(), signer{Password: "right"}, "t", defaultBundle); err != nil {
		t.Fatal(err)
	}
}
