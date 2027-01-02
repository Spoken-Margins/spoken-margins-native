//go:build linux && (amd64 || arm64)

package settle

import (
	"os"
	"runtime"
	"syscall"
	"unsafe"
)

// renameExchange is renameat2's RENAME_EXCHANGE: the two names trade places in one step.
const renameExchange = 2

// atCWD is AT_FDCWD.
var atCWD = -100

// swap puts the folder next in record's place in one step, so the record is never absent: not for another
// process, nor for a server build that starts after this one was stopped. It returns where the old folder is.
func swap(next, record, _ string) (string, error) {
	// The syscall package was frozen before renameat2, so its number is written here.
	number := uintptr(316)
	if runtime.GOARCH == "arm64" {
		number = 276
	}
	from, err := syscall.BytePtrFromString(next)
	if err != nil {
		return "", err
	}
	to, err := syscall.BytePtrFromString(record)
	if err != nil {
		return "", err
	}
	_, _, errno := syscall.Syscall6(number, uintptr(atCWD), uintptr(unsafe.Pointer(from)),
		uintptr(atCWD), uintptr(unsafe.Pointer(to)), renameExchange, 0)
	if errno != 0 {
		return "", &os.LinkError{Op: "exchange", Old: next, New: record, Err: errno}
	}
	return next, nil
}
