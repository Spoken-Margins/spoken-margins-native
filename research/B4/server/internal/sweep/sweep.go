// Package sweep holds what every cleanup loop in the server shares: an entry it cannot finish is counted
// and skipped, never a reason to stop the rest. One unreadable link folder once stopped the daily links
// sweep at that folder every day, so every link sorting after it kept its content past its 30 days.
//
// A summary names how many entries were skipped and what kind of failure the first one was, never a path:
// a path holds a link id, a club id, an install id or a sender handle, and any of those is a capability or
// a tie to a person. So an Error, or Describe of any error, is safe to log.
package sweep

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
)

// Skips collects the entries a sweep could not finish. The zero value is ready to use.
type Skips struct {
	seen  int
	count int
	first error
}

// Saw counts one entry the sweep looked at, finished or not, so a summary can tell one skip from all.
func (s *Skips) Saw() { s.seen++ }

// Add counts one entry the sweep skipped. A nil error counts nothing.
func (s *Skips) Add(err error) {
	if err == nil {
		return
	}
	s.count++
	if s.first == nil {
		s.first = err
	}
	if s.seen < s.count {
		s.seen = s.count
	}
}

// Count says how many entries were skipped.
func (s *Skips) Count() int { return s.count }

// Err is nil when nothing was skipped, and otherwise an *Error.
func (s *Skips) Err() error {
	if s.count == 0 {
		return nil
	}
	return &Error{Skipped: s.count, Of: s.seen, First: s.first}
}

// Error is what a sweep returns when it went on past entries it could not finish. The count the sweep
// returns beside it is still true for the entries it did finish.
type Error struct {
	Skipped, Of int
	First       error
}

// All is true when the sweep finished none of the entries it looked at: the caller logs that as a failure,
// not as one stuck entry.
func (e *Error) All() bool { return e.Skipped >= e.Of }

func (e *Error) Error() string {
	noun := "entries"
	if e.Of == 1 {
		noun = "entry"
	}
	return fmt.Sprintf("skipped %d of %d %s (first: %s)", e.Skipped, e.Of, noun, kind(e.First))
}

func (e *Error) Unwrap() error { return e.First }

// Describe says what went wrong with no path in it, for the log.
func Describe(err error) string {
	if err == nil {
		return ""
	}
	var e *Error
	if errors.As(err, &e) {
		return e.Error()
	}
	return kind(err)
}

// kind names the failure by its type: the operation and the system's reason for a file error, "malformed
// JSON" for a record that does not parse, and the Go type otherwise. It never prints the error's text,
// which may hold a path or an id.
func kind(err error) string {
	var pe *fs.PathError
	if errors.As(err, &pe) {
		return pe.Op + ": " + pe.Err.Error()
	}
	var le *os.LinkError
	if errors.As(err, &le) {
		return le.Op + ": " + le.Err.Error()
	}
	var syn *json.SyntaxError
	var typ *json.UnmarshalTypeError
	if errors.As(err, &syn) || errors.As(err, &typ) {
		return "malformed JSON"
	}
	for inner := errors.Unwrap(err); inner != nil; inner = errors.Unwrap(err) {
		err = inner
	}
	return fmt.Sprintf("%T", err)
}
