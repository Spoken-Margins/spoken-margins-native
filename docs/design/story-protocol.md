# Story protocol: keys, sealing and the server's story box (#851)

Status: **built, switched off by default.** This is PR A of #851: the wire format, the Go server's story box, the phone's sealing in SessionKit, and the web's opener. The app screens and the browser seat's page are PR B. The owner approved the security design on 2026-12-11 (`docs/decisions.md`). This file is how it is built. The Design comment on #851 holds the screens.

A story is a box like a club's (`club-mailbox.md`), with three differences:

1. **Seats.** A club has one shared key and no member list. A story has seats: one per follower the poster let in, each with its own public key and a pass that changes on every fetch.
2. **Signatures.** Only the poster's phone can add a seat, post an item or hand out keys. The server checks an Ed25519 signature on each of those, so it cannot add a follower itself.
3. **A cap the server enforces.** The server stores each story's seat limit (5 free; 25 or 100 after a one-time unlock it verifies with Apple) and refuses joins, seats and key copies past it.

The server never holds a key, a name or a Margin. It stores sealed bytes, public keys, hashes and counts, and times only to the hour.

## 1. Notation

- `H` is SHA-256. `HKDF(k, info, n)` is HKDF-SHA-256 over `k` with an empty salt.
- `B64` is base64url with no padding. Hex is lowercase.
- `u64(n)` is 8 bytes, big-endian.
- A **frame** is the share link's sealing: `header ‖ nonce (12) ‖ ciphertext ‖ tag (16)`. The header is `"SMLINK" ‖ 0x01 ‖ part`, and the cipher is AES-256-GCM. The stories add three parts:

| part | what it seals | key | additional data after the header |
| ---- | ------------- | --- | -------------------------------- |
| 5 | an item: one ordinary `.spokenmargins` packet | the item key | story id (16) ‖ item id (16) |
| 6 | the item key (32 bytes) | `HKDF(S, "sm-story-wrap-v1", 32)` | story id ‖ item id ‖ `u64(epoch)` |
| 7 | a join note (JSON: name, browser or app) | the invite's join key | story id ‖ invite id (16) |

## 2. Keys

- **The poster's key** is an Ed25519 key pair. On the phone it lives in iCloud Keychain. The **story id** is the first 16 bytes of `H("sm-story-id-v1" ‖ public key)`, written as 32 hex digits. Anyone holding the public key can check the id, and an invite link's id pins the key a follower trusts.
- **A follower's key** is an X25519 key pair made on the follower's own phone, or in the browser for a browser seat. Its private half never leaves that device.
- **The story key `S`** is 32 random bytes made on the poster's phone. Each one has an **epoch**, a number that only goes up. The poster makes a new `S` every story day and on every removal.
- **An item key** is 32 random bytes per item, wrapped under the story key of the epoch it was posted in (part 6).

## 3. Signed statements

The poster's phone signs a statement for every change only the poster may make. A statement's bytes are:

```
utf8(label) ‖ 0x00 ‖ for each field: u32be(field length) ‖ field
```

The signature is Ed25519 over those bytes. The JSON on the wire carries the fields, and the server rebuilds the bytes itself, so there is no canonical-JSON problem.

| label | fields, in order |
| ----- | ---------------- |
| `sm-story-create-v1` | story id, poster public key |
| `sm-story-invite-v1` | story id, invite id, `H(invite proof)`, `u64(expiry hour)` |
| `sm-story-seat-v1` | story id, seat id (16), invite id, follower public key (32) |
| `sm-story-decline-v1` | story id, invite id |
| `sm-story-keys-v1` | story id, `u64(epoch)`, then for each copy sorted by seat id: seat id, copy |
| `sm-story-item-v1` | story id, item id (16), `u64(epoch)`, `H(wrapped key)`, `H(body)` |
| `sm-story-remove-v1` | story id, seat id |
| `sm-story-read-v1` | story id, `u64(unix minute)` |

An **hour** is Unix seconds divided by 3600. A **minute** is Unix seconds divided by 60. The server accepts a read statement only within 10 minutes of its own clock.

## 4. Invites and joining

1. The poster makes a random 32-byte invite secret `I`. From it come three values:
   - the invite id, `HKDF(I, "sm-story-invite-id-v1", 16)`;
   - the invite proof, `HKDF(I, "sm-story-invite-proof-v1", 32)`;
   - the join key, `HKDF(I, "sm-story-join-v1", 32)`.

   The poster uploads a signed invite with `H(proof)` and an expiry 24 hours ahead.
2. The link is `https://<host>/s/<story id>#<B64(I)>`. Only the `#` part carries the secret, and a browser never sends it.
3. The follower's device opens the link and checks that the id in the path is a story id. It then makes its X25519 key and a random first pass `p0`, and sends a join:
   - the invite id;
   - the proof;
   - its public key;
   - `H(p0)`;
   - a join note sealed as part 7. The note holds the name the follower typed and whether this is a browser.

   The server checks the proof against the invite's hash. The invite then holds that one ask and takes no other (**one seat per invite, once**).
4. The poster's phone reads its requests with a signed read statement. It opens each note with the join key of its own invite, and shows "Ben wants to follow your story" with **Allow** and **Decline**.
5. **Allow** signs a seat statement for that invite and that public key. The server checks that the invite has an ask from exactly that key, that it has not expired, and that the story has room. The seat then takes the ask's pass hash, and the invite is spent. **Decline** signs a decline statement, and the ask is dropped and the invite spent. A spent invite stays marked until its expiry hour, so replaying the poster's invite statement cannot open it again; after that hour the server refuses the statement as expired.

A request lasts 24 hours from the ask. An invite with no ask lasts until its expiry hour.

## 5. Keys, items and removal

- **Key copies.** For each current seat, the poster seals `S` with HPKE (RFC 9180, base mode):
  - The suite is DHKEM(X25519, HKDF-SHA256), HKDF-SHA256 and AES-256-GCM (ids `0x0020`, `0x0001`, `0x0002`). AES-GCM rather than ChaCha20 because WebCrypto has AES-GCM, so a browser seat needs no extra library.
  - The info is `"sm-story-key-v1" ‖ story id ‖ seat id ‖ u64(epoch)`, and the additional data is empty.
  - A copy is `enc (32) ‖ ciphertext (48)`, the single-shot layout Go's `hpke.Seal` returns.
  - The signed key set covers every copy.
  - The server refuses a key set that names a seat that isn't current or doesn't move the epoch up. Seats are held to the limit when they are made, so a key set is not capped again: after a refund lowers the limit, the poster can still seal for every follower already seated.
  - A follower receives whole key sets, so it can check the poster's signature over them. It therefore learns the other seat ids and how many followers there are, though not who they are.
- **Items.**
  - The poster seals the packet under a fresh item key (part 5).
  - It wraps the item key under the current epoch's `S` (part 6).
  - It signs the item statement.
  - The server keeps the item for 24 hours from the hour it arrived, then deletes it and its fetch counts.
- **Removal.**
  - The poster signs a remove statement, and the server deletes the seat with its pass. Old key sets keep the removed seat's copy: the poster signed each set whole, and cutting a copy out would break the signature for everyone still seated. The removed seat can no longer fetch them.
  - The phone then makes a new `S` at a higher epoch and uploads a key set without that seat.
  - Every later item is wrapped under the new `S`. A removed follower holds only old story keys and has no seat to fetch with, so they get nothing new. The SessionKit test `StorySealingTests.testRemovedFollowerCannotOpenAnItemPostedAfterRemoval` shows this with real HPKE and real sealing.

## 6. Fetching, and the seat's pass

A follower fetches with its seat id and its current pass, and names the items it wants. The server answers with:

- a **new pass**;
- the poster's public key;
- every key set from the last 24 hours that holds a copy for this seat;
- the item list (id, epoch, wrapped key, signature, hour);
- the bodies it asked for.

The follower checks the poster's signatures and that the public key hashes to the story id, then opens what it can.

Every pass after the follower's first is made by the server: pass number `n` is `u64(n) ‖ HMAC(server key, "sm-story-pass-v1" ‖ story ‖ seat ‖ u64(n))[:24]`. So the server can recognise every pass it ever gave a seat without keeping a list of them, however many fetches ago it was replaced.

The server keeps per seat: `H(current pass)`, `H(previous pass)` with a flag saying whether it was used for a retry, `H(first pass)`, and how many passes it has made. Each fetch is handled this way:

1. **The current pass.** Accepted. The new pass becomes current, and the old one becomes previous.
2. **The previous pass, not yet used for a retry.** Accepted once, for a client that never got its last answer. The new pass becomes current, and the flag is set.
3. **A replaced pass**: the previous pass a second time, the follower's first pass after it was replaced, or any earlier pass the server made for this seat. Two devices hold this seat and have fallen out of step. The seat **locks**: every later fetch is refused, and the poster's next read shows it as locked, so the phone can say the seat was used from two places. With App Attest (#4897), a seat will also bind a per-story attested key. That waits for App Attest being on.
4. **Anything else.** Not found, the same as a seat that doesn't exist.

**A client must store the new pass before it uses anything else in the answer.** Losing two answers in a row (the app is suspended mid-fetch, then the retry is cut off too) presents the previous pass a second time and locks an honest seat. PR B's client writes the new pass first and retries with it.

The server counts body fetches per seat per item and refuses a fourth (`DefaultFetchesPerItem` = 3). A follower's phone keeps the sealed bytes after the first fetch, so retries don't spend the count.

## 7. The cap and the unlocks

- Every story starts with **5 seats**. Joins are refused when seats plus waiting asks reach the limit, and so are seats past it. A key copy can only name a seat, so a sixth copy on a free story has no seat to name and is refused.
- **One free story per Apple Account.**
  - Create may carry Apple's signed app transaction. The server keeps a keyed hash of its `appTransactionId`: an HMAC under a key made once per server and stored beside the stories, so the raw id is never written.
  - A second story for the same account is refused.
  - The check is on when the server has Apple's root and a bundle id configured. Without them, create takes no app transaction, which is the test setup.
- **Unlocks** are one-time App Store purchases:
  - `sm.story.room25` raises the limit to 25, and `sm.story.room100` to 100. These product ids are a Default taken; the prices are the owner's.
  - The phone sets `appAccountToken` to the story id written as a UUID.
  - The server verifies the signed transaction: ES256 over the JWS, its `x5c` chain up to Apple Root CA G3, Apple's marker extensions on the leaf and the intermediate, the bundle id, the App Store environment (Production unless the server is set to Sandbox, so a free Sandbox or TestFlight purchase does not unlock a production story), the product, the token, and no revocation. Then it raises the limit.
  - A transaction already used is refused.
  - An App Store Server Notification of a `REFUND` or `REVOKE` for that transaction drops the story back to the limit it had before.
  - Lowering a limit never removes a seat. It only stops new ones.

`internal/storekit` does the JWS work with Go's standard library, because Apple's App Store Server Library has no Go version. Its tests sign with a test chain made in the test that carries Apple's marker extensions. They check that a transaction from another root, for another story, for another product, revoked or reused doesn't raise the limit. Apple's own sample JWS files are not used; that is not checked.

## 8. What the server stores

On disk under `stories/`, and only this:

| file | holds | kept |
| ---- | ----- | ---- |
| `server.key` | the HMAC key for account hashes, transaction hashes and server-made passes | for the server's life |
| `<id>/meta.json` | the poster's public key, the limit, its unlock history (transaction hashes), the epoch, invites (id, proof hash, expiry hour, spent flag, any ask: public key, pass hash, sealed note, hour), seats (id, public key, pass hashes, pass count, lock flag), key sets of the last 24 hours, and the item index with fetch counts | until 90 idle days, then only a "gone" mark and the last hour, so the id cannot be made again |
| `<id>/items/<item id>` | the item's sealed body | 24 hours |
| `accounts.json` | account hash → story id | for the server's life |
| `transactions.json` | transaction hash → story id, so a purchase unlocks one story once and a refund finds it | for the server's life |

Account and transaction hashes are HMACs under `server.key`: Apple's ids are short numbers, so an unkeyed hash could be reversed by trying them all.

No network address, no install identity, no name and no content are written. The request log names every story route `/api/v1/stories/*`.

The routes are all `POST` under `/api/v1/stories`, behind the `stories` service switch (off by default):

| route | body |
| ----- | ---- |
| `/api/v1/stories` | create: poster key, signature, optional app transaction |
| `/{id}/invites` | invite id, proof hash, expiry hour, signature |
| `/{id}/join` | invite id, proof, follower key, pass hash, note |
| `/{id}/requests` | the poster's signed read; answers asks, seats with their lock flag, limit, epoch |
| `/{id}/seats` | Allow |
| `/{id}/decline` | Decline |
| `/{id}/keys` | a key set |
| `/{id}/items` | an item |
| `/{id}/remove` | Remove |
| `/{id}/fetch` | a follower's fetch |
| `/{id}/unlock` | a signed transaction |
| `/appstore` | Apple's server notifications |

## 9. What the signatures do and do not stop

The poster's signatures stop anyone without the poster's key from adding a seat, a key set or an item. They do not stop a hostile server: it can edit its own disk and put back a removed follower's seat. **Only the poster's phone keeps the server honest**: it seals key copies only for seats it signed and has not removed, from its own record, never from the seat list the server's read returns.

Two smaller things the protocol allows, accepted for now:

- The server takes a seat statement or an item statement again only while the thing it names is absent. An old item statement sent again after its 24 hours is stored again if the poster has not moved to a new epoch since. The phone moves the epoch at least daily while it posts.
- The rate limit is one window per network address (60 requests an hour by default), fetches included, so several followers behind one carrier address share it.

## 10. Not built in PR A

- **Reports and takedown.** A story has no report route and no owner takedown command yet. They follow with the screens (PR B), reusing the club's report rules, because a report needs the item's page to send it.
- **The per-story attested key** of section 6. It waits for App Attest being on (#4897).
- **Retention of seats.** Seats last for the story's life, until the poster removes them or the story idles out. A follower who stops fetching keeps a seat.
- **More of what Apple's App Store Server Library checks**: OCSP revocation of the signing certificates, the `appAppleId` of a notification, and `REFUND_REVERSED` (a reversed refund does not restore the unlock; the listener buys again or support restores it).

## 11. Test vectors

`research/B4/contracts/fixtures/story-sealing-vector.json` pins the derivations, every signed statement's bytes and signature, and a sealed item and wrapped key byte for byte. It also holds one HPKE key copy with the follower's private key.

HPKE sealing picks a fresh ephemeral key, so the copy is checked by opening it, not by sealing it again. The JSON is checked by:

- `StorySealingTests` (Swift);
- `internal/stories/vector_test.go` (Go, which opens the copy with `crypto/hpke`);
- `internal/stories/story-open.test.mjs` (Node WebCrypto, the code a browser seat will run).
