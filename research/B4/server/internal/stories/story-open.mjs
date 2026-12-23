// The browser half of a private story (#851, docs/design/story-protocol.md): what a browser seat runs to check
// the poster's signatures and open its key copy and the items. WebCrypto only: X25519, Ed25519, HMAC and
// AES-GCM. HPKE (RFC 9180, base mode, DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM) is written out here
// because no browser has it built in.

const subtle = globalThis.crypto.subtle;
const utf8 = (s) => new TextEncoder().encode(s);

export class DamagedStoryError extends Error {
  constructor() {
    super('This story is incomplete or damaged.');
  }
}

export const PART = Object.freeze({ item: 5, wrappedKey: 6, joinNote: 7 });

export function concat(...parts) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

export function u64(value) {
  const out = new Uint8Array(8);
  new DataView(out.buffer).setBigUint64(0, BigInt(value));
  return out;
}

function u16(value) {
  return new Uint8Array([(value >> 8) & 0xff, value & 0xff]);
}

export async function sha256(bytes) {
  return new Uint8Array(await subtle.digest('SHA-256', bytes));
}

export function hex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

// --- HKDF-SHA-256, written with HMAC so HPKE's labelled forms can use it ---

async function hmac(key, data) {
  const k = await subtle.importKey('raw', key.length ? key : new Uint8Array(32), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await subtle.sign('HMAC', k, data));
}

async function extract(salt, ikm) {
  return hmac(salt.length ? salt : new Uint8Array(32), ikm);
}

async function expand(prk, info, length) {
  let previous = new Uint8Array(0);
  const out = [];
  let total = 0;
  for (let i = 1; total < length; i++) {
    previous = await hmac(prk, concat(previous, info, new Uint8Array([i])));
    out.push(previous);
    total += previous.length;
  }
  return concat(...out).slice(0, length);
}

export async function hkdf(key, info, length) {
  return expand(await extract(new Uint8Array(0), key), utf8(info), length);
}

// --- Story ids, statements and signatures ---

export async function storyID(posterKey) {
  return (await sha256(concat(utf8('sm-story-id-v1'), posterKey))).slice(0, 16);
}

// statement is utf8(label) ‖ 0x00 ‖ (u32be(length) ‖ field)*, the bytes the poster signs.
export function statement(label, ...fields) {
  const parts = [utf8(label), new Uint8Array([0])];
  for (const f of fields) {
    const n = new Uint8Array(4);
    new DataView(n.buffer).setUint32(0, f.length);
    parts.push(n, f);
  }
  return concat(...parts);
}

export function keysStatement(id, epoch, copies) {
  const sorted = [...copies].sort((a, b) => (hex(a.seat) < hex(b.seat) ? -1 : 1));
  return statement('sm-story-keys-v1', id, u64(epoch), ...sorted.flatMap((c) => [c.seat, c.data]));
}

export async function itemStatement(id, item, epoch, wrapped, body) {
  return statement('sm-story-item-v1', id, item, u64(epoch), await sha256(wrapped), await sha256(body));
}

export async function verify(posterKey, bytes, signature) {
  try {
    const key = await subtle.importKey('raw', posterKey, { name: 'Ed25519' }, false, ['verify']);
    return await subtle.verify({ name: 'Ed25519' }, key, signature, bytes);
  } catch {
    return false;
  }
}

// --- Frames ---

function header(part) {
  return concat(utf8('SMLINK'), new Uint8Array([1, part]));
}

export async function openFrame(sealed, part, key, context) {
  const h = header(part);
  if (sealed.length < h.length + 12 + 16 || h.some((b, i) => sealed[i] !== b)) throw new DamagedStoryError();
  try {
    const k = await subtle.importKey('raw', key, 'AES-GCM', false, ['decrypt']);
    const plain = await subtle.decrypt(
      { name: 'AES-GCM', iv: sealed.slice(8, 20), additionalData: concat(h, context) },
      k,
      sealed.slice(20),
    );
    return new Uint8Array(plain);
  } catch {
    throw new DamagedStoryError();
  }
}

export async function sealFrame(plain, part, key, context, nonce = globalThis.crypto.getRandomValues(new Uint8Array(12))) {
  const h = header(part);
  const k = await subtle.importKey('raw', key, 'AES-GCM', false, ['encrypt']);
  const sealed = await subtle.encrypt({ name: 'AES-GCM', iv: nonce, additionalData: concat(h, context) }, k, plain);
  return concat(h, nonce, new Uint8Array(sealed));
}

// --- Invites ---

export async function invite(secret) {
  return {
    id: await hkdf(secret, 'sm-story-invite-id-v1', 16),
    proof: await hkdf(secret, 'sm-story-invite-proof-v1', 32),
    joinKey: await hkdf(secret, 'sm-story-join-v1', 32),
  };
}

// --- HPKE open (RFC 9180 base mode) ---

const KEM_SUITE = concat(utf8('KEM'), u16(0x0020));
const HPKE_SUITE = concat(utf8('HPKE'), u16(0x0020), u16(0x0001), u16(0x0002));
const PKCS8_X25519 = new Uint8Array([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x04, 0x22, 0x04, 0x20]);

function labeledExtract(suite, salt, label, ikm) {
  return extract(salt, concat(utf8('HPKE-v1'), suite, utf8(label), ikm));
}

function labeledExpand(suite, prk, label, info, length) {
  return expand(prk, concat(u16(length), utf8('HPKE-v1'), suite, utf8(label), info), length);
}

// importFollowerKey takes the raw 32-byte X25519 private key (a browser seat makes its own with generateKey and
// keeps the CryptoKey; tests and the vector use raw bytes).
export async function importFollowerKey(raw) {
  return subtle.importKey('pkcs8', concat(PKCS8_X25519, raw), { name: 'X25519' }, true, ['deriveBits']);
}

export async function followerPublicKey(privateKey) {
  const jwk = await subtle.exportKey('jwk', privateKey);
  const b64 = jwk.x.replace(/-/g, '+').replace(/_/g, '/');
  return Uint8Array.from(atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4)), (c) => c.charCodeAt(0));
}

export function keyInfo(id, seat, epoch) {
  return concat(utf8('sm-story-key-v1'), id, seat, u64(epoch));
}

// openStoryKey opens a key copy (enc ‖ ciphertext) with the follower's X25519 private CryptoKey.
export async function openStoryKey(copy, privateKey, publicKey, id, seat, epoch) {
  if (copy.length <= 32) throw new DamagedStoryError();
  try {
    const enc = copy.slice(0, 32);
    const peer = await subtle.importKey('raw', enc, { name: 'X25519' }, false, []);
    const dh = new Uint8Array(await subtle.deriveBits({ name: 'X25519', public: peer }, privateKey, 256));
    const kemContext = concat(enc, publicKey);
    const eaePrk = await labeledExtract(KEM_SUITE, new Uint8Array(0), 'eae_prk', dh);
    const shared = await labeledExpand(KEM_SUITE, eaePrk, 'shared_secret', kemContext, 32);
    const pskIDHash = await labeledExtract(HPKE_SUITE, new Uint8Array(0), 'psk_id_hash', new Uint8Array(0));
    const infoHash = await labeledExtract(HPKE_SUITE, new Uint8Array(0), 'info_hash', keyInfo(id, seat, epoch));
    const context = concat(new Uint8Array([0]), pskIDHash, infoHash);
    const secret = await labeledExtract(HPKE_SUITE, shared, 'secret', new Uint8Array(0));
    const key = await labeledExpand(HPKE_SUITE, secret, 'key', context, 32);
    const nonce = await labeledExpand(HPKE_SUITE, secret, 'base_nonce', context, 12);
    const k = await subtle.importKey('raw', key, 'AES-GCM', false, ['decrypt']);
    const plain = new Uint8Array(await subtle.decrypt({ name: 'AES-GCM', iv: nonce }, k, copy.slice(32)));
    if (plain.length !== 32) throw new DamagedStoryError();
    return plain;
  } catch {
    throw new DamagedStoryError();
  }
}

// --- Items ---

export async function openItem({ item, epoch, wrapped, body }, id, storyKey) {
  const wrapKey = await hkdf(storyKey, 'sm-story-wrap-v1', 32);
  const itemKey = await openFrame(wrapped, PART.wrappedKey, wrapKey, concat(id, item, u64(epoch)));
  return openFrame(body, PART.item, itemKey, concat(id, item));
}
