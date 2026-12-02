package service

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

// Merge before computing the hot diff. Both cold starts and routing refreshes
// must see the same configuration and the same reserved tags.
func mergeLanBridgeConfig(cfg *xray.Config) (*xray.Config, error) {
	helper := os.Getenv("LANBRIDGE_3X_CONFIG")
	if helper == "" {
		return cfg, nil
	}
	if !filepath.IsAbs(helper) {
		return nil, fmt.Errorf("LanBridge configuration helper must be an absolute path")
	}
	template, err := json.Marshal(cfg)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	command := exec.CommandContext(ctx, helper)
	command.Stdin = bytes.NewReader(template)
	var messages bytes.Buffer
	command.Stderr = &messages
	result, err := command.Output()
	if err != nil {
		return nil, fmt.Errorf("LanBridge configuration merge failed: %w: %s", err, messages.String())
	}
	var merged xray.Config
	if err := json.Unmarshal(result, &merged); err != nil {
		return nil, fmt.Errorf("invalid LanBridge configuration output: %w", err)
	}
	return &merged, nil
}
