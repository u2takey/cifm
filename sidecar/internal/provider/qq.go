package provider

import (
	"bytes"
	"context"
	"crypto/md5"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/guohuiyuan/music-lib/model"
	"github.com/guohuiyuan/music-lib/qq"

	"github.com/u2takey/cifm/sidecar/internal/store"
)

type QQProvider struct {
	store  *store.Store
	client *http.Client

	mu        sync.Mutex
	favDirTID int64
	favDirUin string
}

func NewQQProvider(st *store.Store) *QQProvider {
	return &QQProvider{
		store:  st,
		client: &http.Client{Timeout: 15 * time.Second},
	}
}

func (p *QQProvider) Source() Source { return SourceQQ }

func (p *QQProvider) cookie() string { return p.store.GetCookie(string(SourceQQ)) }

func (p *QQProvider) Status(ctx context.Context) ProviderStatus {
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
	// Proactively refresh musickey if it is older than 2 days (QQ musickey expires in 3 days).
	ck = p.maybeRefreshCookie(ctx, ck, false)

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
		p.mu.Lock()
		p.favDirTID = 0
		p.favDirUin = ""
		p.mu.Unlock()
	}
	return out, nil
}

func (p *QQProvider) FetchFeed(ctx context.Context, mode string, limit int) ([]Track, error) {
	ck := p.cookie()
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

	if ck != "" {
		ck = p.maybeRefreshCookie(ctx, ck, false)

		if m == "daily" {
			if tracks, err := p.fetchDaily30(ctx, ck, limit); err == nil && len(tracks) > 0 {
				return tracks, nil
			}
		} else {
			// Primary for radio/fm: QQ Music's real personalized "猜你喜欢" (MbTrackRadioSvr, id=99)
			// supplemented with Daily 30 / Radar Recommend if fewer than limit.
			seen := make(map[string]struct{}, limit)
			merged := make([]Track, 0, limit)
			appendUnique := func(list []Track) {
				for _, t := range list {
					if _, dup := seen[t.ID]; dup {
						continue
					}
					seen[t.ID] = struct{}{}
					merged = append(merged, t)
					if len(merged) >= limit {
						return
					}
				}
			}

			if tracks, err := p.fetchGuessYouLikeRadio(ctx, ck, limit); err == nil && len(tracks) > 0 {
				appendUnique(tracks)
			}
			if len(merged) < limit {
				if tracks, err := p.fetchRadarSongs(ctx, ck, limit-len(merged)); err == nil && len(tracks) > 0 {
					appendUnique(tracks)
				}
			}
			if len(merged) < limit {
				if tracks, err := p.fetchDaily30(ctx, ck, limit-len(merged)); err == nil && len(tracks) > 0 {
					appendUnique(tracks)
				}
			}
			if len(merged) > 0 {
				return merged, nil
			}
		}
	}

	// Fallback: QQ recommended playlists -> tracks.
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

// fetchGuessYouLikeRadio calls QQ Music's modern personalized "猜你喜欢" radio
// (music.radioProxy.MbTrackRadioSvr / get_radio_track, id=99) using the Android comm profile.
func (p *QQProvider) fetchGuessYouLikeRadio(ctx context.Context, ck string, limit int) ([]Track, error) {
	num := limit
	if num < 10 {
		num = 10
	}
	reqBody := map[string]any{
		"comm": p.androidComm(ck),
		"req_0": map[string]any{
			"module": "music.radioProxy.MbTrackRadioSvr",
			"method": "get_radio_track",
			"param": map[string]any{
				"id":       99,
				"num":      num,
				"from":     0,
				"scene":    0,
				"song_ids": []any{},
			},
		},
	}
	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musicu.fcg", ck, reqBody, false)
	if err != nil {
		return nil, err
	}
	var resp struct {
		Req0 struct {
			Code int `json:"code"`
			Data struct {
				Tracks []qqTrackItem `json:"tracks"`
			} `json:"data"`
		} `json:"req_0"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	if resp.Req0.Code != 0 || len(resp.Req0.Data.Tracks) == 0 {
		return nil, fmt.Errorf("qq MbTrackRadioSvr code=%d count=%d", resp.Req0.Code, len(resp.Req0.Data.Tracks))
	}
	return convertQQTrackItems(resp.Req0.Data.Tracks, "guess_you_like", limit), nil
}

// fetchDaily30 fetches QQ Music's personalized "每日30首" (dirid=202).
func (p *QQProvider) fetchDaily30(ctx context.Context, ck string, limit int) ([]Track, error) {
	reqBody := map[string]any{
		"comm": p.webComm(ck),
		"req_0": map[string]any{
			"module": "music.srfDissInfo.aiDissInfo",
			"method": "uniform_get_Dissinfo",
			"param": map[string]any{
				"disstid":      0,
				"dirid":        202,
				"enc_host_uin": "",
				"tag":          1,
				"userinfo":     1,
				"song_begin":   0,
				"song_num":     30,
				"onlysonglist": 0,
				"orderlist":    1,
			},
		},
	}
	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musics.fcg", ck, reqBody, true)
	if err != nil {
		return nil, err
	}
	var resp struct {
		Req0 struct {
			Code int `json:"code"`
			Data struct {
				Songlist []qqTrackItem `json:"songlist"`
			} `json:"data"`
		} `json:"req_0"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	if resp.Req0.Code != 0 || len(resp.Req0.Data.Songlist) == 0 {
		return nil, fmt.Errorf("qq daily30 code=%d count=%d", resp.Req0.Code, len(resp.Req0.Data.Songlist))
	}
	return convertQQTrackItems(resp.Req0.Data.Songlist, "daily30", limit), nil
}

// fetchRadarSongs fetches QQ Music's personalized "雷达推荐" (GetRadarSong).
func (p *QQProvider) fetchRadarSongs(ctx context.Context, ck string, limit int) ([]Track, error) {
	reqBody := map[string]any{
		"comm": p.webkitComm(ck),
		"req_0": map[string]any{
			"module": "music.recommend.TrackRelationServer",
			"method": "GetRadarSong",
			"param": map[string]any{
				"Page":        1,
				"ReqType":     0,
				"FavSongList": []any{},
				"Entrance":    0,
			},
		},
	}
	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musics.fcg", ck, reqBody, true)
	if err != nil {
		return nil, err
	}
	var resp struct {
		Req0 struct {
			Code int `json:"code"`
			Data struct {
				VecSong []struct {
					Track qqTrackItem `json:"Track"`
				} `json:"VecSong"`
			} `json:"data"`
		} `json:"req_0"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	if resp.Req0.Code != 0 || len(resp.Req0.Data.VecSong) == 0 {
		return nil, fmt.Errorf("qq radar code=%d count=%d", resp.Req0.Code, len(resp.Req0.Data.VecSong))
	}
	items := make([]qqTrackItem, 0, len(resp.Req0.Data.VecSong))
	for _, entry := range resp.Req0.Data.VecSong {
		if entry.Track.Mid != "" {
			items = append(items, entry.Track)
		}
	}
	return convertQQTrackItems(items, "radar", limit), nil
}

type qqTrackItem struct {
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
}

func convertQQTrackItems(items []qqTrackItem, feedMode string, limit int) []Track {
	tracks := make([]Track, 0, len(items))
	for _, item := range items {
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
				"feed_mode": feedMode,
				"song_id":   strconv.FormatInt(item.ID, 10),
				"songmid":   item.Mid,
			},
		})
		if limit > 0 && len(tracks) >= limit {
			break
		}
	}
	return tracks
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
	ck = p.maybeRefreshCookie(ctx, ck, false)

	songID, err := p.resolveNumericSongID(ctx, ck, trackID)
	if err != nil {
		return err
	}

	switch action {
	case ActionLike, ActionUnlike:
		err = p.sendPlaylistLike(ctx, ck, songID, action == ActionLike)
		if isQQAuthExpiredErr(err) {
			if refreshed := p.maybeRefreshCookie(ctx, ck, true); refreshed != ck {
				return p.sendPlaylistLike(ctx, refreshed, songID, action == ActionLike)
			}
		}
		return err
	case ActionDislike:
		err = p.sendDislikeBlack(ctx, ck, songID)
		if isQQAuthExpiredErr(err) {
			if refreshed := p.maybeRefreshCookie(ctx, ck, true); refreshed != ck {
				return p.sendDislikeBlack(ctx, refreshed, songID)
			}
		}
		return err
	default:
		return fmt.Errorf("unsupported feedback action: %s", action)
	}
}

func (p *QQProvider) sendPlaylistLike(ctx context.Context, ck string, songID int64, isLike bool) error {
	tid, err := p.resolveFavoriteDirTID(ctx, ck)
	if err != nil {
		return err
	}
	method := "DelSonglist"
	if isLike {
		method = "AddSonglist"
	}
	reqBody := map[string]any{
		"comm": p.androidComm(ck),
		"req_0": map[string]any{
			"module": "music.musicasset.PlaylistDetailWrite",
			"method": method,
			"param": map[string]any{
				"dirId":    201,
				"bFmtUtf8": true,
				"dirName":  "我喜欢",
				"tid":      tid,
				"v_songInfo": []map[string]any{
					{"songId": songID, "songType": 0},
				},
			},
		},
	}
	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musicu.fcg", ck, reqBody, false)
	if err != nil {
		return err
	}
	var resp struct {
		Code int `json:"code"`
		Req0 struct {
			Code int `json:"code"`
			Data struct {
				RetCode *int   `json:"retCode"`
				Msg     string `json:"msg"`
			} `json:"data"`
		} `json:"req_0"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return fmt.Errorf("qq like parse error: %w", err)
	}
	if resp.Req0.Code == 1000 {
		return errQQAuthExpired
	}
	// 80092 = song already exists in playlist; treat as success for idempotent like.
	if resp.Code != 0 || (resp.Req0.Code != 0 && !(isLike && resp.Req0.Code == 80092)) {
		return fmt.Errorf("qq %s error: code=%d req0.code=%d msg=%s", method, resp.Code, resp.Req0.Code, resp.Req0.Data.Msg)
	}
	if resp.Req0.Data.RetCode != nil && *resp.Req0.Data.RetCode != 0 && !(isLike && *resp.Req0.Data.RetCode == 80092) {
		return fmt.Errorf("qq %s retCode=%d msg=%s", method, *resp.Req0.Data.RetCode, resp.Req0.Data.Msg)
	}
	return nil
}

func (p *QQProvider) sendDislikeBlack(ctx context.Context, ck string, songID int64) error {
	reqBody := map[string]any{
		"comm": p.androidComm(ck),
		"req_0": map[string]any{
			"module": "music.feedback.FeedbackBlack",
			"method": "AddDislike",
			"param": map[string]any{
				"Songs": []map[string]any{
					{"ID": strconv.FormatInt(songID, 10), "IdType": 1},
				},
			},
		},
	}
	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musics.fcg", ck, reqBody, true)
	if err != nil {
		return err
	}
	var resp struct {
		Code int `json:"code"`
		Req0 struct {
			Code int `json:"code"`
			Data struct {
				Retcode *int   `json:"Retcode"`
				Msg     string `json:"Msg"`
			} `json:"data"`
		} `json:"req_0"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return fmt.Errorf("qq dislike parse error: %w", err)
	}
	if resp.Req0.Code == 1000 {
		return errQQAuthExpired
	}
	if resp.Code != 0 || resp.Req0.Code != 0 {
		return fmt.Errorf("qq dislike error: code=%d req0.code=%d msg=%s", resp.Code, resp.Req0.Code, resp.Req0.Data.Msg)
	}
	if resp.Req0.Data.Retcode != nil && *resp.Req0.Data.Retcode != 0 {
		return fmt.Errorf("qq dislike Retcode=%d msg=%s", *resp.Req0.Data.Retcode, resp.Req0.Data.Msg)
	}
	return nil
}

func (p *QQProvider) ReportPlay(ctx context.Context, trackID string, _ int) error {
	ck := p.cookie()
	if ck == "" {
		return errors.New("qq 未登录，无法上报播放记录")
	}
	ck = p.maybeRefreshCookie(ctx, ck, false)

	songID, err := p.resolveNumericSongID(ctx, ck, trackID)
	if err != nil {
		return err
	}
	err = p.reportPlayRecently(ctx, ck, songID)
	if isQQAuthExpiredErr(err) {
		if refreshed := p.maybeRefreshCookie(ctx, ck, true); refreshed != ck {
			return p.reportPlayRecently(ctx, refreshed, songID)
		}
	}
	return err
}

func (p *QQProvider) reportPlayRecently(ctx context.Context, ck string, songID int64) error {
	const reqKey = "music.musicasset.PlayRecentlyWrite.ReportPlayRecentlyInfo"
	reqBody := map[string]any{
		"comm": p.pcComm(ck),
		reqKey: map[string]any{
			"module": "music.musicasset.PlayRecentlyWrite",
			"method": "ReportPlayRecentlyInfo",
			"param": map[string]any{
				"data": []map[string]any{
					{
						"id":        strconv.FormatInt(songID, 10),
						"lastTime":  time.Now().Unix(),
						"listenCnt": 1,
						"type":      2,
					},
				},
			},
		},
	}
	body, err := p.postMusicuForm(ctx, "https://u6.y.qq.com/cgi-bin/musicu.fcg", ck, reqBody)
	if err != nil {
		return err
	}
	var rawMap map[string]json.RawMessage
	if err := json.Unmarshal(body, &rawMap); err != nil {
		return fmt.Errorf("qq reportPlay parse error: %w", err)
	}
	var inner struct {
		Code int `json:"code"`
		Data struct {
			Ret *int `json:"ret"`
		} `json:"data"`
	}
	if err := json.Unmarshal(rawMap[reqKey], &inner); err != nil {
		return fmt.Errorf("qq reportPlay inner parse error: %w", err)
	}
	if inner.Code == 1000 {
		return errQQAuthExpired
	}
	if inner.Code != 0 {
		return fmt.Errorf("qq reportPlay error: code=%d", inner.Code)
	}
	if inner.Data.Ret != nil && *inner.Data.Ret != 0 {
		return fmt.Errorf("qq reportPlay ret=%d", *inner.Data.Ret)
	}
	return nil
}

func (p *QQProvider) resolveFavoriteDirTID(ctx context.Context, ck string) (int64, error) {
	uin := extractQQUIN(ck)
	p.mu.Lock()
	if p.favDirTID > 0 && p.favDirUin == uin {
		tid := p.favDirTID
		p.mu.Unlock()
		return tid, nil
	}
	p.mu.Unlock()

	const reqKey = "music.musicasset.PlaylistBaseRead.GetPlaylistByUin"
	reqBody := map[string]any{
		"comm": p.pcComm(ck),
		reqKey: map[string]any{
			"module": "music.musicasset.PlaylistBaseRead",
			"method": "GetPlaylistByUin",
			"param":  map[string]any{"uin": uin},
		},
	}
	body, err := p.postMusicuForm(ctx, "https://u6.y.qq.com/cgi-bin/musicu.fcg", ck, reqBody)
	if err != nil {
		return 0, err
	}
	var rawMap map[string]json.RawMessage
	if err := json.Unmarshal(body, &rawMap); err != nil {
		return 0, err
	}
	var inner struct {
		Code int `json:"code"`
		Data struct {
			VPlaylist []struct {
				DirID int   `json:"dirId"`
				TID   int64 `json:"tid"`
			} `json:"v_playlist"`
		} `json:"data"`
	}
	if err := json.Unmarshal(rawMap[reqKey], &inner); err != nil {
		return 0, err
	}
	for _, pl := range inner.Data.VPlaylist {
		if pl.DirID == 201 && pl.TID > 0 {
			p.mu.Lock()
			p.favDirTID = pl.TID
			p.favDirUin = uin
			p.mu.Unlock()
			return pl.TID, nil
		}
	}
	return 0, errors.New("qq 未找到我喜欢歌单 tid (dirId=201)")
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
	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musicu.fcg", ck, reqBody, false)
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

// maybeRefreshCookie silently refreshes QQ Music's musickey (which expires after 3 days)
// using psrf_qqaccess_token / psrf_qqrefresh_token / psrf_qqopenid stored in the cookie.
func (p *QQProvider) maybeRefreshCookie(ctx context.Context, ck string, force bool) string {
	if !force {
		if tsStr := extractCookieValue(ck, "psrf_musickey_createtime"); tsStr != "" {
			if ts, err := strconv.ParseInt(tsStr, 10, 64); err == nil && ts > 0 {
				// Refresh proactively after 48 hours (keyExpiresIn is typically 72 hours / 259200s).
				if time.Now().Unix()-ts < 48*3600 {
					return ck
				}
			}
		} else {
			return ck
		}
	}

	p.mu.Lock()
	defer p.mu.Unlock()

	// Re-check latest stored cookie in case another goroutine already refreshed it.
	latest := p.cookie()
	if latest != "" && latest != ck && !force {
		return latest
	}
	if latest != "" {
		ck = latest
	}

	uinStr := extractQQUIN(ck)
	uin, err := strconv.ParseInt(uinStr, 10, 64)
	if err != nil || uin <= 0 {
		return ck
	}
	refreshToken := extractCookieValue(ck, "psrf_qqrefresh_token")
	if refreshToken == "" {
		refreshToken = extractCookieValue(ck, "refresh_token")
	}
	accessToken := extractCookieValue(ck, "psrf_qqaccess_token")
	openid := extractCookieValue(ck, "psrf_qqopenid")
	if openid == "" {
		openid = extractCookieValue(ck, "openid")
	}
	oldKey := extractQQMusicKey(ck)
	if refreshToken == "" && accessToken == "" {
		return ck
	}

	loginType := extractQQLoginTypeInt(ck)
	reqBody := map[string]any{
		"comm": map[string]any{
			"ct":           11,
			"cv":           14090008,
			"v":            14090008,
			"chid":         "10003505",
			"tmeAppID":     "qqmusic",
			"tmeLoginType": loginType,
			"qq":           uinStr,
			"authst":       oldKey,
			"format":       "json",
		},
		"req_0": map[string]any{
			"module": "music.login.LoginServer",
			"method": "Login",
			"param": map[string]any{
				"musicid":       uin,
				"musickey":      oldKey,
				"refresh_key":   extractCookieValue(ck, "refresh_key"),
				"refresh_token": refreshToken,
				"access_token":  accessToken,
				"openid":        openid,
				"loginMode":     loginType,
			},
		},
	}

	body, err := p.postMusicu(ctx, "https://u.y.qq.com/cgi-bin/musicu.fcg", "", reqBody, false)
	if err != nil {
		return ck
	}
	var resp struct {
		Req0 struct {
			Code int `json:"code"`
			Data struct {
				MusicKey           string `json:"musickey"`
				MusicKeyCreateTime int64  `json:"musickeyCreateTime"`
				RefreshKey         string `json:"refresh_key"`
				RefreshToken       string `json:"refresh_token"`
				AccessToken        string `json:"access_token"`
			} `json:"data"`
		} `json:"req_0"`
	}
	if err := json.Unmarshal(body, &resp); err != nil || resp.Req0.Code != 0 || strings.TrimSpace(resp.Req0.Data.MusicKey) == "" {
		return ck
	}

	newKey := strings.TrimSpace(resp.Req0.Data.MusicKey)
	createTS := resp.Req0.Data.MusicKeyCreateTime
	if createTS <= 0 {
		createTS = time.Now().Unix()
	}
	updates := map[string]string{
		"qqmusic_key":              newKey,
		"qm_keyst":                 newKey,
		"musickey":                 newKey,
		"psrf_musickey_createtime": strconv.FormatInt(createTS, 10),
	}
	if resp.Req0.Data.RefreshKey != "" {
		updates["refresh_key"] = resp.Req0.Data.RefreshKey
	}
	if resp.Req0.Data.RefreshToken != "" {
		updates["refresh_token"] = resp.Req0.Data.RefreshToken
		updates["psrf_qqrefresh_token"] = resp.Req0.Data.RefreshToken
	}
	if resp.Req0.Data.AccessToken != "" {
		updates["psrf_qqaccess_token"] = resp.Req0.Data.AccessToken
	}

	updated := mergeCookieValues(ck, updates)
	_ = p.store.SetCookie(string(SourceQQ), updated)
	return updated
}

var errQQAuthExpired = errors.New("qq 登录态已过期 (code=1000)，请重新扫码登录")

func isQQAuthExpiredErr(err error) bool {
	return errors.Is(err, errQQAuthExpired)
}

func (p *QQProvider) androidComm(ck string) map[string]any {
	uin := extractQQUIN(ck)
	key := extractQQMusicKey(ck)
	return map[string]any{
		"ct":           11,
		"cv":           14090008,
		"v":            14090008,
		"chid":         "10003505",
		"tmeAppID":     "qqmusic",
		"tmeLoginType": strconv.Itoa(extractQQLoginTypeInt(ck)),
		"qq":           uin,
		"authst":       key,
		"format":       "json",
	}
}

func (p *QQProvider) pcComm(ck string) map[string]any {
	uin := extractQQUIN(ck)
	key := extractQQMusicKey(ck)
	sum := md5.Sum([]byte("cifm-" + uin))
	return map[string]any{
		"ct":           "19",
		"cv":           "2276",
		"_channelid":   "20",
		"_os_version":  "6.2.9200-2",
		"patch":        "118",
		"tmeAppID":     "qqmusic",
		"guid":         hex.EncodeToString(sum[:]),
		"uin":          uin,
		"authst":       key,
		"tmeLoginType": extractQQLoginTypeInt(ck),
	}
}

func (p *QQProvider) webComm(ck string) map[string]any {
	uin := extractQQUIN(ck)
	key := extractQQMusicKey(ck)
	gtk := calcQQGTK(key)
	return map[string]any{
		"ct":              24,
		"cv":              4747474,
		"format":          "json",
		"inCharset":       "utf-8",
		"outCharset":      "utf-8",
		"notice":          0,
		"platform":        "yqq.json",
		"needNewCode":     1,
		"uin":             uin,
		"authst":          key,
		"tmeLoginType":    strconv.Itoa(extractQQLoginTypeInt(ck)),
		"g_tk":            gtk,
		"g_tk_new_20200303": gtk,
	}
}

func (p *QQProvider) webkitComm(ck string) map[string]any {
	uin := extractQQUIN(ck)
	key := extractQQMusicKey(ck)
	gtk := calcQQGTK(key)
	return map[string]any{
		"ct":              20,
		"cv":              2276,
		"platform":        "wk_v17",
		"uin":             uin,
		"authst":          key,
		"tmeLoginType":    strconv.Itoa(extractQQLoginTypeInt(ck)),
		"g_tk":            gtk,
		"g_tk_new_20200303": gtk,
		"needNewCode":     1,
		"notice":          0,
		"format":          "json",
	}
}

func (p *QQProvider) postMusicu(ctx context.Context, endpoint, ck string, payload map[string]any, withZZCSign bool) ([]byte, error) {
	rawJSON, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	targetURL := endpoint
	if withZZCSign {
		sep := "?"
		if strings.Contains(targetURL, "?") {
			sep = "&"
		}
		targetURL += sep + "sign=" + qqZZCSign(rawJSON)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, targetURL, bytes.NewReader(rawJSON))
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

func (p *QQProvider) postMusicuForm(ctx context.Context, endpoint, ck string, payload map[string]any) ([]byte, error) {
	rawJSON, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(rawJSON))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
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
		return nil, fmt.Errorf("qq pc musicu http status %d", resp.StatusCode)
	}
	return body, nil
}

func (p *QQProvider) FetchFavorites(ctx context.Context) ([]Track, error) {
	ck := p.cookie()
	if ck == "" {
		return nil, errors.New("qq 未登录")
	}
	ck = p.maybeRefreshCookie(ctx, ck, false)
	client := qq.New(ck)
	pls, err := client.GetUserPlaylists(1, 20)
	if err != nil {
		return nil, err
	}
	pl := pickFavoritePlaylist(pls)
	if pl == nil {
		return nil, errors.New("qq 未找到我喜欢的音乐歌单")
	}
	songs, err := client.GetPlaylistSongs(pl.ID)
	if err != nil {
		return nil, err
	}
	return convertFavoriteSongs(SourceQQ, songs, pl.Name), nil
}

func (p *QQProvider) GetLyrics(_ context.Context, trackID string) (string, error) {
	return qq.New(p.cookie()).GetLyrics(&model.Song{
		Source: string(SourceQQ),
		ID:     trackID,
		Extra:  map[string]string{"songmid": trackID},
	})
}

func extractQQUIN(ck string) string {
	for _, key := range []string{"musicid", "uin", "o_cookie", "p_uin", "wxuin"} {
		val := strings.TrimLeft(extractCookieValue(ck, key), "o0")
		if val != "" {
			return val
		}
	}
	return "0"
}

func extractQQMusicKey(ck string) string {
	for _, key := range []string{"qqmusic_key", "qm_keyst", "musickey"} {
		if val := extractCookieValue(ck, key); val != "" {
			return val
		}
	}
	return ""
}

func extractQQLoginTypeInt(ck string) int {
	if raw := extractCookieValue(ck, "tmeLoginType"); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && (n == 1 || n == 2) {
			return n
		}
	}
	if extractCookieValue(ck, "wxuin") != "" {
		return 1
	}
	return 2
}

func calcQQGTK(s string) int {
	h := 5381
	for i := 0; i < len(s); i++ {
		h += (h << 5) + int(s[i])
	}
	return h & 0x7fffffff
}

func qqZZCSign(body []byte) string {
	sum := sha1.Sum(body)
	hexStr := hex.EncodeToString(sum[:])
	pick := func(indices ...int) string {
		var b strings.Builder
		b.Grow(len(indices))
		for _, idx := range indices {
			b.WriteByte(hexStr[idx])
		}
		return b.String()
	}
	mask := [20]byte{89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179}
	xored := make([]byte, 20)
	for i := 0; i < 20; i++ {
		xored[i] = sum[i] ^ mask[i]
	}
	mid := base64.StdEncoding.EncodeToString(xored)
	mid = strings.NewReplacer("=", "", "+", "", "/", "").Replace(mid)
	mid = strings.ToLower(mid)
	return "zzc" + pick(23, 14, 6, 36, 16, 7, 19) + mid + pick(16, 1, 32, 12, 19, 27, 8, 5)
}

func mergeCookieValues(cookieStr string, updates map[string]string) string {
	order := make([]string, 0, 32)
	vals := make(map[string]string, 32)
	for _, part := range strings.Split(cookieStr, ";") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		kv := strings.SplitN(part, "=", 2)
		if len(kv) != 2 {
			continue
		}
		k := strings.TrimSpace(kv[0])
		if _, exists := vals[k]; !exists {
			order = append(order, k)
		}
		vals[k] = strings.TrimSpace(kv[1])
	}
	for k, v := range updates {
		if _, exists := vals[k]; !exists {
			order = append(order, k)
		}
		vals[k] = v
	}
	out := make([]string, 0, len(order))
	for _, k := range order {
		out = append(out, k+"="+vals[k])
	}
	return strings.Join(out, "; ")
}
