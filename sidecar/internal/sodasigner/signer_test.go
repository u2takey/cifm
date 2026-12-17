package sodasigner

import (
	"path/filepath"
	"sync"
	"testing"
)

func TestCappedBufferConcurrentAndBounded(t *testing.T) {
	buf := newCappedBuffer(64)
	var wg sync.WaitGroup
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 20; j++ {
				_, _ = buf.Write([]byte("abcdefgh"))
				_ = buf.String()
			}
		}()
	}
	wg.Wait()

	if got := len(buf.String()); got != 64 {
		t.Fatalf("expected capped length 64, got %d", got)
	}
}

func TestLoadOrCreateIdentityPersists(t *testing.T) {
	path := filepath.Join(t.TempDir(), "soda-identity.json")
	id1, err := loadOrCreateIdentity(path)
	if err != nil {
		t.Fatalf("loadOrCreateIdentity failed: %v", err)
	}
	if id1.DeviceID == "" || id1.IID == "" || id1.FP == "" {
		t.Fatalf("expected non-empty identity fields: %+v", id1)
	}

	id2, err := loadOrCreateIdentity(path)
	if err != nil {
		t.Fatalf("second loadOrCreateIdentity failed: %v", err)
	}
	if id1 != id2 {
		t.Fatalf("expected persisted identity %+v, got %+v", id1, id2)
	}
}
