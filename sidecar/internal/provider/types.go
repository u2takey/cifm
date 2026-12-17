package provider

import "context"

// Source identifies one of the three supported streaming platforms.
type Source string

const (
	SourceNetease Source = "netease"
	SourceQQ      Source = "qq"
	SourceSoda    Source = "soda"
)

// FeedbackAction represents a user action synced back to the upstream platform.
type FeedbackAction string

const (
	ActionLike    FeedbackAction = "like"
	ActionUnlike  FeedbackAction = "unlike"
	ActionDislike FeedbackAction = "dislike"
)

// Track is the normalized track model returned to the Swift client.
type Track struct {
	Source      Source            `json:"source"`
	ID          string            `json:"id"`
	Name        string            `json:"name"`
	Artist      string            `json:"artist"`
	ArtistID    string            `json:"artist_id,omitempty"`
	Album       string            `json:"album,omitempty"`
	DurationSec int               `json:"duration_sec"`
	CoverURL    string            `json:"cover_url,omitempty"`
	Link        string            `json:"link,omitempty"`
	IsVIP       bool              `json:"is_vip,omitempty"`
	Extra       map[string]string `json:"extra,omitempty"`
}

// StreamInfo describes a playable audio stream for a track.
type StreamInfo struct {
	Source         Source  `json:"source"`
	TrackID        string  `json:"track_id"`
	URL            string  `json:"url"`
	Format         string  `json:"format,omitempty"`
	Quality        string  `json:"quality,omitempty"`
	Bitrate        int     `json:"bitrate,omitempty"`
	DurationSec    float64 `json:"duration_sec,omitempty"`
	IsPreview      bool    `json:"is_preview"`
	NeedsDecrypt   bool    `json:"needs_decrypt,omitempty"`
	ProxyAudioPath string  `json:"proxy_audio_path,omitempty"`
}

// ProviderStatus reports login/health state for a platform.
type ProviderStatus struct {
	Source         Source `json:"source"`
	LoggedIn       bool   `json:"logged_in"`
	IsVIP          bool   `json:"is_vip"`
	QRLoginSupport bool   `json:"qr_login_support"`
	SignerReady    bool   `json:"signer_ready,omitempty"`
	Detail         string `json:"detail,omitempty"`
}

// QRSession is returned when starting a QR code login flow.
type QRSession struct {
	Source    Source `json:"source"`
	LoginType string `json:"login_type,omitempty"`
	Key       string `json:"key"`
	QRURL     string `json:"qr_url,omitempty"`
	QRImage   string `json:"qr_image,omitempty"`
}

// QRResult is returned when polling a QR code login flow.
type QRResult struct {
	Status  string `json:"status"` // waiting | scanned | confirmed | expired | error
	Message string `json:"message,omitempty"`
	Cookie  string `json:"-"`
}

// Provider defines the unified contract every music platform implements.
type Provider interface {
	Source() Source
	Status(ctx context.Context) ProviderStatus
	CreateQRLogin(ctx context.Context, loginType string) (*QRSession, error)
	CheckQRLogin(ctx context.Context, loginType, key string) (*QRResult, error)
	FetchFeed(ctx context.Context, mode string, limit int) ([]Track, error)
	GetStream(ctx context.Context, trackID string, quality string) (*StreamInfo, error)
	GetLyrics(ctx context.Context, trackID string) (string, error)
	SendFeedback(ctx context.Context, trackID string, action FeedbackAction) error
	Search(ctx context.Context, keyword string, limit int) ([]Track, error)
}
