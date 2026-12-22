package provider

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/guohuiyuan/music-lib/model"
	"github.com/guohuiyuan/music-lib/soda"

	"github.com/u2takey/cifm/sidecar/internal/sodasigner"
	"github.com/u2takey/cifm/sidecar/internal/store"
)

const (
	sodaAPIBase          = "https://api.qishui.com"
	sodaPCUserAgent      = "LunaPC/3.3.0(30030000)"
	sodaFeedSongTabPath  = "/luna/pc/feed/song-tab"
	sodaCollectMediaPath = "/luna/pc/me/collection/media"
	sodaUncollectPath    = "/luna/pc/me/collection/media/delete"
	sodaDislikePath      = "/luna/dislike"
	sodaRecentlyPlayed   = "/luna/pc/me/recently-played-media"
)

type decryptedAudioEntry struct {
	data      []byte
	ext       string
	modTime   time.Time
	expiresAt time.Time
	lastUsed  time.Time
}

type inflightAudio struct {
	done  chan struct{}
	entry *decryptedAudioEntry
	err   error
}

type SodaProvider struct {
	store     *store.Store
	signer    *sodasigner.Signer
	signerURL string
	client    *http.Client

	audioMu       sync.Mutex
	audioCache    map[string]*decryptedAudioEntry
	audioInflight map[string]*inflightAudio
}

func NewSodaProvider(st *store.Store, signer *sodasigner.Signer, internalSignerURL string) *SodaProvider {
	return &SodaProvider{
		store:         st,
		signer:        signer,
		signerURL:     internalSignerURL,
		client:        &http.Client{Timeout: 30 * time.Second},
		audioCache:    make(map[string]*decryptedAudioEntry),
		audioInflight: make(map[string]*inflightAudio),
	}
}

func (p *SodaProvider) Source() Source { return SourceSoda }

func (p *SodaProvider) cookie() string { return p.store.GetCookie(string(SourceSoda)) }

func (p *SodaProvider) newClient() *soda.Soda {
	ck := p.cookie()
	if p.signer != nil && p.signer.Available() && p.signerURL != "" {
		return soda.NewWithOptions(ck, soda.WithSigner(p.signerURL, ""))
	}
	return soda.New(ck)
}

func (p *SodaProvider) Status(ctx context.Context) ProviderStatus {
	ck := p.cookie()
	signerReady := p.signer != nil && p.signer.Available()
	st := ProviderStatus{
		Source:         SourceSoda,
		LoggedIn:       ck != "",
		QRLoginSupport: false,
		SignerReady:    signerReady,
	}
	if ck == "" {
		if signerReady {
			st.Detail = "未登录；本机 bdms.node 签名器就绪"
		} else {
			st.Detail = "未登录；未检测到本机 汽水音乐.app bdms.node"
		}
		return st
	}

	meNickname, meVIP, meErr := p.fetchMeVIP(ctx)
	vip := meVIP
	if meErr != nil {
		var probeErr error
		vip, probeErr = p.newClient().IsVipAccount()
		if probeErr != nil {
			st.Detail = "Cookie 状态校验失败: " + probeErr.Error()
			return st
		}
	}
	st.IsVIP = vip
	if meNickname != "" {
		if vip {
			st.Detail = meNickname + " (VIP)"
		} else {
			st.Detail = meNickname + " (非 VIP)"
		}
	} else if vip {
		st.Detail = "已登录 (VIP)"
	} else {
		st.Detail = "已登录 (非 VIP)"
	}
	if signerReady {
		st.Detail += " · 签名器就绪"
	}
	return st
}

// fetchMeVIP queries /luna/pc/me directly to read the account's nickname and VIP status.
func (p *SodaProvider) fetchMeVIP(ctx context.Context) (nickname string, isVIP bool, err error) {
	raw, err := p.pcGetJSON(ctx, "/luna/pc/me")
	if err != nil {
		return "", false, err
	}
	var resp struct {
		StatusCode int `json:"status_code"`
		StatusInfo struct {
			StatusMsg string `json:"status_msg"`
		} `json:"status_info"`
		MyInfo map[string]any `json:"my_info"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return "", false, err
	}
	if resp.StatusCode != 0 {
		return "", false, fmt.Errorf("status_code=%d msg=%s", resp.StatusCode, resp.StatusInfo.StatusMsg)
	}
	if resp.MyInfo != nil {
		if s, ok := resp.MyInfo["nickname"].(string); ok && strings.TrimSpace(s) != "" {
			nickname = strings.TrimSpace(s)
		}
		// Inspect common Qishui VIP fields in my_info
		if v, ok := resp.MyInfo["is_vip"].(bool); ok && v {
			isVIP = true
		}
		if v, ok := resp.MyInfo["vip_status"].(float64); ok && v > 0 {
			isVIP = true
		}
		if v, ok := resp.MyInfo["vip_expire_time"].(float64); ok && int64(v) > time.Now().Unix() {
			isVIP = true
		}
		if sub, ok := resp.MyInfo["subscription_info"].(map[string]any); ok {
			if v, ok := sub["is_vip"].(bool); ok && v {
				isVIP = true
			}
			if v, ok := sub["vip_status"].(float64); ok && v > 0 {
				isVIP = true
			}
			if v, ok := sub["expire_time"].(float64); ok && int64(v) > time.Now().Unix() {
				isVIP = true
			}
		}
		if vipInfo, ok := resp.MyInfo["vip_info"].(map[string]any); ok {
			if v, ok := vipInfo["is_vip"].(bool); ok && v {
				isVIP = true
			}
			if v, ok := vipInfo["vip_status"].(float64); ok && v > 0 {
				isVIP = true
			}
			if v, ok := vipInfo["expire_time"].(float64); ok && int64(v) > time.Now().Unix() {
				isVIP = true
			}
		}
	}
	return nickname, isVIP, nil
}

func (p *SodaProvider) CreateQRLogin(_ context.Context, _ string) (*QRSession, error) {
	return nil, errors.New("汽水音乐暂不支持扫码登录，请通过 POST /api/v1/providers/soda/cookie 导入 Cookie")
}

func (p *SodaProvider) CheckQRLogin(_ context.Context, _, _ string) (*QRResult, error) {
	return nil, errors.New("汽水音乐暂不支持扫码登录")
}

func (p *SodaProvider) FetchFeed(ctx context.Context, mode string, limit int) ([]Track, error) {
	if limit <= 0 {
		limit = 15
	}
	m := strings.ToLower(strings.TrimSpace(mode))
	if m == "favorites" {
		tracks, err := p.FetchFavorites(ctx)
		if err != nil {
			return nil, err
		}
		return shuffleTracks(tracks, limit), nil
	}
	// Primary: signed POST /luna/pc/feed/song-tab personalized single-track feed when logged in.
	if p.cookie() != "" && m != "discovery" && m != "daily" {
		if tracks, err := p.fetchSongTabFeed(ctx, limit); err == nil && len(tracks) > 0 {
			return tracks, nil
		}
	}
	// Fallback / daily: Soda discovery daily recommend playlists (sub_channel_id=0).
	return p.fetchDiscoveryFallback(limit)
}

func (p *SodaProvider) FetchFavorites(_ context.Context) ([]Track, error) {
	if p.cookie() == "" {
		return nil, errors.New("soda 未登录")
	}
	client := p.newClient()
	pls, err := client.GetUserPlaylists(1, 20)
	if err != nil {
		return nil, err
	}
	pl := pickFavoritePlaylist(pls)
	if pl == nil {
		return nil, errors.New("soda 未找到我喜欢的音乐歌单")
	}
	songs, err := client.GetPlaylistSongs(pl.ID)
	if err != nil {
		return nil, err
	}
	return convertFavoriteSongs(SourceSoda, songs, pl.Name), nil
}

func (p *SodaProvider) GetLyrics(_ context.Context, trackID string) (string, error) {
	return p.newClient().GetLyrics(&model.Song{
		Source: string(SourceSoda),
		ID:     trackID,
		Extra:  map[string]string{"track_id": trackID},
	})
}

func (p *SodaProvider) fetchSongTabFeed(ctx context.Context, limit int) ([]Track, error) {
	payload := map[string]any{
		"is_first_request":     false,
		"is_did_first_request": false,
		"played_media":         []any{},
		"feed_counts": map[string]any{
			"mix_session_count": 1,
		},
	}
	raw, err := p.pcPostJSON(ctx, sodaFeedSongTabPath, payload)
	if err != nil {
		return nil, err
	}

	var resp struct {
		StatusCode int `json:"status_code"`
		StatusInfo struct {
			StatusMsg string `json:"status_msg"`
		} `json:"status_info"`
		Items []struct {
			Type   string `json:"type"`
			Entity struct {
				TrackWrapper *struct {
					Track         sodaFeedTrack      `json:"track"`
					SongMakerTeam *sodaSongMakerTeam `json:"song_maker_team"`
					Stats         *sodaTrackStats    `json:"stats"`
				} `json:"track_wrapper"`
				Track *sodaFeedTrack `json:"track"`
			} `json:"entity"`
		} `json:"items"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, fmt.Errorf("soda feed/song-tab parse error: %w", err)
	}
	if resp.StatusCode != 0 {
		return nil, fmt.Errorf("soda feed/song-tab error: code=%d msg=%s", resp.StatusCode, resp.StatusInfo.StatusMsg)
	}

	seen := make(map[string]struct{})
	tracks := make([]Track, 0, limit)
	for _, item := range resp.Items {
		if item.Type != "" && item.Type != "track" {
			continue
		}
		var tr *sodaFeedTrack
		var wrapperSMT *sodaSongMakerTeam
		var wrapperStats *sodaTrackStats
		if item.Entity.TrackWrapper != nil && item.Entity.TrackWrapper.Track.ID != "" {
			tr = &item.Entity.TrackWrapper.Track
			wrapperSMT = item.Entity.TrackWrapper.SongMakerTeam
			wrapperStats = item.Entity.TrackWrapper.Stats
		} else if item.Entity.Track != nil && item.Entity.Track.ID != "" {
			tr = item.Entity.Track
		}
		if tr == nil {
			continue
		}
		if _, ok := seen[tr.ID]; ok {
			continue
		}
		seen[tr.ID] = struct{}{}

		names := make([]string, 0, len(tr.Artists))
		artistID := ""
		for idx, a := range tr.Artists {
			if idx == 0 && a.ID != "" {
				artistID = a.ID
			}
			if a.Name != "" {
				names = append(names, a.Name)
			}
		}
		cover := tr.Album.URLCover.firstURL()
		extra := map[string]string{
			"feed_mode":           "song_tab",
			"track_id":            tr.ID,
			"has_song_maker_team": "1",
		}
		if tr.Album.ReleaseDate > 0 {
			extra["release_date"] = fmt.Sprintf("%d", tr.Album.ReleaseDate)
		}
		smt := tr.SongMakerTeam
		if smt == nil {
			smt = wrapperSMT
		}
		if smt != nil {
			if cs := joinSodaMakerNames(smt.Composers); cs != "" {
				extra["composers"] = cs
			}
			if ls := joinSodaMakerNames(smt.Lyricists); ls != "" {
				extra["lyricists"] = ls
			}
		}
		st := tr.Stats
		if st == nil {
			st = wrapperStats
		}
		if st != nil {
			extra["count_collected"] = fmt.Sprintf("%d", st.CountCollected)
			extra["count_comment"] = fmt.Sprintf("%d", st.CountComment)
		}
		trimmedAudition := strings.TrimSpace(string(tr.AuditionInfo))
		if trimmedAudition != "" && trimmedAudition != "null" {
			extra["has_audition_info"] = "1"
		} else {
			extra["has_audition_info"] = "0"
		}
		if tr.SimID > 0 {
			extra["sim_id"] = fmt.Sprintf("%d", tr.SimID)
		}

		tracks = append(tracks, Track{
			Source:      SourceSoda,
			ID:          tr.ID,
			Name:        tr.Name,
			Artist:      strings.Join(names, ", "),
			ArtistID:    artistID,
			Album:       tr.Album.Name,
			DurationSec: tr.Duration / 1000,
			CoverURL:    cover,
			Link:        fmt.Sprintf("https://www.qishui.com/track/%s", tr.ID),
			IsVIP:       tr.LabelInfo.OnlyVipPlayable || tr.LabelInfo.OnlyVipDownloadable,
			Extra:       extra,
		})
		if len(tracks) >= limit {
			break
		}
	}
	if len(tracks) == 0 {
		return nil, errors.New("soda feed/song-tab returned no tracks")
	}
	return tracks, nil
}

type sodaMakerPerson struct {
	Name string `json:"name"`
}

type sodaSongMakerTeam struct {
	Composers []sodaMakerPerson `json:"composers"`
	Lyricists []sodaMakerPerson `json:"lyricists"`
}

type sodaTrackStats struct {
	CountCollected int `json:"count_collected"`
	CountComment   int `json:"count_comment"`
	CountShared    int `json:"count_shared"`
}

func joinSodaMakerNames(people []sodaMakerPerson) string {
	out := make([]string, 0, len(people))
	for _, p := range people {
		if n := strings.TrimSpace(p.Name); n != "" {
			out = append(out, n)
		}
	}
	return strings.Join(out, "|")
}

type sodaFeedTrack struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Duration int    `json:"duration"`
	Artists  []struct {
		ID   string `json:"id"`
		Name string `json:"name"`
	} `json:"artists"`
	Album struct {
		Name        string        `json:"name"`
		ReleaseDate int64         `json:"release_date"`
		URLCover    sodaImageInfo `json:"url_cover"`
	} `json:"album"`
	LabelInfo struct {
		OnlyVipPlayable     bool `json:"only_vip_playable"`
		OnlyVipDownloadable bool `json:"only_vip_downloadable"`
	} `json:"label_info"`
	SongMakerTeam *sodaSongMakerTeam `json:"song_maker_team"`
	Stats         *sodaTrackStats    `json:"stats"`
	AuditionInfo  json.RawMessage    `json:"audition_info"`
	SimID         int64              `json:"sim_id"`
}

type sodaImageInfo struct {
	URI  string   `json:"uri"`
	URLs []string `json:"urls"`
}

func (img sodaImageInfo) firstURL() string {
	for _, u := range img.URLs {
		u = strings.TrimSpace(u)
		if u == "" {
			continue
		}
		if img.URI != "" && strings.HasSuffix(u, "/") {
			return u + img.URI + "~c5_300x300.jpeg"
		}
		return u
	}
	return ""
}

func (p *SodaProvider) fetchDiscoveryFallback(limit int) ([]Track, error) {
	client := p.newClient()
	pls, err := client.GetCategoryPlaylists("0", 1, 3)
	if err != nil {
		return nil, err
	}
	seen := make(map[string]struct{})
	tracks := make([]Track, 0, limit)
	for _, pl := range pls {
		if len(tracks) >= limit {
			break
		}
		songs, err := client.GetPlaylistSongs(pl.ID)
		if err != nil {
			continue
		}
		for _, s := range songs {
			if _, ok := seen[s.ID]; ok {
				continue
			}
			seen[s.ID] = struct{}{}
			tracks = append(tracks, Track{
				Source:      SourceSoda,
				ID:          s.ID,
				Name:        s.Name,
				Artist:      s.Artist,
				Album:       s.Album,
				DurationSec: s.Duration,
				CoverURL:    s.Cover,
				Link:        s.Link,
				IsVIP:       s.IsVIP,
				Extra: map[string]string{
					"feed_mode":   "discovery_daily",
					"playlist_id": pl.ID,
				},
			})
			if len(tracks) >= limit {
				break
			}
		}
	}
	if len(tracks) == 0 {
		return nil, errors.New("soda feed returned no tracks")
	}
	return tracks, nil
}

func (p *SodaProvider) GetStream(ctx context.Context, trackID string, quality string) (*StreamInfo, error) {
	info, err := p.resolveBestStream(ctx, trackID, quality)
	if err != nil {
		return nil, err
	}

	needsDecrypt := strings.TrimSpace(info.PlayAuth) != ""
	out := &StreamInfo{
		Source:       SourceSoda,
		TrackID:      trackID,
		URL:          info.URL,
		Format:       info.Format,
		Quality:      info.Quality,
		Bitrate:      info.Bitrate,
		DurationSec:  info.Duration,
		IsPreview:    info.Duration > 0 && info.Duration <= 65,
		NeedsDecrypt: needsDecrypt,
	}
	if needsDecrypt {
		out.ProxyAudioPath = "/api/v1/providers/soda/audio/" + url.PathEscape(trackID)
		if strings.TrimSpace(quality) != "" {
			out.ProxyAudioPath += "?quality=" + url.QueryEscape(quality)
		}
	}
	return out, nil
}

// ServeDecryptedAudio fetches, decrypts (when needed), and streams a Soda track with Range support.
// Decrypted audio is cached in memory (LRU + TTL) with singleflight coalescing so AVPlayer's
// multiple HTTP Range requests never re-download or re-decrypt the same track.
func (p *SodaProvider) ServeDecryptedAudio(ctx context.Context, trackID string, quality string, w http.ResponseWriter, r *http.Request) error {
	entry, err := p.loadDecryptedAudio(ctx, trackID, quality)
	if err != nil {
		return err
	}
	// Explicitly set Content-Type before http.ServeContent. On macOS, mime.TypeByExtension(".m4a")
	// returns "audio/mp4a-latm", which causes AVPlayer to reject ISO MP4/M4A containers (-11828).
	w.Header().Set("Content-Type", detectAudioContentType(entry.ext, entry.data))
	http.ServeContent(w, r, trackID+"."+entry.ext, entry.modTime, bytes.NewReader(entry.data))
	return nil
}

func detectAudioContentType(ext string, data []byte) string {
	// Sniff actual container magic bytes first so mismatched metadata cannot break AVPlayer.
	if len(data) >= 8 && string(data[4:8]) == "ftyp" {
		return "audio/mp4"
	}
	if len(data) >= 4 && string(data[:4]) == "fLaC" {
		return "audio/flac"
	}
	if len(data) >= 3 && string(data[:3]) == "ID3" {
		return "audio/mpeg"
	}
	if len(data) >= 4 && string(data[:4]) == "OggS" {
		return "audio/ogg"
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WAVE" {
		return "audio/wav"
	}

	switch strings.ToLower(strings.TrimPrefix(strings.TrimSpace(ext), ".")) {
	case "m4a", "mp4":
		return "audio/mp4"
	case "flac":
		return "audio/flac"
	case "mp3":
		return "audio/mpeg"
	case "aac":
		return "audio/aac"
	case "wav":
		return "audio/wav"
	case "ogg":
		return "audio/ogg"
	default:
		return "audio/mp4"
	}
}

func (p *SodaProvider) loadDecryptedAudio(ctx context.Context, trackID string, quality string) (*decryptedAudioEntry, error) {
	cacheKey := trackID + "|" + strings.ToLower(strings.TrimSpace(quality))
	now := time.Now()

	p.audioMu.Lock()
	if cached, ok := p.audioCache[cacheKey]; ok && now.Before(cached.expiresAt) {
		cached.lastUsed = now
		p.audioMu.Unlock()
		return cached, nil
	}
	if call, ok := p.audioInflight[cacheKey]; ok {
		p.audioMu.Unlock()
		select {
		case <-call.done:
			return call.entry, call.err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	call := &inflightAudio{done: make(chan struct{})}
	p.audioInflight[cacheKey] = call
	p.audioMu.Unlock()

	// Use an independent bounded context for the shared fetch so one canceled Range probe
	// does not abort other concurrent Range requests for the same track.
	fetchCtx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()

	entry, err := p.fetchAndDecryptAudio(fetchCtx, trackID, quality)

	p.audioMu.Lock()
	call.entry = entry
	call.err = err
	close(call.done)
	delete(p.audioInflight, cacheKey)
	if err == nil && entry != nil {
		p.audioCache[cacheKey] = entry
		p.evictAudioCacheLocked(4)
	}
	p.audioMu.Unlock()

	return entry, err
}

func (p *SodaProvider) evictAudioCacheLocked(maxEntries int) {
	now := time.Now()
	for k, v := range p.audioCache {
		if now.After(v.expiresAt) {
			delete(p.audioCache, k)
		}
	}
	for len(p.audioCache) > maxEntries {
		var oldestKey string
		var oldestTime time.Time
		for k, v := range p.audioCache {
			if oldestKey == "" || v.lastUsed.Before(oldestTime) {
				oldestKey = k
				oldestTime = v.lastUsed
			}
		}
		if oldestKey == "" {
			break
		}
		delete(p.audioCache, oldestKey)
	}
}

func (p *SodaProvider) fetchAndDecryptAudio(ctx context.Context, trackID string, quality string) (*decryptedAudioEntry, error) {
	info, err := p.resolveBestStream(ctx, trackID, quality)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(info.URL) == "" {
		return nil, errors.New("soda stream url is empty")
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, info.URL, nil)
	if err != nil {
		return nil, err
	}
	resp, err := p.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("fetch soda audio status %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 128<<20))
	if err != nil {
		return nil, err
	}

	audioBytes := raw
	if strings.TrimSpace(info.PlayAuth) != "" {
		decrypted, err := soda.DecryptAudio(raw, info.PlayAuth)
		if err != nil {
			return nil, fmt.Errorf("decrypt soda audio: %w", err)
		}
		audioBytes = decrypted
	}

	ext := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(info.Format), "."))
	if ext == "" {
		ext = "m4a"
	}
	now := time.Now()
	return &decryptedAudioEntry{
		data:      audioBytes,
		ext:       ext,
		modTime:   now,
		expiresAt: now.Add(10 * time.Minute),
		lastUsed:  now,
	}, nil
}

func (p *SodaProvider) resolveBestStream(ctx context.Context, trackID string, quality string) (*soda.DownloadInfo, error) {
	// 1. Primary for logged-in macOS VIP accounts: direct signed /luna/pc/track_v2
	if p.cookie() != "" && p.signer != nil && p.signer.Available() {
		if directInfo, err := p.fetchPCTrackV2Direct(ctx, trackID, quality); err == nil && directInfo != nil && directInfo.URL != "" && directInfo.Duration > 65 {
			return directInfo, nil
		}
	}

	// 2. Fallback to music-lib/soda
	song := &model.Song{
		Source: string(SourceSoda),
		ID:     trackID,
		Extra:  map[string]string{"track_id": trackID},
	}
	client := p.newClient()
	if strings.TrimSpace(quality) != "" {
		if info, err := client.GetDownloadInfoWithQuality(song, quality); err == nil && info != nil && info.URL != "" {
			return info, nil
		}
	}
	return client.GetDownloadInfo(song)
}

func (p *SodaProvider) fetchPCTrackV2Direct(ctx context.Context, trackID string, quality string) (*soda.DownloadInfo, error) {
	payload := map[string]any{
		"track_id":   trackID,
		"media_type": "track",
		"queue_type": "favorite_track_playlist",
		"scene_name": "library",
	}
	raw, err := p.pcPostJSON(ctx, "/luna/pc/track_v2", payload)
	if err != nil {
		return nil, err
	}

	var resp struct {
		StatusCode  int `json:"status_code"`
		TrackPlayer struct {
			URLPlayerInfo string          `json:"url_player_info"`
			VideoModel    json.RawMessage `json:"video_model"`
		} `json:"track_player"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, err
	}
	if resp.StatusCode != 0 {
		return nil, fmt.Errorf("track_v2 status_code=%d", resp.StatusCode)
	}

	if info := parseSodaVideoModel(resp.TrackPlayer.VideoModel, quality); info != nil && info.URL != "" {
		return info, nil
	}

	if strings.TrimSpace(resp.TrackPlayer.URLPlayerInfo) != "" {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, resp.TrackPlayer.URLPlayerInfo, nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("User-Agent", sodaPCUserAgent)
		req.Header.Set("Cookie", p.cookie())
		httpResp, err := p.client.Do(req)
		if err != nil {
			return nil, err
		}
		defer httpResp.Body.Close()
		piBody, err := io.ReadAll(io.LimitReader(httpResp.Body, 4<<20))
		if err != nil {
			return nil, err
		}
		var piResp struct {
			Result struct {
				Data struct {
					PlayInfoList []struct {
						MainPlayURL string  `json:"MainPlayUrl"`
						PlayAuth    string  `json:"PlayAuth"`
						Format      string  `json:"Format"`
						Quality     string  `json:"Quality"`
						Bitrate     int     `json:"Bitrate"`
						Duration    float64 `json:"Duration"`
						Size        int64   `json:"Size"`
					} `json:"PlayInfoList"`
				} `json:"Data"`
			} `json:"Result"`
		}
		if err := json.Unmarshal(piBody, &piResp); err == nil {
			var best *soda.DownloadInfo
			wantLossless := strings.EqualFold(quality, "lossless") || strings.EqualFold(quality, "flac")
			wantStandard := strings.EqualFold(quality, "standard")
			for _, item := range piResp.Result.Data.PlayInfoList {
				if strings.TrimSpace(item.MainPlayURL) == "" {
					continue
				}
				cand := &soda.DownloadInfo{
					URL:      item.MainPlayURL,
					PlayAuth: item.PlayAuth,
					Format:   item.Format,
					Quality:  item.Quality,
					Bitrate:  item.Bitrate,
					Duration: item.Duration,
					Size:     item.Size,
				}
				if best == nil {
					best = cand
					continue
				}
				if wantStandard {
					if cand.Bitrate > 0 && cand.Bitrate <= 192000 && (best.Bitrate > 192000 || cand.Bitrate > best.Bitrate) {
						best = cand
					}
				} else if wantLossless {
					if cand.Bitrate > best.Bitrate {
						best = cand
					}
				} else {
					// highest non-huge or highest overall
					if cand.Bitrate > best.Bitrate {
						best = cand
					}
				}
			}
			if best != nil {
				return best, nil
			}
		}
	}
	return nil, errors.New("track_v2 missing playable stream")
}

func parseSodaVideoModel(raw json.RawMessage, quality string) *soda.DownloadInfo {
	if len(raw) == 0 {
		return nil
	}
	// video_model can be a JSON string or JSON object
	var inner []byte
	var asStr string
	if err := json.Unmarshal(raw, &asStr); err == nil && strings.TrimSpace(asStr) != "" {
		inner = []byte(asStr)
	} else {
		inner = raw
	}
	var vm struct {
		VideoDuration float64 `json:"video_duration"`
		VideoList     map[string]struct {
			MainURL string `json:"main_url"`
			SpadeA  string `json:"spade_a"`
			Format  string `json:"vtype"`
			Quality string `json:"quality"`
			Bitrate int    `json:"bitrate"`
			Size    int64  `json:"size"`
		} `json:"video_list"`
	}
	if err := json.Unmarshal(inner, &vm); err != nil {
		return nil
	}
	var best *soda.DownloadInfo
	wantStandard := strings.EqualFold(quality, "standard")
	for _, entry := range vm.VideoList {
		u := strings.TrimSpace(entry.MainURL)
		if u == "" {
			continue
		}
		if !strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://") {
			if decoded, err := base64.StdEncoding.DecodeString(u); err == nil {
				u = string(decoded)
			}
		}
		if !strings.HasPrefix(u, "http") {
			continue
		}
		cand := &soda.DownloadInfo{
			URL:      u,
			PlayAuth: entry.SpadeA,
			Format:   entry.Format,
			Quality:  entry.Quality,
			Bitrate:  entry.Bitrate,
			Duration: vm.VideoDuration,
			Size:     entry.Size,
		}
		if best == nil {
			best = cand
			continue
		}
		if wantStandard {
			if cand.Bitrate > 0 && cand.Bitrate <= 192000 && (best.Bitrate > 192000 || cand.Bitrate > best.Bitrate) {
				best = cand
			}
		} else if cand.Bitrate > best.Bitrate {
			best = cand
		}
	}
	return best
}

func (p *SodaProvider) SendFeedback(ctx context.Context, trackID string, action FeedbackAction) error {
	if p.cookie() == "" {
		return errors.New("soda 未登录，请先导入 Cookie")
	}
	var (
		path    string
		payload map[string]any
	)
	switch action {
	case ActionLike:
		path = sodaCollectMediaPath
		payload = map[string]any{
			"scene": "",
			"media": []map[string]string{
				{"type": "track", "id": trackID},
			},
		}
	case ActionUnlike:
		path = sodaUncollectPath
		payload = map[string]any{
			"media": []map[string]string{
				{"type": "track", "id": trackID},
			},
		}
	case ActionDislike:
		path = sodaDislikePath
		payload = map[string]any{
			"item_id":           trackID,
			"author_ids":        []string{},
			"dislike_item_type": 1,
			"action_type":       0,
		}
	default:
		return fmt.Errorf("unsupported feedback action: %s", action)
	}

	raw, err := p.pcPostJSON(ctx, path, payload)
	if err != nil {
		return err
	}
	var resp struct {
		StatusCode int `json:"status_code"`
		StatusInfo struct {
			StatusMsg string `json:"status_msg"`
		} `json:"status_info"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return fmt.Errorf("soda feedback parse error: %w", err)
	}
	if resp.StatusCode != 0 {
		return fmt.Errorf("soda feedback error: code=%d msg=%s", resp.StatusCode, resp.StatusInfo.StatusMsg)
	}
	return nil
}

func (p *SodaProvider) ReportPlay(ctx context.Context, trackID string, _ int) error {
	if p.cookie() == "" {
		return errors.New("soda 未登录，无法上报播放记录")
	}
	payload := map[string]any{
		"media": []map[string]string{
			{"id": trackID, "type": "track"},
		},
	}
	raw, err := p.pcPostJSON(ctx, sodaRecentlyPlayed, payload)
	if err != nil {
		return err
	}
	var resp struct {
		StatusCode int `json:"status_code"`
		StatusInfo struct {
			StatusMsg string `json:"status_msg"`
		} `json:"status_info"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return fmt.Errorf("soda scrobble parse error: %w", err)
	}
	if resp.StatusCode != 0 {
		return fmt.Errorf("soda scrobble error: code=%d msg=%s", resp.StatusCode, resp.StatusInfo.StatusMsg)
	}
	return nil
}

func (p *SodaProvider) Search(_ context.Context, keyword string, limit int) ([]Track, error) {
	songs, err := p.newClient().Search(keyword)
	if err != nil {
		return nil, err
	}
	return convertSongs(SourceSoda, songs, limit), nil
}

// pcGetJSON sends a signed GET request to api.qishui.com using the persistent bdms.node signer.
func (p *SodaProvider) pcGetJSON(ctx context.Context, path string) ([]byte, error) {
	ck := p.cookie()
	if ck == "" {
		return nil, errors.New("soda cookie is empty")
	}

	var id sodasigner.Identity
	if p.signer != nil {
		id = p.signer.Identity()
	}
	params := sodaPCAppParams(id)
	reqURL := sodaAPIBase + path + "?" + params.Encode()

	headers := map[string]string{
		"User-Agent": sodaPCUserAgent,
		"Cookie":     ck,
	}
	if p.signer != nil && p.signer.Available() {
		sigHeaders, err := p.signer.Sign(ctx, reqURL, headers)
		if err != nil {
			return nil, fmt.Errorf("soda sign %s failed: %w", path, err)
		}
		for k, v := range sigHeaders {
			headers[k] = v
		}
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err != nil {
		return nil, err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}

	resp, err := p.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("soda %s http status %d: %s", path, resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	if len(bytes.TrimSpace(raw)) == 0 {
		return nil, fmt.Errorf("soda %s returned empty body", path)
	}
	return raw, nil
}

// pcPostJSON sends a signed POST JSON request to api.qishui.com using the persistent bdms.node signer.
func (p *SodaProvider) pcPostJSON(ctx context.Context, path string, payload map[string]any) ([]byte, error) {
	ck := p.cookie()
	if ck == "" {
		return nil, errors.New("soda cookie is empty")
	}

	var id sodasigner.Identity
	if p.signer != nil {
		id = p.signer.Identity()
	}
	params := sodaPCAppParams(id)
	reqURL := sodaAPIBase + path + "?" + params.Encode()

	bodyBytes, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}

	sum := md5.Sum(bodyBytes)
	headers := map[string]string{
		"Content-Type":             "application/json; charset=utf-8",
		"User-Agent":               sodaPCUserAgent,
		"X-SS-STUB":                strings.ToUpper(hex.EncodeToString(sum[:])),
		"x-luna-background-type":   "foreground",
		"x-luna-is-background-req": "0",
		"x-luna-is-local-user":     "0",
		"Cookie":                   ck,
	}

	if p.signer != nil && p.signer.Available() {
		sigHeaders, err := p.signer.Sign(ctx, reqURL, headers)
		if err != nil {
			return nil, fmt.Errorf("soda sign %s failed: %w", path, err)
		}
		for k, v := range sigHeaders {
			headers[k] = v
		}
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, reqURL, bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}

	resp, err := p.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("soda %s http status %d: %s", path, resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	if len(bytes.TrimSpace(raw)) == 0 {
		return nil, fmt.Errorf("soda %s returned empty body (检查签名头或 Cookie)", path)
	}
	return raw, nil
}

func sodaPCAppParams(id sodasigner.Identity) url.Values {
	q := url.Values{}
	q.Set("aid", "386088")
	q.Set("app_name", "luna_pc")
	q.Set("region", "cn")
	q.Set("geo_region", "cn")
	q.Set("os_region", "cn")
	q.Set("sim_region", "")
	q.Set("device_id", id.DeviceID)
	q.Set("cdid", "")
	q.Set("iid", id.IID)
	q.Set("version_name", "3.3.0")
	q.Set("version_code", "30030000")
	q.Set("channel", "official")
	q.Set("build_mode", "master")
	q.Set("network_carrier", "")
	q.Set("ac", "wifi")
	q.Set("tz_name", "Asia/Shanghai")
	q.Set("resolution", "")
	q.Set("device_platform", "macos")
	q.Set("device_type", "Macintosh")
	q.Set("os_version", "macOS")
	q.Set("fp", id.FP)
	return q
}
