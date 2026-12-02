package main

import (
	"database/sql"
	"fmt"
	"net/url"
	"os"
	"path/filepath"

	_ "github.com/mattn/go-sqlite3"
)

// VACUUM INTO reads a consistent SQLite snapshot, including committed WAL pages.
func snapshot(source, target string) error {
	if !filepath.IsAbs(source) || !filepath.IsAbs(target) {
		return fmt.Errorf("source and target must be absolute paths")
	}
	if _, err := os.Lstat(target); !os.IsNotExist(err) {
		return fmt.Errorf("snapshot target already exists or cannot be checked")
	}
	u := url.URL{Scheme: "file", Path: source, RawQuery: "mode=ro&_busy_timeout=8000"}
	db, err := sql.Open("sqlite3", u.String())
	if err != nil {
		return err
	}
	defer db.Close()
	if _, err := db.Exec("VACUUM INTO ?", target); err != nil {
		_ = os.Remove(target)
		return err
	}
	return os.Chmod(target, 0o600)
}

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "usage: lanbridge-db-snapshot SOURCE DESTINATION")
		os.Exit(2)
	}
	if err := snapshot(os.Args[1], os.Args[2]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
