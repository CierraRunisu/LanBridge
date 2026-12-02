package xray

import (
	"os"
	"path/filepath"
	"strconv"
)

func lanBridgeRuntimeBinary() string {
	if path := os.Getenv("LANBRIDGE_3X_CORE"); filepath.IsAbs(path) {
		return path
	}
	return GetBinaryPath()
}

func reportLanBridgePID(pid int) error {
	path := os.Getenv("LANBRIDGE_3X_PID")
	if !filepath.IsAbs(path) {
		return nil
	}
	return writeFileAtomic(path, []byte(strconv.Itoa(pid)+"\n"), 0o600)
}
