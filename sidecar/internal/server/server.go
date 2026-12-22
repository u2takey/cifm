package server

import (
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/u2takey/cifm/sidecar/internal/provider"
	"github.com/u2takey/cifm/sidecar/internal/sodasigner"
	"github.com/u2takey/cifm/sidecar/internal/store"
)

type favCacheEntry struct {
	tracks    []provider.Track
	expiresAt time.Time
}

type Server struct {
	store     *store.Store
	signer    *sodasigner.Signer
	providers map[provider.Source]provider.Provider
	soda      *provider.SodaProvider
	mux       *http.ServeMux

	favMu    sync.Mutex
	favCache map[provider.Source]favCacheEntry
}

func New(st *store.Store, signer *sodasigner.Signer, internalBaseURL string) *Server {
	ne := provider.NewNeteaseProvider(st)
	qqp := provider.NewQQProvider(st)
	sp := provider.NewSodaProvider(st, signer, strings.TrimRight(internalBaseURL, "/")+"/internal/soda/sign")

	s := &Server{
		store:  st,
		signer: signer,
		soda:   sp,
		providers: map[provider.Source]provider.Provider{
			provider.SourceNetease: ne,
			provider.SourceQQ:      qqp,
			provider.SourceSoda:    sp,
		},
		mux:      http.NewServeMux(),
		favCache: make(map[provider.Source]favCacheEntry),
	}
	s.registerRoutes()
	return s
}

func (s *Server) Handler() http.Handler { return s.mux }

func (s *Server) registerRoutes() {
	if s.signer != nil {
		s.signer.RegisterInternalHandlers(s.mux)
	}

	s.mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"ok": true, "service": "cifm-sidecar"})
	})

	s.mux.HandleFunc("GET /api/v1/providers/status", s.handleStatus)
	s.mux.HandleFunc("GET /api/v1/favorites", s.handleAggregatedFavorites)
	s.mux.HandleFunc("POST /api/v1/providers/{source}/cookie", s.handleSetCookie)
	s.mux.HandleFunc("POST /api/v1/providers/{source}/login/qr", s.handleCreateQR)
	s.mux.HandleFunc("GET /api/v1/providers/{source}/login/qr/{key}", s.handleCheckQR)
	s.mux.HandleFunc("GET /api/v1/providers/{source}/feed", s.handleFeed)
	s.mux.HandleFunc("GET /api/v1/providers/{source}/stream/{id}", s.handleStream)
	s.mux.HandleFunc("GET /api/v1/providers/{source}/lyrics/{id}", s.handleLyrics)
	s.mux.HandleFunc("GET /api/v1/providers/soda/audio/{id}", s.handleSodaAudio)
	s.mux.HandleFunc("POST /api/v1/providers/{source}/feedback", s.handleFeedback)
	s.mux.HandleFunc("POST /api/v1/providers/{source}/scrobble", s.handleScrobble)
	s.mux.HandleFunc("GET /api/v1/providers/{source}/search", s.handleSearch)
}

func (s *Server) getProvider(w http.ResponseWriter, r *http.Request) (provider.Provider, bool) {
	src := provider.Source(strings.ToLower(strings.TrimSpace(r.PathValue("source"))))
	p, ok := s.providers[src]
	if !ok {
		writeError(w, http.StatusNotFound, "unknown provider: "+string(src))
		return nil, false
	}
	return p, true
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	order := []provider.Source{provider.SourceNetease, provider.SourceQQ, provider.SourceSoda}
	statuses := make([]provider.ProviderStatus, len(order))
	var wg sync.WaitGroup
	for i, src := range order {
		wg.Add(1)
		go func(idx int, p provider.Provider) {
			defer wg.Done()
			statuses[idx] = p.Status(r.Context())
		}(i, s.providers[src])
	}
	wg.Wait()
	writeJSON(w, http.StatusOK, map[string]any{"providers": statuses})
}

func (s *Server) handleSetCookie(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req struct {
		Cookie string `json:"cookie"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json: "+err.Error())
		return
	}
	if err := s.store.SetCookie(string(p.Source()), req.Cookie); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.invalidateFavCache(p.Source())
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":     true,
		"status": p.Status(r.Context()),
	})
}

func (s *Server) handleCreateQR(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	loginType := strings.TrimSpace(r.URL.Query().Get("type"))
	sess, err := p.CreateQRLogin(r.Context(), loginType)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, sess)
}

func (s *Server) handleCheckQR(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	key := strings.TrimSpace(r.PathValue("key"))
	loginType := strings.TrimSpace(r.URL.Query().Get("type"))
	res, err := p.CheckQRLogin(r.Context(), loginType, key)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleFeed(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	mode := strings.TrimSpace(r.URL.Query().Get("mode"))
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	if limit > 50 {
		limit = 50
	}
	tracks, err := p.FetchFeed(r.Context(), mode, limit)
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"source": p.Source(),
		"count":  len(tracks),
		"tracks": tracks,
	})
}

func (s *Server) handleStream(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	trackID := strings.TrimSpace(r.PathValue("id"))
	quality := strings.TrimSpace(r.URL.Query().Get("quality"))
	info, err := p.GetStream(r.Context(), trackID, quality)
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, info)
}

func (s *Server) handleLyrics(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	trackID := strings.TrimSpace(r.PathValue("id"))
	lrc, err := p.GetLyrics(r.Context(), trackID)
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"source":   p.Source(),
		"track_id": trackID,
		"lyrics":   lrc,
	})
}

func (s *Server) handleSodaAudio(w http.ResponseWriter, r *http.Request) {
	trackID := strings.TrimSpace(r.PathValue("id"))
	quality := strings.TrimSpace(r.URL.Query().Get("quality"))
	if err := s.soda.ServeDecryptedAudio(r.Context(), trackID, quality, w, r); err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
	}
}

func (s *Server) handleFeedback(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req struct {
		TrackID string                  `json:"track_id"`
		Action  provider.FeedbackAction `json:"action"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json: "+err.Error())
		return
	}
	if strings.TrimSpace(req.TrackID) == "" {
		writeError(w, http.StatusBadRequest, "track_id is required")
		return
	}
	if err := p.SendFeedback(r.Context(), req.TrackID, req.Action); err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	if req.Action == provider.ActionLike || req.Action == provider.ActionUnlike {
		s.invalidateFavCache(p.Source())
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":       true,
		"source":   p.Source(),
		"track_id": req.TrackID,
		"action":   req.Action,
	})
}

func (s *Server) handleScrobble(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	var req struct {
		TrackID   string `json:"track_id"`
		PlayedSec int    `json:"played_sec"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json: "+err.Error())
		return
	}
	if strings.TrimSpace(req.TrackID) == "" {
		writeError(w, http.StatusBadRequest, "track_id is required")
		return
	}
	if err := p.ReportPlay(r.Context(), req.TrackID, req.PlayedSec); err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":         true,
		"source":     p.Source(),
		"track_id":   req.TrackID,
		"played_sec": req.PlayedSec,
	})
}

func (s *Server) handleSearch(w http.ResponseWriter, r *http.Request) {
	p, ok := s.getProvider(w, r)
	if !ok {
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" {
		writeError(w, http.StatusBadRequest, "q is required")
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	if limit <= 0 {
		limit = 10
	} else if limit > 30 {
		limit = 30
	}
	tracks, err := p.Search(r.Context(), q, limit)
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"source": p.Source(),
		"count":  len(tracks),
		"tracks": tracks,
	})
}

func (s *Server) invalidateFavCache(src provider.Source) {
	s.favMu.Lock()
	delete(s.favCache, src)
	s.favMu.Unlock()
}

func (s *Server) handleAggregatedFavorites(w http.ResponseWriter, r *http.Request) {
	refresh := r.URL.Query().Get("refresh") == "1" || strings.EqualFold(r.URL.Query().Get("refresh"), "true")

	defaultOrder := []provider.Source{provider.SourceNetease, provider.SourceQQ, provider.SourceSoda}
	var sources []provider.Source
	if raw := strings.TrimSpace(r.URL.Query().Get("sources")); raw != "" {
		for _, part := range strings.Split(raw, ",") {
			src := provider.Source(strings.ToLower(strings.TrimSpace(part)))
			if _, ok := s.providers[src]; ok {
				sources = append(sources, src)
			}
		}
	}
	if len(sources) == 0 {
		sources = defaultOrder
	}

	type fetchRes struct {
		src    provider.Source
		tracks []provider.Track
		err    error
	}
	results := make([]fetchRes, len(sources))
	var wg sync.WaitGroup

	for i, src := range sources {
		if s.store.GetCookie(string(src)) == "" {
			continue
		}
		wg.Add(1)
		go func(idx int, src provider.Source, p provider.Provider) {
			defer wg.Done()
			if !refresh {
				s.favMu.Lock()
				cached, ok := s.favCache[src]
				s.favMu.Unlock()
				if ok && time.Now().Before(cached.expiresAt) {
					results[idx] = fetchRes{src: src, tracks: cached.tracks}
					return
				}
			}
			tracks, err := p.FetchFavorites(r.Context())
			if err == nil {
				s.favMu.Lock()
				s.favCache[src] = favCacheEntry{
					tracks:    tracks,
					expiresAt: time.Now().Add(5 * time.Minute),
				}
				s.favMu.Unlock()
			}
			results[idx] = fetchRes{src: src, tracks: tracks, err: err}
		}(i, src, s.providers[src])
	}
	wg.Wait()

	counts := make(map[string]int, len(sources))
	errMap := make(map[string]string)
	var allTracks []provider.Track

	// Interleave tracks across sources so the flattened list starts evenly mixed even before shuffling.
	maxLen := 0
	for _, res := range results {
		if res.src == "" {
			continue
		}
		if res.err != nil {
			errMap[string(res.src)] = res.err.Error()
			continue
		}
		counts[string(res.src)] = len(res.tracks)
		if len(res.tracks) > maxLen {
			maxLen = len(res.tracks)
		}
	}
	for row := 0; row < maxLen; row++ {
		for _, res := range results {
			if res.err == nil && row < len(res.tracks) {
				allTracks = append(allTracks, res.tracks[row])
			}
		}
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"total":  len(allTracks),
		"counts": counts,
		"errors": errMap,
		"tracks": allTracks,
	})
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]any{
		"ok":    false,
		"error": message,
	})
}
