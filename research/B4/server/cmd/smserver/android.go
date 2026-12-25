package main

import (
	"errors"
	"fmt"
	"os"
	"strings"

	"spokenmargins.dev/bridge/internal/api"
	"spokenmargins.dev/bridge/internal/playintegrity"
)

// setupPlayIntegrity turns Android installs on when the service account key and the app's signing certificate
// are both given. With neither, Android registration answers 503.
func setupPlayIntegrity(keyPath, packageName, fingerprints string) (api.IntegrityVerifier, error) {
	if keyPath == "" && fingerprints == "" {
		return nil, nil
	}
	if keyPath == "" || fingerprints == "" {
		return nil, errors.New("android: -android-service-account and -android-cert-sha256 go together")
	}
	data, err := os.ReadFile(keyPath)
	if err != nil {
		return nil, fmt.Errorf("android: %w", err)
	}
	client, err := playintegrity.New(data, packageName, strings.Split(fingerprints, ","))
	if err != nil {
		return nil, err
	}
	return client, nil
}
