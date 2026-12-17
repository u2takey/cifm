package main

import (
	"context"
	"flag"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"github.com/u2takey/cifm/sidecar/internal/server"
	"github.com/u2takey/cifm/sidecar/internal/sodasigner"
	"github.com/u2takey/cifm/sidecar/internal/store"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:18321", "HTTP listen address")
	dataDir := flag.String("data", "./data", "directory for cookies and device identity")
	flag.Parse()

	st, err := store.New(filepath.Join(*dataDir, "cookies.json"))
	if err != nil {
		log.Fatalf("init store: %v", err)
	}

	signer, err := sodasigner.New(sodasigner.Config{
		IdentityFile: filepath.Join(*dataDir, "soda-identity.json"),
	})
	if err != nil {
		log.Fatalf("init soda signer: %v", err)
	}
	defer signer.Close()

	rtPath, bdmsPath := signer.Paths()
	if signer.Available() {
		log.Printf("soda bdms signer ready (runtime=%s, bdms=%s, device_id=%s)", rtPath, bdmsPath, signer.Identity().DeviceID)
	} else {
		log.Printf("soda bdms signer unavailable (runtime=%q, bdms=%q)", rtPath, bdmsPath)
	}

	internalBaseURL := "http://" + *addr
	srv := server.New(st, signer, internalBaseURL)

	httpServer := &http.Server{
		Addr:              *addr,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
		<-sigCh
		log.Printf("shutting down cifm-sidecar...")
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpServer.Shutdown(ctx)
	}()

	log.Printf("cifm-sidecar listening on http://%s", *addr)
	if err := httpServer.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("http server error: %v", err)
	}
}
