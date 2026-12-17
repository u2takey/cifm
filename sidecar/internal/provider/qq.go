package provider

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/guohuiyuan/music-lib/model"
	"github.com/guohuiyuan/music-lib/qq"

	"github.com/u2takey/cifm/sidecar/internal/store"
)

type QQProvider struct {
	store  *store.Store
	client *http.Client
}

func NewQQProvider(st *store.Store) *QQProvider {
	return &QQProvider{
		store:  st,
		client: &http.Client{Timeout: 15 * time.Second},
	}
}

func (p *QQProvider) Source() Source { return SourceQQ }

func (p *QQProvider) cookie() string { return p.store.GetCookie(string(SourceQQ)) }

func (p *QQProvider) Status(_ context.Context) ProviderStatus {
	ck := p.cookie()
	st := ProviderStatus{
		Source:         SourceQQ,
		LoggedIn:       ck != "",
		QRLoginSupport: true,
	}
	if ck == "" {
		st.Detail = "未登录，支持 QQ/微信扫码或导入 Cookie"
		return st
	}
	vip, err := qq.New(ck).IsVipAccount()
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

func (p *QQProvider) CreateQRLogin(_ context.Context, loginType string) (*QRSession, error) {
	if strings.TrimSpace(loginType) == "" {
		loginType = "qq"
	}
	sess, err := qq.CreateQRLoginByType(loginType)
	if err != nil {
		return nil, err
	}
	return &QRSession{
		Source:    SourceQQ,
		LoginType: loginType,
		Key:       sess.Key,
		QRURL:     sess.URL,
		QRImage:   sess.ImageURL,
	}, nil
}

func (p *QQProvider) CheckQRLogin(_ context.Context, loginType, key string) (*QRResult, error) {
	if strings.TrimSpace(loginType) == "" {
		loginType = "qq"
	}
	res, err := qq.CheckQRLoginByType(loginType, key)
	if err != nil {
		return nil, err
	}
	out := &QRResult{
		Status:  mapQRStatus(res.Status),
		Message: res.Message,
		Cookie:  res.Cookie,
	}
	if out.Status == "confirmed" && strings.TrimSpace(res.Cookie) != "" {
		if err := p.store.SetCookie(string(SourceQQ), res.Cookie); err != nil {
			return nil, err
		}
	}
	return out, nil
}

func (p *QQProvider) FetchFeed(ctx context.Context, mode string, limit int) ([]Track, error) {
	ck := p.cookie()
	if limit <= 0 {
		limit = 15
	}
	m := strings.ToLower(strings.TrimSpace(mode))
	if m == "favorites" && ck != "" {
		if tracks, err := p.fetchFavorites(ck, limit); err == nil && len(tracks) > 0 {
			return tracks, nil
		}
	}
	// Primary: QQ Music "猜你喜欢" personal radio (radioid=99) via musicu.fcg.
	if ck != "" && m != "daily" {
		if tracks, err := p.fetchGuessYouLikeRadio(ctx, ck, limit); err == nil && len(tracks) > 0 {
			return tracks, nil
		}
	}
	// Fallback / daily: QQ recommended playlists -> tracks.
	client := qq.New(ck)
	pls, err := client.GetRecommendedPlaylists()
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
				Source:      SourceQQ,
				ID:          s.ID,
				Name:        s.Name,
				Artist:      s.Artist,
				Album:       s.Album,
				DurationSec: s.Duration,
				CoverURL:    s.Cover,
				Link:        s.Link,
				IsVIP:       s.IsVIP,
				Extra:       map[string]string{"feed_mode": "recommend_playlist", "playlist_id": pl.ID},
			})
			if len(tracks) >= limit {
				break
			}
		}
	}
	if len(tracks) == 0 {
		return nil, errors.New("qq recommend feed returned no tracks")
	}
	return tracks, nil
}

func (p *QQProvider) fetchGuessYouLikeRadio(ctx context.Context, ck string, limit int) ([]Track, error) {
	uin := extractQQUIN(ck)
	reqBody := map[string]any{
		"comm": map[string]any{
			"ct":  24,
			"cv":  0,
			"uin": uin,
		},
		"radio": map[string]any{
			"module": "pf.radiosvr",
			"method": "GetRadiosonglist",
			"param": map[string]any{
				"id":        99,
				"firstplay": 1,
				"num":       limit,
			},
		},
	}
	body, err := p.postMusicu(ctx, ck, reqBody)
	if err != nil {
		return nil, err
	}
	var resp struct {
		Radio struct {
			Code int `json:"code"`
			Data struct {
				TrackList []struct {
					ID       int64  `json:"id"`
					Mid      string `json:"mid"`
					Name     string `json:"name"`
					Interval int    `json:"interval"`
					Singer   []struct {
						ID   int64  `json:"id"`
						Mid  string `json:"mid"`
						Name string `json:"name"`
					} `json:"singer"`
					Album struct {
						Mid  string `json:"mid"`
						Name string `json:"name"`
					} `json:"album"`
					Pay struct {
						PayPlay int `json:"pay_play"`
					} `json:"pay"`
				} `json:"track_list"`
			} `json:"data"`
		} `json:"radio"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	if resp.Radio.Code != 0 || len(resp.Radio.Data.TrackList) == 0 {
		return nil, fmt.Errorf("qq radio code=%d count=%d", resp.Radio.Code, len(resp.Radio.Data.TrackList))
	}
	tracks := make([]Track, 0, len(resp.Radio.Data.TrackList))
	for _, item := range resp.Radio.Data.TrackList {
		if item.Mid == "" {
			continue
		}
		names := make([]string, 0, len(item.Singer))
		artistID := ""
		for idx, s := range item.Singer {
			if idx == 0 && s.Mid != "" {
				artistID = s.Mid
			}
			if s.Name != "" {
				names = append(names, s.Name)
			}
		}
		cover := ""
		if item.Album.Mid != "" {
			cover = fmt.Sprintf("https://y.gtimg.cn/music/photo_new/T002R300x300M000%s.jpg", item.Album.Mid)
		}
		tracks = append(tracks, Track{
			Source:      SourceQQ,
			ID:          item.Mid,
			Name:        item.Name,
			Artist:      strings.Join(names, ", "),
			ArtistID:    artistID,
			Album:       item.Album.Name,
			DurationSec: item.Interval,
			CoverURL:    cover,
			Link:        fmt.Sprintf("https://y.qq.com/n/ryqq/songDetail/%s", item.Mid),
			IsVIP:       item.Pay.PayPlay == 1,
			Extra: map[string]string{
				"feed_mode": "guess_you_like",
				"song_id":   strconv.FormatInt(item.ID, 10),
				"songmid":   item.Mid,
			},
		})
		if len(tracks) >= limit {
			break
		}
	}
	return tracks, nil
}

func (p *QQProvider) GetStream(_ context.Context, trackID string, quality string) (*StreamInfo, error) {
	song := &model.Song{
		Source: string(SourceQQ),
		ID:     trackID,
		Extra:  map[string]string{"songmid": trackID},
	}
	client := qq.New(p.cookie())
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
		return nil, errors.New("qq returned empty stream url")
	}
	return &StreamInfo{
		Source:  SourceQQ,
		TrackID: trackID,
		URL:     streamURL,
		Format:  song.Ext,
		Quality: quality,
		Bitrate: song.Bitrate,
	}, nil
}

func (p *QQProvider) SendFeedback(ctx context.Context, trackID string, action FeedbackAction) error {
	ck := p.cookie()
	if ck == "" {
		return errors.New("qq 未登录，无法同步反馈")
	}
	uin := extractQQUIN(ck)
	// Resolve numeric songID if caller passed songmid.
	songID, err := p.resolveNumericSongID(ctx, ck, trackID)
	if err != nil {
		return err
	}

	var reqBody map[string]any
	switch action {
	case ActionLike:
		// dirId 201 is QQ Music's built-in "我喜欢" playlist.
		reqBody = map[string]any{
			"comm": map[string]any{"ct": 24, "cv": 0, "uin": uin},
			"fav": map[string]any{
				"module": "music.musicasset.PlaylistDetailWrite",
				"method": "AddSonglist",
				"param": map[string]any{
					"dirId": 201,
					"v_songInfo": []map[string]any{
						{"songType": 0, "songId": songID},
					},
				},
			},
		}
	case ActionUnlike:
		reqBody = map[string]any{
			"comm": map[string]any{"ct": 24, "cv": 0, "uin": uin},
			"fav": map[string]any{
				"module": "music.musicasset.PlaylistDetailWrite",
				"method": "DelSonglist",
				"param": map[string]any{
					"dirId": 201,
					"v_songInfo": []map[string]any{
						{"songType": 0, "songId": songID},
					},
				},
			},
		}
	case ActionDislike:
		reqBody = map[string]any{
			"comm": map[string]any{"ct": 24, "cv": 0, "uin": uin},
			"fav": map[string]any{
				"module": "pf.radiosvr",
				"method": "DislikeSong",
				"param": map[string]any{
					"radioid": 99,
					"songid":  songID,
				},
			},
		}
	default:
		return fmt.Errorf("unsupported feedback action: %s", action)
	}

	body, err := p.postMusicu(ctx, ck, reqBody)
	if err != nil {
		return err
	}
	var resp struct {
		Code int `json:"code"`
		Fav  struct {
			Code int `json:"code"`
		} `json:"fav"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return fmt.Errorf("qq feedback parse error: %w", err)
	}
	if resp.Code != 0 || resp.Fav.Code != 0 {
		return fmt.Errorf("qq feedback error: code=%d fav.code=%d raw=%s", resp.Code, resp.Fav.Code, string(body))
	}
	return nil
}

func (p *QQProvider) resolveNumericSongID(ctx context.Context, ck, trackID string) (int64, error) {
	if id, err := strconv.ParseInt(trackID, 10, 64); err == nil && id > 0 {
		return id, nil
	}
	reqBody := map[string]any{
		"comm": map[string]any{"ct": 24, "cv": 0},
		"detail": map[string]any{
			"module": "music.pf_song_detail_svr",
			"method": "get_song_detail_yqq",
			"param": map[string]any{
				"song_mid": trackID,
			},
		},
	}
	body, err := p.postMusicu(ctx, ck, reqBody)
	if err != nil {
		return 0, err
	}
	var resp struct {
		Detail struct {
			Code int `json:"code"`
			Data struct {
				TrackInfo struct {
					ID int64 `json:"id"`
				} `json:"track_info"`
			} `json:"data"`
		} `json:"detail"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return 0, err
	}
	if resp.Detail.Data.TrackInfo.ID == 0 {
		return 0, fmt.Errorf("failed to resolve qq numeric song id for mid=%s", trackID)
	}
	return resp.Detail.Data.TrackInfo.ID, nil
}

func (p *QQProvider) Search(_ context.Context, keyword string, limit int) ([]Track, error) {
	songs, err := qq.New(p.cookie()).Search(keyword)
	if err != nil {
		return nil, err
	}
	return convertSongs(SourceQQ, songs, limit), nil
}

func (p *QQProvider) postMusicu(ctx context.Context, ck string, payload map[string]any) ([]byte, error) {
	rawJSON, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://u.y.qq.com/cgi-bin/musicu.fcg", bytes.NewReader(rawJSON))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("Origin", "https://y.qq.com")
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
	if ck != "" {
		req.Header.Set("Cookie", ck)
	}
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
		return nil, fmt.Errorf("qq musicu http status %d", resp.StatusCode)
	}
	return body, nil
}

func (p *QQProvider) fetchFavorites(ck string, limit int) ([]Track, error) {
	client := qq.New(ck)
	pls, err := client.GetUserPlaylists(1, 5)
	if err != nil || len(pls) == 0 {
		return nil, err
	}
	songs, err := client.GetPlaylistSongs(pls[0].ID)
	if err != nil {
		return nil, err
	}
	return shuffleAndConvertSongs(SourceQQ, songs, limit), nil
}

func (p *QQProvider) GetLyrics(_ context.Context, trackID string) (string, error) {
	return qq.New(p.cookie()).GetLyrics(&model.Song{
		Source: string(SourceQQ),
		ID:     trackID,
		Extra:  map[string]string{"songmid": trackID},
	})
}

func extractQQUIN(ck string) string {
	for _, key := range []string{"uin", "o_cookie", "p_uin", "wxuin"} {
		val := strings.TrimLeft(extractCookieValue(ck, key), "o0")
		if val != "" {
			return val
		}
	}
	return "0"
}
