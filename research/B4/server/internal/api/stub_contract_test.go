package api_test

import (
	"bytes"
	"encoding/json"
	"os"
	"reflect"
	"regexp"
	"strings"
	"testing"
	"time"

	"spokenmargins.dev/bridge/internal/clubs"
	"spokenmargins.dev/bridge/internal/config"
)

// The web tests open links against a stand-in (Web/e2e/link-stub-server.ts), not this server (#7264). Every
// reply the stand-in can give is written once, in contracts/fixtures/link-stub-replies.json, and each one is
// provoked here from the real handlers. A difference in status, error code, type, body or preflight header
// fails, and so does a row nothing here can provoke.

type stubReply struct {
	Status  int               `json:"status"`
	Error   string            `json:"error"`
	Type    string            `json:"type"`
	Body    map[string]any    `json:"body"`
	Headers map[string]string `json:"headers"`
}

const stubWebOrigin = "https://app.example.com"

// The link is live for 30 days and its reply box for a week more.
const pastTheLink = 31 * 24 * time.Hour

// boxedLink is a server with one link that has a reply box, as the phone makes it.
func boxedLink(t *testing.T) (*clubHarness, replyVector, string) {
	t.Helper()
	c := newReplyHarness(t, stubWebOrigin)
	v := loadReplyVector(t)
	id, _ := c.uploaded(vectorHeaders(v))
	return c, v, id
}

func (c *clubHarness) answerBox(v replyVector, body []byte, proof string) reply {
	return c.req("POST", postsPath(v.ID), body, proof, stubWebOrigin, nil)
}

// provoke returns, for one row, every real reply the row stands for.
var provoke = map[string]func(t *testing.T) []reply{
	"preview.ok": fetchOK("preview"),
	"packet.ok":  fetchOK("packet"),
	"reply.ok":   fetchOK("reply"),
	"reply.none": func(t *testing.T) []reply {
		c := newReplyHarness(t, stubWebOrigin)
		id, _ := c.uploaded(nil)
		return []reply{c.req("GET", "/l/"+id+"/reply", nil, "", stubWebOrigin, nil)}
	},
	"fetch.not_found": fetches(func(c *clubHarness, id *string) { *id = strings.Repeat("0", len(*id)) }),
	"fetch.expired":   fetches(func(c *clubHarness, _ *string) { c.clock.Advance(pastTheLink) }),
	"fetch.disabled":  fetches(func(c *clubHarness, _ *string) { c.setSwitch(config.ServiceLinks, false) }),
	"method": func(t *testing.T) []reply {
		c, _, id := boxedLink(t)
		return []reply{c.req("POST", "/l/"+id+"/packet", nil, "", stubWebOrigin, nil)}
	},
	"opened.kept": func(t *testing.T) []reply {
		c, _, id := boxedLink(t)
		return []reply{c.req("POST", "/l/"+id+"/opened", []byte(strings.Repeat("a", 64)), "", stubWebOrigin, nil)}
	},
	"post.preflight": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		return []reply{c.req("OPTIONS", postsPath(v.ID), nil, "", stubWebOrigin, map[string]string{
			"Access-Control-Request-Method": "POST", "Access-Control-Request-Headers": "authorization,content-type"})}
	},
	"post.taken": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)}
	},
	"post.bad_packet": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		return []reply{c.answerBox(v, []byte("not a sealed answer, just some words"), v.PostProof)}
	},
	"post.not_found": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), strings.Repeat("0", 64))}
	},
	"post.club_full": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		c.srv.ClubWritesPerIPPerHour = clubs.ReplyMaxPosts + 10
		answer := mustB64(t, v.Answer.SealedBase64)
		var last reply
		// One more distinct answer than a box holds.
		for i := 0; i <= clubs.ReplyMaxPosts; i++ {
			last = c.answerBox(v, append(bytes.Clone(answer), byte(i), byte(i>>8)), v.PostProof)
		}
		return []reply{last}
	},
	"post.expired_or_removed": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		c.clock.Advance(pastTheLink)
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)}
	},
	"post.too_large": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		return []reply{c.answerBox(v, make([]byte, clubs.ReplyMaxPostBytes+1), v.PostProof)}
	},
	"post.rate_limited": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		c.srv.ClubWritesPerIPPerHour = 1
		c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)}
	},
	"post.busy": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		c.srv.SpoolDir = c.stateDir + "/no-such-folder"
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)}
	},
	"post.disabled": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		c.setSwitch(config.ServiceReplies, false)
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)}
	},
	"post.full": func(t *testing.T) []reply {
		c, v, _ := boxedLink(t)
		c.srv.Clubs.Limits = clubs.Limits{MaxReplyTotalBytes: 1}
		return []reply{c.answerBox(v, mustB64(t, v.Answer.SealedBase64), v.PostProof)}
	},
}

func fetchOK(part string) func(t *testing.T) []reply {
	return func(t *testing.T) []reply {
		c, _, id := boxedLink(t)
		return []reply{c.req("GET", "/l/"+id+"/"+part, nil, "", stubWebOrigin, nil)}
	}
}

// fetches asks for all three sealed parts after `change`.
func fetches(change func(c *clubHarness, id *string)) func(t *testing.T) []reply {
	return func(t *testing.T) []reply {
		c, _, id := boxedLink(t)
		change(c, &id)
		var out []reply
		for _, part := range []string{"preview", "packet", "reply"} {
			out = append(out, c.req("GET", "/l/"+id+"/"+part, nil, "", stubWebOrigin, nil))
		}
		return out
	}
}

func stubReplies(t *testing.T) map[string]stubReply {
	t.Helper()
	data, err := os.ReadFile("../../../contracts/fixtures/link-stub-replies.json")
	if err != nil {
		t.Fatal(err)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		t.Fatal(err)
	}
	delete(raw, "_comment")
	out := map[string]stubReply{}
	for name, row := range raw {
		d := json.NewDecoder(bytes.NewReader(row))
		d.DisallowUnknownFields()
		var r stubReply
		if err := d.Decode(&r); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		out[name] = r
	}
	return out
}

func TestTheWebTestsStandInAnswersAsTheRealServerDoes(t *testing.T) {
	rows := stubReplies(t)
	for name := range provoke {
		if _, ok := rows[name]; !ok {
			t.Errorf("%s is provoked here but is not in link-stub-replies.json", name)
		}
	}
	for name, want := range rows {
		t.Run(name, func(t *testing.T) {
			real, ok := provoke[name]
			if !ok {
				t.Fatalf("%s: nothing here provokes this reply from the real server; add it to provoke", name)
			}
			for _, got := range real(t) {
				if got.code != want.Status {
					t.Errorf("status: stand-in %d, real server %d %.200s", want.Status, got.code, got.body)
					continue
				}
				var body map[string]any
				isJSON := json.Unmarshal(got.body, &body) == nil
				if code, _ := body["error"].(string); want.Status != 405 && code != want.Error {
					t.Errorf("error code: stand-in %q, real server %q", want.Error, code)
				}
				if want.Body != nil && (!isJSON || !reflect.DeepEqual(body, want.Body)) {
					t.Errorf("body: stand-in %v, real server %.200s", want.Body, got.body)
				}
				if want.Type != "" && got.hdr.Get("Content-Type") != want.Type {
					t.Errorf("type: stand-in %q, real server %q", want.Type, got.hdr.Get("Content-Type"))
				}
				for header, value := range want.Headers {
					if got.hdr.Get(header) != value {
						t.Errorf("%s: stand-in %q, real server %q", header, value, got.hdr.Get(header))
					}
				}
			}
		})
	}
}

// A status or an error code written into the stand-in itself would never be compared.
func TestTheStandInWritesNoReplyOfItsOwn(t *testing.T) {
	data, err := os.ReadFile("../../../../../Web/e2e/link-stub-server.ts")
	if err != nil {
		t.Fatal(err)
	}
	code := regexp.MustCompile(`(?s)/\*.*?\*/`).ReplaceAll(data, nil)
	code = regexp.MustCompile(`(?m)^\s*//.*$`).ReplaceAll(code, nil)
	own := regexp.MustCompile(`(?:writeHead\(|json\(res,|status:|statusCode\s*=)\s*(?:201|[345]\d\d)\b|\berror:\s*['"\x60]`)
	if found := own.FindAll(code, -1); found != nil {
		t.Errorf("link-stub-server.ts writes its own reply %q; take it from link-stub-replies.json with answer()", found)
	}
	if !bytes.Contains(code, []byte("link-stub-replies.json")) {
		t.Error("link-stub-server.ts no longer reads link-stub-replies.json")
	}
}
