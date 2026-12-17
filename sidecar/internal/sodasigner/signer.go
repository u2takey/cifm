package sodasigner

import (
	"bufio"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

//go:embed worker.cjs
var workerJS string

// Identity represents the persisted Soda device fingerprint shared with bdms.node.
type Identity struct {
	DeviceID string `json:"device_id"`
	IID      string `json:"iid"`
	FP       string `json:"fp"`
}

// Config configures the persistent macOS bdms.node signer.
type Config struct {
	RuntimePath  string
	BDMSPath     string
	IdentityFile string
}

// Signer manages a long-lived Electron/Node worker process hosting bdms.node.
type Signer struct {
	cfg      Config
	identity Identity

	mu      sync.Mutex
	cmd     *exec.Cmd
	stdin   io.WriteCloser
	scanner *bufio.Scanner
	nextID  atomic.Int64
}

// New creates a Signer with auto-detected macOS Qishui paths when unset.
func New(cfg Config) (*Signer, error) {
	if cfg.BDMSPath == "" {
		cfg.BDMSPath = detectBDMSPath()
	}
	if cfg.RuntimePath == "" {
		cfg.RuntimePath = detectRuntimePath()
	}
	if cfg.IdentityFile == "" {
		cfg.IdentityFile = filepath.Join("data", "soda-identity.json")
	}

	id, err := loadOrCreateIdentity(cfg.IdentityFile)
	if err != nil {
		return nil, err
	}

	return &Signer{
		cfg:      cfg,
		identity: id,
	}, nil
}

// Available reports whether both runtime and bdms.node exist on this machine.
func (s *Signer) Available() bool {
	if s == nil || s.cfg.RuntimePath == "" || s.cfg.BDMSPath == "" {
		return false
	}
	if _, err := os.Stat(s.cfg.RuntimePath); err != nil {
		return false
	}
	if _, err := os.Stat(s.cfg.BDMSPath); err != nil {
		return false
	}
	return true
}

// Identity returns the stable device fingerprint.
func (s *Signer) Identity() Identity {
	return s.identity
}

// Paths returns resolved runtime and bdms.node paths for diagnostics.
func (s *Signer) Paths() (runtimePath, bdmsPath string) {
	return s.cfg.RuntimePath, s.cfg.BDMSPath
}

// Sign generates X-Helios and X-Medusa headers for the given request URL and headers.
func (s *Signer) Sign(ctx context.Context, reqURL string, headers map[string]string) (map[string]string, error) {
	if !s.Available() {
		return nil, errors.New("soda bdms signer unavailable: install 汽水音乐.app or set QISHUI_BDMS_PATH/QISHUI_NODE")
	}

	s.mu.Lock()
	defer s.mu.Unlock()

	if err := s.ensureWorkerLocked(); err != nil {
		return nil, err
	}

	reqID := s.nextID.Add(1)
	payload, err := json.Marshal(map[string]any{
		"id":      reqID,
		"url":     reqURL,
		"headers": headers,
	})
	if err != nil {
		return nil, err
	}

	type result struct {
		headers map[string]string
		err     error
	}
	ch := make(chan result, 1)

	// Capture local references before spawning goroutine so stopWorkerLocked on
	// ctx cancellation cannot race on s.stdin / s.scanner fields.
	stdin := s.stdin
	scanner := s.scanner

	go func() {
		if _, err := stdin.Write(append(payload, '\n')); err != nil {
			ch <- result{err: fmt.Errorf("write signer worker: %w", err)}
			return
		}
		if !scanner.Scan() {
			err := scanner.Err()
			if err == nil {
				err = io.EOF
			}
			ch <- result{err: fmt.Errorf("read signer worker: %w", err)}
			return
		}
		var resp struct {
			ID      int64             `json:"id"`
			OK      bool              `json:"ok"`
			Error   string            `json:"error"`
			Headers map[string]string `json:"headers"`
		}
		if err := json.Unmarshal(scanner.Bytes(), &resp); err != nil {
			ch <- result{err: fmt.Errorf("parse signer response: %w", err)}
			return
		}
		if resp.ID != reqID {
			ch <- result{err: fmt.Errorf("signer worker response id mismatch: got %d want %d", resp.ID, reqID)}
			return
		}
		if !resp.OK {
			ch <- result{err: fmt.Errorf("bdms sign failed: %s", resp.Error)}
			return
		}
		ch <- result{headers: resp.Headers}
	}()

	select {
	case <-ctx.Done():
		s.stopWorkerLocked()
		return nil, ctx.Err()
	case res := <-ch:
		if res.err != nil {
			// Reset worker on I/O errors so next call starts fresh.
			if strings.Contains(res.err.Error(), "worker") {
				s.stopWorkerLocked()
			}
			return nil, res.err
		}
		return res.headers, nil
	}
}

// Close shuts down the background worker process.
func (s *Signer) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopWorkerLocked()
}

func (s *Signer) ensureWorkerLocked() error {
	if s.cmd != nil && s.cmd.Process != nil && s.cmd.ProcessState == nil {
		return nil
	}
	s.stopWorkerLocked()

	cmd := exec.Command(s.cfg.RuntimePath, "-e", workerJS)
	cmd.Env = append(os.Environ(),
		"ELECTRON_RUN_AS_NODE=1",
		"QISHUI_BDMS_PATH="+s.cfg.BDMSPath,
		"QISHUI_DEVICE_ID="+s.identity.DeviceID,
	)

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	stderrBuf := newCappedBuffer(16 * 1024)
	cmd.Stderr = stderrBuf

	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start bdms worker: %w", err)
	}

	scanner := bufio.NewScanner(stdout)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024)

	readyCh := make(chan error, 1)
	go func() {
		if !scanner.Scan() {
			err := scanner.Err()
			if err == nil {
				err = io.EOF
			}
			readyCh <- fmt.Errorf("bdms worker exited during init (%w): %s", err, strings.TrimSpace(stderrBuf.String()))
			return
		}
		var ready struct {
			Ready bool `json:"ready"`
		}
		if err := json.Unmarshal(scanner.Bytes(), &ready); err != nil || !ready.Ready {
			readyCh <- fmt.Errorf("unexpected bdms init output: %s", scanner.Text())
			return
		}
		readyCh <- nil
	}()

	select {
	case err := <-readyCh:
		if err != nil {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
			return err
		}
	case <-time.After(15 * time.Second):
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return errors.New("bdms worker init timed out")
	}

	s.cmd = cmd
	s.stdin = stdin
	s.scanner = scanner
	return nil
}

func (s *Signer) stopWorkerLocked() {
	if s.stdin != nil {
		_ = s.stdin.Close()
		s.stdin = nil
	}
	if s.cmd != nil {
		if s.cmd.Process != nil {
			_ = s.cmd.Process.Kill()
		}
		_ = s.cmd.Wait()
		s.cmd = nil
	}
	s.scanner = nil
}

// RegisterInternalHandlers mounts /internal/soda/config and /internal/soda/sign
// so music-lib/soda can use this persistent worker via soda.WithSigner.
func (s *Signer) RegisterInternalHandlers(mux *http.ServeMux) {
	mux.HandleFunc("GET /internal/soda/config", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"device_id": s.identity.DeviceID,
			"identity":  s.identity,
		})
	})

	mux.HandleFunc("POST /internal/soda/sign", func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		var req struct {
			URL     string            `json:"url"`
			Method  string            `json:"method"`
			Body    string            `json:"body"`
			Headers map[string]string `json:"headers"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
		defer cancel()

		headers, err := s.Sign(ctx, req.URL, req.Headers)
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			w.WriteHeader(http.StatusInternalServerError)
			_ = json.NewEncoder(w).Encode(map[string]any{
				"ok":    false,
				"error": err.Error(),
			})
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok":        true,
			"device_id": s.identity.DeviceID,
			"headers":   headers,
		})
	})
}

func detectBDMSPath() string {
	if p := strings.TrimSpace(os.Getenv("QISHUI_BDMS_PATH")); p != "" {
		return p
	}
	home, _ := os.UserHomeDir()
	candidates := []string{
		"/Applications/汽水音乐.app/Contents/Resources/app.asar.unpacked/bdms.node",
		"/Applications/Soda Music.app/Contents/Resources/app.asar.unpacked/bdms.node",
		filepath.Join(home, "Applications/汽水音乐.app/Contents/Resources/app.asar.unpacked/bdms.node"),
		filepath.Join(home, "Applications/Soda Music.app/Contents/Resources/app.asar.unpacked/bdms.node"),
	}
	for _, c := range candidates {
		if info, err := os.Stat(c); err == nil && !info.IsDir() {
			return c
		}
	}
	return ""
}

func detectRuntimePath() string {
	if p := strings.TrimSpace(os.Getenv("QISHUI_NODE")); p != "" {
		return p
	}
	home, _ := os.UserHomeDir()
	// Prefer official Electron binary so ABI matches bdms.node exactly.
	candidates := []string{
		"/Applications/汽水音乐.app/Contents/MacOS/汽水音乐",
		"/Applications/Soda Music.app/Contents/MacOS/Soda Music",
		filepath.Join(home, "Applications/汽水音乐.app/Contents/MacOS/汽水音乐"),
		filepath.Join(home, "Applications/Soda Music.app/Contents/MacOS/Soda Music"),
	}
	for _, c := range candidates {
		if info, err := os.Stat(c); err == nil && !info.IsDir() {
			return c
		}
	}
	if p, err := exec.LookPath("node"); err == nil {
		return p
	}
	return ""
}

func loadOrCreateIdentity(path string) (Identity, error) {
	if raw, err := os.ReadFile(path); err == nil {
		var id Identity
		if json.Unmarshal(raw, &id) == nil && strings.TrimSpace(id.DeviceID) != "" {
			return id, nil
		}
	}
	seed := time.Now().UnixMilli()
	id := Identity{
		DeviceID: fmt.Sprintf("%d%03d", seed, rand.Intn(1000)),
		IID:      fmt.Sprintf("%d%03d", seed+1, rand.Intn(1000)),
	}
	id.FP = id.DeviceID

	if err := os.MkdirAll(filepath.Dir(path), 0o700); err == nil {
		if raw, err := json.MarshalIndent(id, "", "  "); err == nil {
			tmp := path + ".tmp"
			if os.WriteFile(tmp, append(raw, '\n'), 0o600) == nil {
				_ = os.Rename(tmp, path)
			}
		}
	}
	return id, nil
}

// cappedBuffer is a concurrency-safe, bounded buffer for worker stderr output.
type cappedBuffer struct {
	mu  sync.Mutex
	max int
	buf []byte
}

func newCappedBuffer(max int) *cappedBuffer {
	return &cappedBuffer{max: max}
}

func (b *cappedBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.buf) < b.max {
		remain := b.max - len(b.buf)
		if len(p) > remain {
			b.buf = append(b.buf, p[:remain]...)
		} else {
			b.buf = append(b.buf, p...)
		}
	}
	return len(p), nil
}

func (b *cappedBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return string(b.buf)
}
