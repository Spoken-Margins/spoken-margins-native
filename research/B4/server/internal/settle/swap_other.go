//go:build !(linux && (amd64 || arm64))

package settle

import (
	"errors"
	"os"
)

// swap is two renames where the system can't exchange folders (a development machine; the server runs on
// Linux). The record is absent between them, and Recover puts it back if the process stops there.
func swap(next, record, old string) (string, error) {
	if err := os.Rename(record, old); err != nil {
		return "", err
	}
	if err := os.Rename(next, record); err != nil {
		return "", errors.Join(err, os.Rename(old, record))
	}
	return old, nil
}
