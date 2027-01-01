package main

import (
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const maxWorldSize = 20 * 1024 * 1024 // 20 MB

type WorldStore struct {
	dir string
}

func newWorldStore(dir string) *WorldStore {
	os.MkdirAll(dir, 0755)
	return &WorldStore{dir: dir}
}

func (s *WorldStore) safeName(id string) (string, error) {
	clean := filepath.Base(id)
	if clean != id || strings.ContainsAny(id, "./\\") || id == "" {
		return "", fmt.Errorf("invalid world id")
	}
	return filepath.Join(s.dir, clean+".json"), nil
}

func (s *WorldStore) Put(id string, data []byte) error {
	if len(data) > maxWorldSize {
		return fmt.Errorf("world too large (%d bytes, max %d)", len(data), maxWorldSize)
	}
	path, err := s.safeName(id)
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (s *WorldStore) Get(id string) ([]byte, error) {
	path, err := s.safeName(id)
	if err != nil {
		return nil, err
	}
	return os.ReadFile(path)
}

func (s *WorldStore) Delete(id string) error {
	path, err := s.safeName(id)
	if err != nil {
		return err
	}
	err = os.Remove(path)
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

const worldMaxAge = 7 * 24 * time.Hour

func (s *WorldStore) Cleanup() {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-worldMaxAge)
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		if info.ModTime().Before(cutoff) {
			path := filepath.Join(s.dir, e.Name())
			os.Remove(path)
			log.Printf("cleaned up stale world: %s (last modified %s)", e.Name(), info.ModTime().Format(time.RFC3339))
		}
	}
}
