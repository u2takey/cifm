package provider

import (
	"encoding/base64"
	"encoding/json"
	"testing"
	"time"

	"github.com/guohuiyuan/music-lib/model"
)

func TestParseSodaVideoModelQualitySelection(t *testing.T) {
	stdURL := base64.StdEncoding.EncodeToString([]byte("https://cdn.example.com/std.m4a"))
	hqURL := "https://cdn.example.com/hq.flac"
	vm := map[string]any{
		"video_duration": 215.5,
		"video_list": map[string]any{
			"video_1": map[string]any{
				"main_url": stdURL,
				"spade_a":  "auth_std",
				"vtype":    "m4a",
				"quality":  "standard",
				"bitrate":  128000,
			},
			"video_2": map[string]any{
				"main_url": hqURL,
				"spade_a":  "auth_hq",
				"vtype":    "flac",
				"quality":  "lossless",
				"bitrate":  960000,
			},
		},
	}
	rawInner, _ := json.Marshal(vm)
	wrapped, _ := json.Marshal(string(rawInner))

	hq := parseSodaVideoModel(wrapped, "lossless")
	if hq == nil || hq.URL != hqURL || hq.Bitrate != 960000 {
		t.Fatalf("expected lossless stream, got %+v", hq)
	}

	std := parseSodaVideoModel(wrapped, "standard")
	if std == nil || std.URL != "https://cdn.example.com/std.m4a" || std.Bitrate != 128000 {
		t.Fatalf("expected standard stream, got %+v", std)
	}
}

func TestSodaAudioCacheEviction(t *testing.T) {
	p := NewSodaProvider(nil, nil, "")
	now := time.Now()
	p.audioMu.Lock()
	p.audioCache["expired"] = &decryptedAudioEntry{
		expiresAt: now.Add(-time.Minute),
		lastUsed:  now,
	}
	p.audioCache["k1"] = &decryptedAudioEntry{
		expiresAt: now.Add(time.Hour),
		lastUsed:  now.Add(-3 * time.Minute),
	}
	p.audioCache["k2"] = &decryptedAudioEntry{
		expiresAt: now.Add(time.Hour),
		lastUsed:  now.Add(-2 * time.Minute),
	}
	p.audioCache["k3"] = &decryptedAudioEntry{
		expiresAt: now.Add(time.Hour),
		lastUsed:  now.Add(-1 * time.Minute),
	}
	p.evictAudioCacheLocked(2)
	p.audioMu.Unlock()

	if _, ok := p.audioCache["expired"]; ok {
		t.Fatal("expected expired entry to be evicted")
	}
	if _, ok := p.audioCache["k1"]; ok {
		t.Fatal("expected oldest LRU entry k1 to be evicted")
	}
	if len(p.audioCache) != 2 {
		t.Fatalf("expected 2 entries remaining, got %d", len(p.audioCache))
	}
}

func TestExtractCookieAndQQUIN(t *testing.T) {
	ck := "foo=bar; o_cookie=o00123456; __csrf=xyz999"
	if got := extractCookieValue(ck, "__csrf"); got != "xyz999" {
		t.Fatalf("unexpected csrf: %q", got)
	}
	if got := extractQQUIN(ck); got != "123456" {
		t.Fatalf("unexpected qq uin: %q", got)
	}
}

func TestDetectAudioContentType(t *testing.T) {
	m4aHeader := []byte{0x00, 0x00, 0x00, 0x1c, 'f', 't', 'y', 'p', 'M', '4', 'A', ' '}
	if got := detectAudioContentType("m4a", m4aHeader); got != "audio/mp4" {
		t.Fatalf("expected audio/mp4 for m4a ftyp, got %q", got)
	}
	flacHeader := []byte{'f', 'L', 'a', 'C', 0, 0, 0, 0}
	if got := detectAudioContentType("m4a", flacHeader); got != "audio/flac" {
		t.Fatalf("expected audio/flac for fLaC magic, got %q", got)
	}
	if got := detectAudioContentType(".mp3", nil); got != "audio/mpeg" {
		t.Fatalf("expected audio/mpeg for mp3 ext, got %q", got)
	}
}

func TestPickFavoritePlaylist(t *testing.T) {
	pls := []model.Playlist{
		{ID: "1", Name: "跑步歌单"},
		{ID: "2", Name: "Leo喜欢的音乐"},
		{ID: "3", Name: "工作 BGM"},
	}
	picked := pickFavoritePlaylist(pls)
	if picked == nil || picked.ID != "2" {
		t.Fatalf("expected playlist 2, got %+v", picked)
	}
}
