package store

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// Store persists provider cookies and runtime config in a local JSON file.
type Store struct {
	mu      sync.RWMutex
	path    string
	cookies map[string]string
}

type filePayload struct {
	Cookies map[string]string `json:"cookies"`
}

// New loads or initializes a Store at the given JSON file path.
func New(path string) (*Store, error) {
	s := &Store{
		path:    path,
		cookies: make(map[string]string),
	}
	if err := s.load(); err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	return s, nil
}

func (s *Store) load() error {
	raw, err := os.ReadFile(s.path)
	if err != nil {
		return err
	}
	var payload filePayload
	if err := json.Unmarshal(raw, &payload); err != nil {
		return err
	}
	for k, v := range payload.Cookies {
		k = strings.ToLower(strings.TrimSpace(k))
		if k != "" && strings.TrimSpace(v) != "" {
			s.cookies[k] = strings.TrimSpace(v)
		}
	}
	return nil
}

func (s *Store) saveLocked() error {
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return err
	}
	payload := filePayload{Cookies: s.cookies}
	raw, err := json.MarshalIndent(payload, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, append(raw, '\n'), 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}

// GetCookie returns the stored cookie string for a provider ("netease", "qq", "soda").
func (s *Store) GetCookie(source string) string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.cookies[strings.ToLower(strings.TrimSpace(source))]
}

// SetCookie saves or clears (when empty) the cookie for a provider.
func (s *Store) SetCookie(source, cookie string) error {
	source = strings.ToLower(strings.TrimSpace(source))
	cookie = strings.TrimSpace(cookie)

	s.mu.Lock()
	defer s.mu.Unlock()
	if cookie == "" {
		delete(s.cookies, source)
	} else {
		s.cookies[source] = cookie
	}
	return s.saveLocked()
}
