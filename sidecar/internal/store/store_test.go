package store

import (
	"path/filepath"
	"testing"
)

func TestStoreSetGetClearAndPersist(t *testing.T) {
	path := filepath.Join(t.TempDir(), "cookies.json")
	st, err := New(path)
	if err != nil {
		t.Fatalf("New store failed: %v", err)
	}

	if err := st.SetCookie("NetEase", "  MUSIC_U=abc; __csrf=123  "); err != nil {
		t.Fatalf("SetCookie failed: %v", err)
	}
	if got := st.GetCookie("netease"); got != "MUSIC_U=abc; __csrf=123" {
		t.Fatalf("unexpected cookie: %q", got)
	}

	// Reload from disk to verify persistence.
	st2, err := New(path)
	if err != nil {
		t.Fatalf("reload store failed: %v", err)
	}
	if got := st2.GetCookie("NETEASE"); got != "MUSIC_U=abc; __csrf=123" {
		t.Fatalf("persisted cookie mismatch: %q", got)
	}

	// Clear cookie with empty string.
	if err := st2.SetCookie("netease", "   "); err != nil {
		t.Fatalf("clear cookie failed: %v", err)
	}
	if got := st2.GetCookie("netease"); got != "" {
		t.Fatalf("expected empty cookie after clear, got %q", got)
	}
}
