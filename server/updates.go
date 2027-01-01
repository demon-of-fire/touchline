package main

import (
	"archive/zip"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

//go:embed web/updates.html
var updatesPage []byte

const (
	installTTL    = time.Hour
	signerTTL     = 180 * 24 * time.Hour
	maxSigners    = 100
	maxEnrollSize = 1 << 20
	signTimeout   = 2 * time.Minute
	defaultBundle = "com.goonersllc.touchline"
)

var (
	bundlePattern  = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]{2,154}$`)
	hexPattern     = regexp.MustCompile(`^[0-9a-f]{32}$`)
	expiryPattern  = regexp.MustCompile(`<key>ExpirationDate</key>\s*<date>([^<]+)</date>`)
	errNoRelease   = errors.New("no version has been published yet")
	errBadToken    = errors.New("this phone is not set up for updates")
	errSignFailed  = errors.New("signing failed: check the password, and that the certificate and profile belong together")
	errTooManyKeys = errors.New("too many certificates are stored")
)

// Release describes the unsigned build that is offered to phones.
type Release struct {
	Version string `json:"version"`
	Build   int    `json:"build"`
	Commit  string `json:"commit"`
	SHA256  string `json:"sha256"`
	Notes   string `json:"notes"`
}

// signer is what one player uploads. On disk it is encrypted with a key that
// only their token holds, so the stored file alone is useless.
type signer struct {
	P12      []byte
	Profile  []byte
	Password string
}

type Updates struct {
	dir       string
	zsign     string
	publicURL string
	// One signing at a time: each one unpacks the whole app.
	signing sync.Mutex
}

func newUpdates(dir, zsign, publicURL string) *Updates {
	for _, d := range []string{"release", "signers", "installs"} {
		if err := os.MkdirAll(filepath.Join(dir, d), 0o700); err != nil {
			log.Printf("updates: %v", err)
		}
	}
	// Signing runs in a temporary folder, where a relative path would not work.
	if abs, err := filepath.Abs(zsign); err == nil {
		zsign = abs
	}
	return &Updates{dir: dir, zsign: zsign, publicURL: strings.TrimRight(publicURL, "/")}
}

func (u *Updates) routes(mux *http.ServeMux) {
	mux.HandleFunc("GET /updates", u.handlePage)
	mux.HandleFunc("GET /updates/latest", u.handleLatest)
	mux.HandleFunc("GET /updates/Touchline.ipa", u.handleUnsigned)
	mux.HandleFunc("POST /updates/enroll", u.handleEnroll)
	mux.HandleFunc("POST /updates/install", u.handleInstall)
	mux.HandleFunc("POST /updates/forget", u.handleForget)
	mux.HandleFunc("GET /updates/i/{id}/{file}", u.handleInstallFile)
}

// MARK: Pages and downloads

func (u *Updates) handlePage(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("X-Robots-Tag", "noindex")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Write(updatesPage)
}

func (u *Updates) latest() (Release, error) {
	var rel Release
	data, err := os.ReadFile(filepath.Join(u.dir, "release", "release.json"))
	if err != nil {
		return rel, errNoRelease
	}
	return rel, json.Unmarshal(data, &rel)
}

func (u *Updates) handleLatest(w http.ResponseWriter, r *http.Request) {
	rel, err := u.latest()
	if err != nil {
		fail(w, http.StatusNotFound, errNoRelease)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	reply(w, rel)
}

func (u *Updates) handleUnsigned(w http.ResponseWriter, r *http.Request) {
	sendIPA(w, r, filepath.Join(u.dir, "release", "Touchline.ipa"))
}

func (u *Updates) handleInstallFile(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !hexPattern.MatchString(id) {
		http.NotFound(w, r)
		return
	}
	dir := filepath.Join(u.dir, "installs", id)
	switch r.PathValue("file") {
	case "manifest.plist":
		w.Header().Set("Content-Type", "application/xml")
		http.ServeFile(w, r, filepath.Join(dir, "manifest.plist"))
	case "Touchline.ipa":
		sendIPA(w, r, filepath.Join(dir, "Touchline.ipa"))
	default:
		http.NotFound(w, r)
	}
}

func sendIPA(w http.ResponseWriter, r *http.Request, path string) {
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Disposition", `attachment; filename="Touchline.ipa"`)
	http.ServeFile(w, r, path)
}

// MARK: Setting up a phone and installing

type installReply struct {
	Token   string `json:"token,omitempty"`
	Install string `json:"install"`
	Version string `json:"version"`
	Build   int    `json:"build"`
	Expires string `json:"expires,omitempty"`
}

// handleEnroll checks an uploaded certificate by signing the current build
// with it, and only then stores it.
func (u *Updates) handleEnroll(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxEnrollSize)
	if err := r.ParseMultipartForm(maxEnrollSize); err != nil {
		fail(w, http.StatusBadRequest, errors.New("those files are too large to be a certificate and profile"))
		return
	}
	defer r.MultipartForm.RemoveAll()
	p12, err1 := formFile(r, "p12")
	profile, err2 := formFile(r, "profile")
	if err1 != nil || err2 != nil {
		fail(w, http.StatusBadRequest, errors.New("choose both the certificate and the profile"))
		return
	}
	bundle, err := bundleID(r.FormValue("bundle"))
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	stored, _ := os.ReadDir(filepath.Join(u.dir, "signers"))
	if len(stored) >= maxSigners {
		fail(w, http.StatusServiceUnavailable, errTooManyKeys)
		return
	}
	s := signer{P12: p12, Profile: profile, Password: r.FormValue("password")}
	token, id, key := newToken()
	out, err := u.sign(r.Context(), s, token, bundle)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	if err := u.store(id, key, s); err != nil {
		log.Printf("updates: store: %v", err)
		fail(w, http.StatusInternalServerError, errors.New("could not save the certificate"))
		return
	}
	out.Token = token
	reply(w, out)
}

// handleInstall signs the newest build for a phone that is already set up.
func (u *Updates) handleInstall(w http.ResponseWriter, r *http.Request) {
	var body struct{ Token, Bundle string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&body) != nil {
		fail(w, http.StatusBadRequest, errBadToken)
		return
	}
	bundle, err := bundleID(body.Bundle)
	if err != nil {
		fail(w, http.StatusBadRequest, err)
		return
	}
	s, err := u.load(body.Token)
	if err != nil {
		fail(w, http.StatusUnauthorized, errBadToken)
		return
	}
	out, err := u.sign(r.Context(), s, body.Token, bundle)
	if err != nil {
		fail(w, http.StatusBadGateway, err)
		return
	}
	reply(w, out)
}

// handleForget deletes a stored certificate. Only its token can do it.
func (u *Updates) handleForget(w http.ResponseWriter, r *http.Request) {
	var body struct{ Token string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&body) != nil {
		fail(w, http.StatusBadRequest, errBadToken)
		return
	}
	if _, err := u.load(body.Token); err != nil {
		fail(w, http.StatusUnauthorized, errBadToken)
		return
	}
	id, _, _ := splitToken(body.Token)
	if err := os.Remove(filepath.Join(u.dir, "signers", id)); err != nil {
		fail(w, http.StatusInternalServerError, errors.New("could not delete the certificate"))
		return
	}
	reply(w, map[string]bool{"deleted": true})
}

// MARK: Signing

func (u *Updates) sign(ctx context.Context, s signer, token, bundle string) (installReply, error) {
	u.signing.Lock()
	defer u.signing.Unlock()
	var out installReply
	rel, err := u.latest()
	if err != nil {
		return out, errNoRelease
	}
	work, err := os.MkdirTemp("", "touchline-sign-")
	if err != nil {
		return out, errors.New("the server is out of space")
	}
	defer os.RemoveAll(work)

	app := filepath.Join(work, "app")
	if err := unzip(filepath.Join(u.dir, "release", "Touchline.ipa"), app); err != nil {
		log.Printf("updates: unzip: %v", err)
		return out, errNoRelease
	}
	bundles, _ := filepath.Glob(filepath.Join(app, "Payload", "*.app"))
	if len(bundles) != 1 {
		return out, errNoRelease
	}
	// The installed app reads this to ask for its next update.
	p12, profile, ipa := filepath.Join(work, "key.p12"), filepath.Join(work, "app.mobileprovision"), filepath.Join(work, "Touchline.ipa")
	for path, data := range map[string][]byte{
		filepath.Join(bundles[0], "UpdateToken.txt"): []byte(token),
		p12:     s.P12,
		profile: s.Profile,
	} {
		if err := os.WriteFile(path, data, 0o600); err != nil {
			return out, errors.New("the server is out of space")
		}
	}

	ctx, cancel := context.WithTimeout(ctx, signTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, u.zsign, "-f", "-z", "6", "-t", work, "-k", p12, "-p", s.Password, "-m", profile, "-b", bundle, "-o", ipa, app)
	cmd.Dir = work
	output, err := cmd.CombinedOutput()
	if info, statErr := os.Stat(ipa); err != nil || statErr != nil || info.Size() == 0 {
		text := string(output)
		if s.Password != "" {
			text = strings.ReplaceAll(text, s.Password, "***")
		}
		log.Printf("updates: zsign failed: %v: %.600s", err, text)
		return out, errSignFailed
	}

	id := randomHex(16)
	dir := filepath.Join(u.dir, "installs", id)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return out, err
	}
	if err := copyFile(ipa, filepath.Join(dir, "Touchline.ipa")); err != nil {
		os.RemoveAll(dir)
		return out, err
	}
	base := u.publicURL + "/updates/i/" + id
	if err := os.WriteFile(filepath.Join(dir, "manifest.plist"), manifest(base+"/Touchline.ipa", bundle, rel.Version), 0o600); err != nil {
		os.RemoveAll(dir)
		return out, err
	}
	out = installReply{
		Install: "itms-services://?action=download-manifest&url=" + url.QueryEscape(base+"/manifest.plist"),
		Version: rel.Version,
		Build:   rel.Build,
	}
	if m := expiryPattern.FindSubmatch(s.Profile); m != nil {
		out.Expires = string(m[1])
	}
	return out, nil
}

func manifest(ipa, bundle, version string) []byte {
	return []byte(fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>%s</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>%s</string><key>bundle-version</key><string>%s</string><key>kind</key><string>software</string><key>title</key><string>Touchline</string></dict>
</dict></array></dict></plist>
`, escape(ipa), escape(bundle), escape(version)))
}

func escape(s string) string {
	var b strings.Builder
	xml.EscapeText(&b, []byte(s))
	return b.String()
}

// MARK: Stored certificates

// A token is "<file name>.<encryption key>". The key is never written down here.
func newToken() (token, id string, key []byte) {
	id = randomHex(16)
	key = make([]byte, 32)
	rand.Read(key)
	return id + "." + base64.RawURLEncoding.EncodeToString(key), id, key
}

func splitToken(token string) (id string, key []byte, err error) {
	id, encoded, ok := strings.Cut(token, ".")
	if !ok || !hexPattern.MatchString(id) {
		return "", nil, errBadToken
	}
	key, err = base64.RawURLEncoding.DecodeString(encoded)
	if err != nil || len(key) != 32 {
		return "", nil, errBadToken
	}
	return id, key, nil
}

func sealer(key []byte) (cipher.AEAD, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

func (u *Updates) store(id string, key []byte, s signer) error {
	plain, err := json.Marshal(s)
	if err != nil {
		return err
	}
	gcm, err := sealer(key)
	if err != nil {
		return err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(u.dir, "signers", id), gcm.Seal(nonce, nonce, plain, []byte(id)), 0o600)
}

func (u *Updates) load(token string) (signer, error) {
	var s signer
	id, key, err := splitToken(token)
	if err != nil {
		return s, err
	}
	path := filepath.Join(u.dir, "signers", id)
	data, err := os.ReadFile(path)
	if err != nil {
		return s, errBadToken
	}
	gcm, err := sealer(key)
	if err != nil || len(data) < gcm.NonceSize() {
		return s, errBadToken
	}
	plain, err := gcm.Open(nil, data[:gcm.NonceSize()], data[gcm.NonceSize():], []byte(id))
	if err != nil {
		return s, errBadToken
	}
	now := time.Now()
	os.Chtimes(path, now, now)
	return s, json.Unmarshal(plain, &s)
}

// Cleanup removes signed copies after an hour and certificates nobody has
// used for 180 days.
func (u *Updates) Cleanup() {
	for name, ttl := range map[string]time.Duration{"installs": installTTL, "signers": signerTTL} {
		entries, _ := os.ReadDir(filepath.Join(u.dir, name))
		for _, e := range entries {
			if info, err := e.Info(); err == nil && time.Since(info.ModTime()) > ttl {
				os.RemoveAll(filepath.Join(u.dir, name, e.Name()))
			}
		}
	}
}

// MARK: Helpers

func bundleID(s string) (string, error) {
	if s == "" {
		return defaultBundle, nil
	}
	if !bundlePattern.MatchString(s) {
		return "", errors.New("that app ID is not valid")
	}
	return s, nil
}

func formFile(r *http.Request, name string) ([]byte, error) {
	f, _, err := r.FormFile(name)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(f)
	if err == nil && len(data) == 0 {
		err = errors.New("empty file")
	}
	return data, err
}

func randomHex(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func reply(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, status int, err error) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
}

func copyFile(from, to string) error {
	in, err := os.Open(from)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(to, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

func unzip(archive, dest string) error {
	zr, err := zip.OpenReader(archive)
	if err != nil {
		return err
	}
	defer zr.Close()
	for _, f := range zr.File {
		if !filepath.IsLocal(f.Name) {
			return fmt.Errorf("unsafe path %q", f.Name)
		}
		path := filepath.Join(dest, f.Name)
		if f.FileInfo().IsDir() {
			if err := os.MkdirAll(path, 0o755); err != nil {
				return err
			}
			continue
		}
		if !f.Mode().IsRegular() {
			return fmt.Errorf("unexpected file type %q", f.Name)
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			return err
		}
		if err := extract(f, path); err != nil {
			return err
		}
	}
	return nil
}

func extract(f *zip.File, path string) error {
	in, err := f.Open()
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, f.Mode().Perm()|0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}
