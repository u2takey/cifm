package provider

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/guohuiyuan/music-lib/model"
	"github.com/guohuiyuan/music-lib/netease"

	"github.com/u2takey/cifm/sidecar/internal/store"
)

type NeteaseProvider struct {
	store  *store.Store
	client *http.Client
}

func NewNeteaseProvider(st *store.Store) *NeteaseProvider {
	return &NeteaseProvider{
		store:  st,
		client: &http.Client{Timeout: 15 * time.Second},
	}
}

func (p *NeteaseProvider) Source() Source { return SourceNetease }

func (p *NeteaseProvider) cookie() string { return p.store.GetCookie(string(SourceNetease)) }

func (p *NeteaseProvider) Status(_ context.Context) ProviderStatus {
	ck := p.cookie()
	st := ProviderStatus{
		Source:         SourceNetease,
		LoggedIn:       ck != "",
		QRLoginSupport: true,
	}
	if ck == "" {
		st.Detail = "未登录，支持扫码或导入 Cookie"
		return st
	}
	vip, err := netease.New(ck).IsVipAccount()
	if err != nil {
		st.Detail = "Cookie 状态校验失败: " + err.Error()
		return st
	}
	st.IsVIP = vip
	if vip {
		st.Detail = "已登录 (VIP)"
	} else {
		st.Detail = "已登录 (非 VIP)"
	}
	return st
}

func (p *NeteaseProvider) CreateQRLogin(_ context.Context, _ string) (*QRSession, error) {
	sess, err := netease.CreateQRLogin()
	if err != nil {
		return nil, err
	}
	return &QRSession{
		Source:  SourceNetease,
		Key:     sess.Key,
		QRURL:   sess.URL,
		QRImage: sess.ImageURL,
	}, nil
}

func (p *NeteaseProvider) CheckQRLogin(_ context.Context, _, key string) (*QRResult, error) {
	res, err := netease.CheckQRLogin(key)
	if err != nil {
		return nil, err
	}
	out := &QRResult{
		Status:  mapQRStatus(res.Status),
		Message: res.Message,
		Cookie:  res.Cookie,
	}
	if out.Status == "confirmed" && strings.TrimSpace(res.Cookie) != "" {
		if err := p.store.SetCookie(string(SourceNetease), res.Cookie); err != nil {
			return nil, err
		}
	}
	return out, nil
}

func (p *NeteaseProvider) FetchFeed(ctx context.Context, mode string, limit int) ([]Track, error) {
	ck := p.cookie()
	if ck == "" {
		return nil, errors.New("netease 未登录，请先扫码或导入 Cookie")
	}
	if limit <= 0 {
		limit = 15
	}
	m := strings.ToLower(strings.TrimSpace(mode))
	if m == "daily" {
		return p.fetchDailyRecommend(ctx, ck, limit)
	}
	if m == "favorites" {
		tracks, err := p.FetchFavorites(ctx)
		if err != nil {
			return nil, err
		}
		return shuffleTracks(tracks, limit), nil
	}
	return p.fetchPersonalFM(ctx, ck, limit)
}

func (p *NeteaseProvider) FetchFavorites(_ context.Context) ([]Track, error) {
	ck := p.cookie()
	if ck == "" {
		return nil, errors.New("netease 未登录")
	}
	client := netease.New(ck)
	pls, err := client.GetUserPlaylists(1, 20)
	if err != nil {
		return nil, err
	}
	pl := pickFavoritePlaylist(pls)
	if pl == nil {
		return nil, errors.New("netease 未找到我喜欢的音乐歌单")
	}
	songs, err := client.GetPlaylistSongs(pl.ID)
	if err != nil {
		return nil, err
	}
	return convertFavoriteSongs(SourceNetease, songs, pl.Name), nil
}

func (p *NeteaseProvider) GetLyrics(_ context.Context, trackID string) (string, error) {
	return netease.New(p.cookie()).GetLyrics(&model.Song{
		Source: string(SourceNetease),
		ID:     trackID,
		Extra:  map[string]string{"song_id": trackID},
	})
}

func (p *NeteaseProvider) fetchPersonalFM(ctx context.Context, ck string, limit int) ([]Track, error) {
	seen := make(map[string]struct{})
	tracks := make([]Track, 0, limit)
	rounds := (limit + 2) / 3
	if rounds > 6 {
		rounds = 6
	}

	for i := 0; i < rounds && len(tracks) < limit; i++ {
		body, err := p.postWeAPI(ctx, "https://music.163.com/weapi/v1/radio/get", ck, map[string]any{})
		if err != nil {
			if len(tracks) > 0 {
				break
			}
			return nil, err
		}
		var resp struct {
			Code int `json:"code"`
			Data []struct {
				ID       int64  `json:"id"`
				Name     string `json:"name"`
				Duration int    `json:"duration"`
				Fee      int    `json:"fee"`
				Artists  []struct {
					ID   int64  `json:"id"`
					Name string `json:"name"`
				} `json:"artists"`
				Album struct {
					Name   string `json:"name"`
					PicURL string `json:"picUrl"`
				} `json:"album"`
			} `json:"data"`
		}
		if err := json.Unmarshal(body, &resp); err != nil {
			return nil, fmt.Errorf("netease personal_fm parse error: %w", err)
		}
		if resp.Code != 200 {
			return nil, fmt.Errorf("netease personal_fm api error: code=%d", resp.Code)
		}
		for _, item := range resp.Data {
			idStr := strconv.FormatInt(item.ID, 10)
			if _, ok := seen[idStr]; ok {
				continue
			}
			seen[idStr] = struct{}{}
			names := make([]string, 0, len(item.Artists))
			artistID := ""
			for idx, a := range item.Artists {
				if idx == 0 && a.ID > 0 {
					artistID = strconv.FormatInt(a.ID, 10)
				}
				if a.Name != "" {
					names = append(names, a.Name)
				}
			}
			tracks = append(tracks, Track{
				Source:      SourceNetease,
				ID:          idStr,
				Name:        item.Name,
				Artist:      strings.Join(names, ", "),
				ArtistID:    artistID,
				Album:       item.Album.Name,
				DurationSec: item.Duration / 1000,
				CoverURL:    item.Album.PicURL,
				Link:        fmt.Sprintf("https://music.163.com/#/song?id=%d", item.ID),
				IsVIP:       item.Fee == 1,
				Extra:       map[string]string{"feed_mode": "fm"},
			})
			if len(tracks) >= limit {
				break
			}
		}
	}
	return tracks, nil
}

func (p *NeteaseProvider) fetchDailyRecommend(ctx context.Context, ck string, limit int) ([]Track, error) {
	body, err := p.postWeAPI(ctx, "https://music.163.com/weapi/v3/discovery/recommend/songs", ck, map[string]any{})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Code int `json:"code"`
		Data struct {
			DailySongs []struct {
				ID  int64  `json:"id"`
				Name string `json:"name"`
				Dt  int    `json:"dt"`
				Fee int    `json:"fee"`
				Ar  []struct {
					ID   int64  `json:"id"`
					Name string `json:"name"`
				} `json:"ar"`
				Al struct {
					Name   string `json:"name"`
					PicURL string `json:"picUrl"`
				} `json:"al"`
			} `json:"dailySongs"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("netease daily_recommend parse error: %w", err)
	}
	if resp.Code != 200 {
		return nil, fmt.Errorf("netease daily_recommend api error: code=%d", resp.Code)
	}
	tracks := make([]Track, 0, len(resp.Data.DailySongs))
	for _, item := range resp.Data.DailySongs {
		names := make([]string, 0, len(item.Ar))
		artistID := ""
		for idx, a := range item.Ar {
			if idx == 0 && a.ID > 0 {
				artistID = strconv.FormatInt(a.ID, 10)
			}
			if a.Name != "" {
				names = append(names, a.Name)
			}
		}
		tracks = append(tracks, Track{
			Source:      SourceNetease,
			ID:          strconv.FormatInt(item.ID, 10),
			Name:        item.Name,
			Artist:      strings.Join(names, ", "),
			ArtistID:    artistID,
			Album:       item.Al.Name,
			DurationSec: item.Dt / 1000,
			CoverURL:    item.Al.PicURL,
			Link:        fmt.Sprintf("https://music.163.com/#/song?id=%d", item.ID),
			IsVIP:       item.Fee == 1,
			Extra:       map[string]string{"feed_mode": "daily"},
		})
		if len(tracks) >= limit {
			break
		}
	}
	return tracks, nil
}

func (p *NeteaseProvider) GetStream(_ context.Context, trackID string, quality string) (*StreamInfo, error) {
	song := &model.Song{
		Source: string(SourceNetease),
		ID:     trackID,
		Extra:  map[string]string{"song_id": trackID},
	}
	client := netease.New(p.cookie())
	var (
		streamURL string
		err       error
	)
	if strings.TrimSpace(quality) != "" {
		streamURL, err = client.GetDownloadURLWithQuality(song, quality)
	}
	if streamURL == "" {
		streamURL, err = client.GetDownloadURL(song)
	}
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(streamURL) == "" {
		return nil, errors.New("netease returned empty stream url")
	}
	return &StreamInfo{
		Source:  SourceNetease,
		TrackID: trackID,
		URL:     streamURL,
		Format:  song.Ext,
		Quality: quality,
		Bitrate: song.Bitrate,
	}, nil
}

func (p *NeteaseProvider) SendFeedback(ctx context.Context, trackID string, action FeedbackAction) error {
	ck := p.cookie()
	if ck == "" {
		return errors.New("netease 未登录，无法同步反馈")
	}

	var endpoint string
	var payload map[string]any
	switch action {
	case ActionLike:
		endpoint = "https://music.163.com/weapi/radio/like"
		payload = map[string]any{
			"alg":     "itembased",
			"trackId": trackID,
			"like":    true,
			"time":    "25",
		}
	case ActionUnlike:
		endpoint = "https://music.163.com/weapi/radio/like"
		payload = map[string]any{
			"alg":     "itembased",
			"trackId": trackID,
			"like":    false,
			"time":    "25",
		}
	case ActionDislike:
		endpoint = "https://music.163.com/weapi/radio/trash/add"
		payload = map[string]any{
			"songId": trackID,
			"alg":    "RT",
			"time":   "25",
		}
	default:
		return fmt.Errorf("unsupported feedback action: %s", action)
	}

	body, err := p.postWeAPI(ctx, endpoint, ck, payload)
	if err != nil {
		return err
	}
	var resp struct {
		Code int    `json:"code"`
		Msg  string `json:"message"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return fmt.Errorf("netease feedback parse error: %w", err)
	}
	if resp.Code != 200 {
		return fmt.Errorf("netease feedback error: code=%d msg=%s", resp.Code, resp.Msg)
	}
	return nil
}

func (p *NeteaseProvider) ReportPlay(ctx context.Context, trackID string, playedSec int) error {
	ck := p.cookie()
	if ck == "" {
		return errors.New("netease 未登录，无法上报播放记录")
	}
	idNum, err := strconv.ParseInt(strings.TrimSpace(trackID), 10, 64)
	if err != nil || idNum <= 0 {
		return fmt.Errorf("invalid netease track id: %s", trackID)
	}
	if playedSec < 1 {
		playedSec = 1
	}
	logsBytes, err := json.Marshal([]map[string]any{
		{
			"action": "play",
			"json": map[string]any{
				"download": 0,
				"end":      "playend",
				"id":       idNum,
				"sourceId": "",
				"time":     playedSec,
				"type":     "song",
				"wifi":     0,
				"source":   "list",
			},
		},
	})
	if err != nil {
		return err
	}
	body, err := p.postWeAPI(ctx, "https://music.163.com/weapi/feedback/weblog", ck, map[string]any{
		"logs": string(logsBytes),
	})
	if err != nil {
		return err
	}
	var resp struct {
		Code int    `json:"code"`
		Msg  string `json:"message"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return fmt.Errorf("netease scrobble parse error: %w", err)
	}
	if resp.Code != 200 {
		return fmt.Errorf("netease scrobble error: code=%d msg=%s", resp.Code, resp.Msg)
	}
	return nil
}

func (p *NeteaseProvider) Search(_ context.Context, keyword string, limit int) ([]Track, error) {
	songs, err := netease.New(p.cookie()).Search(keyword)
	if err != nil {
		return nil, err
	}
	return convertSongs(SourceNetease, songs, limit), nil
}

func (p *NeteaseProvider) postWeAPI(ctx context.Context, endpoint, ck string, payload map[string]any) ([]byte, error) {
	csrf := extractCookieValue(ck, "__csrf")
	payload["csrf_token"] = csrf
	rawJSON, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	params, encSecKey := netease.EncryptWeApi(string(rawJSON))
	form := url.Values{}
	form.Set("params", params)
	form.Set("encSecKey", encSecKey)

	targetURL := endpoint
	if csrf != "" {
		targetURL += "?csrf_token=" + url.QueryEscape(csrf)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, targetURL, strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://music.163.com/")
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
	req.Header.Set("Cookie", ck)

	resp, err := p.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("netease http status %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	return body, nil
}

func extractCookieValue(cookieStr, name string) string {
	for _, part := range strings.Split(cookieStr, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) == 2 && strings.TrimSpace(kv[0]) == name {
			return strings.TrimSpace(kv[1])
		}
	}
	return ""
}

func mapQRStatus(s model.QRLoginStatus) string {
	switch s {
	case model.QRLoginStatusWaiting:
		return "waiting"
	case model.QRLoginStatusScanned:
		return "scanned"
	case model.QRLoginStatusSuccess:
		return "confirmed"
	case model.QRLoginStatusExpired:
		return "expired"
	default:
		return "error"
	}
}

func shuffleTracks(tracks []Track, limit int) []Track {
	cp := make([]Track, len(tracks))
	copy(cp, tracks)
	rand.Shuffle(len(cp), func(i, j int) { cp[i], cp[j] = cp[j], cp[i] })
	if limit > 0 && len(cp) > limit {
		return cp[:limit]
	}
	return cp
}

func convertSongs(src Source, songs []model.Song, limit int) []Track {
	if limit > 0 && len(songs) > limit {
		songs = songs[:limit]
	}
	out := make([]Track, 0, len(songs))
	for _, s := range songs {
		out = append(out, Track{
			Source:      src,
			ID:          s.ID,
			Name:        s.Name,
			Artist:      s.Artist,
			Album:       s.Album,
			DurationSec: s.Duration,
			CoverURL:    s.Cover,
			Link:        s.Link,
			IsVIP:       s.IsVIP,
			Extra:       s.Extra,
		})
	}
	return out
}
