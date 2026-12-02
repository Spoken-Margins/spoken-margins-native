import { test } from 'node:test';
import assert from 'node:assert/strict';
import { FailureGate, isBackgroundWrite, isLostConnection, isQuotaError, lastBackupLine, notSavedMessage, persistNote, shouldAskToPersist, STORAGE_REASONS } from './storage.ts';

test('a full disk is recognised however the browser says it', () => {
  const rows: Array<[unknown, boolean]> = [
    [new DOMException('Quota', 'QuotaExceededError'), true], // Chrome, Safari, Firefox today
    [{ name: 'NS_ERROR_DOM_QUOTA_REACHED' }, true], // older Firefox IndexedDB
    [{ name: 'Error', code: 22 }, true], // older Safari localStorage
    [{ name: 'Error', code: 1014 }, true], // older Firefox
    [new Error('wrapped', { cause: new DOMException('Quota', 'QuotaExceededError') }), true],
    [new DOMException('Aborted', 'AbortError'), false],
    [new DOMException('Gone', 'InvalidStateError'), false],
    [new TypeError('Failed to fetch'), false],
    [null, false],
    [undefined, false],
    ['QuotaExceededError', false],
  ];
  for (const [error, quota] of rows) assert.equal(isQuotaError(error), quota, String((error as { name?: string })?.name ?? error));
});

test('a failed write names what wasn’t saved and why, never just “null”', () => {
  const lead = 'Your Margin at 0:12 wasn’t saved.';
  assert.equal(notSavedMessage(lead, new DOMException('Quota', 'QuotaExceededError')), `${lead} ${STORAGE_REASONS.full}`);
  const refused = `${lead} ${STORAGE_REASONS.refused} ${STORAGE_REASONS.refusedBackup}`;
  assert.equal(notSavedMessage(lead, null), refused);
  assert.equal(notSavedMessage(lead, new DOMException('x', 'UnknownError')), refused);
});

test('#5648: a friend with no Margins of their own is told to reload, not to back up Margins they don’t have', () => {
  const lead = 'Following Shared by Cole wasn’t saved.';
  const message = notSavedMessage(lead, new DOMException('closing', 'InvalidStateError'), { hasOwnMargins: false });
  assert.equal(message, `${lead} ${STORAGE_REASONS.refused}`);
  assert.match(message, /Reload the page/);
  assert.doesNotMatch(message, /back up/i);
  // A full disk still says to back up: that is the way out of it.
  assert.equal(notSavedMessage(lead, new DOMException('Quota', 'QuotaExceededError'), { hasOwnMargins: false }), `${lead} ${STORAGE_REASONS.full}`);
});

test('#5648: failures on one card are counted, so a browser that stops storing shows one card, not three', () => {
  const lead = '“The Organizational AI Gap” wasn’t saved.';
  const error = new DOMException('closing', 'InvalidStateError');
  assert.equal(notSavedMessage(lead, error, { hasOwnMargins: false, others: 0 }), `${lead} ${STORAGE_REASONS.refused}`);
  assert.equal(notSavedMessage(lead, error, { hasOwnMargins: false, others: 1 }), `${lead} One other thing wasn’t saved either. ${STORAGE_REASONS.refused}`);
  assert.equal(notSavedMessage(lead, error, { hasOwnMargins: false, others: 2 }), `${lead} 2 other things weren’t saved either. ${STORAGE_REASONS.refused}`);
});

test('#5648: a dropped connection is retried once; a value the browser refuses is not', () => {
  const rows: Array<[unknown, boolean]> = [
    [new DOMException('The database connection is closing.', 'InvalidStateError'), true], // WebKit, after its storage process went away
    [new DOMException('Connection to Indexed Database server lost. Refresh the page to try again', 'UnknownError'), true],
    [new DOMException('The write didn’t finish.', 'AbortError'), true], // db.ts: aborted with no error of its own
    [new DOMException('Storage didn’t open in time.', 'TimeoutError'), true], // db.ts: an open that never answered
    [new DOMException('inactive', 'TransactionInactiveError'), true],
    [new DOMException('Quota', 'QuotaExceededError'), false],
    [{ name: 'AbortError', cause: new DOMException('Quota', 'QuotaExceededError') }, false],
    [new DOMException('Blob', 'DataCloneError'), false], // #3043: retrying stores the same thing that failed
    [new DOMException('Key', 'DataError'), false],
    [new DOMException('Dup', 'ConstraintError'), false],
    [new DOMException('Version', 'VersionError'), false],
    [new TypeError('x'), false],
    [null, false],
    ['InvalidStateError', false],
  ];
  for (const [error, lost] of rows) assert.equal(isLostConnection(error), lost, String((error as { name?: string })?.name ?? error));
});

test('a Margin failure is shown every time; a background one once until it works again', () => {
  const gate = new FailureGate();
  assert.equal(gate.failed('margin'), true);
  assert.equal(gate.failed('margin'), true);
  assert.equal(gate.failed('position'), true);
  assert.equal(gate.failed('position'), false, 'your place saves every few seconds: one toast, not one a second');
  assert.equal(gate.failed('setting'), true, 'kinds are gated separately');
  gate.worked('position');
  assert.equal(gate.failed('position'), true, 'after a save works, the next failure is news again');
});

test('a failed Library write is shown every time, since the listener tapped Add or played (#4425)', () => {
  const gate = new FailureGate();
  assert.equal(gate.failed('library'), true);
  assert.equal(gate.failed('library'), true, 'a quiet play-add that fails again is still said, not hidden like a place');
});

test('persistent storage is asked for after the first saved Margin, once, and never on load', () => {
  assert.equal(shouldAskToPersist('unknown', false, 0), false, 'nothing saved yet: on load');
  assert.equal(shouldAskToPersist('not-kept', false, 0), false);
  assert.equal(shouldAskToPersist('not-kept', false, 1), true);
  assert.equal(shouldAskToPersist('unknown', false, 1), true);
  assert.equal(shouldAskToPersist('not-kept', true, 5), false, 'asked once already');
  assert.equal(shouldAskToPersist('kept', false, 5), false, 'already kept');
  assert.equal(shouldAskToPersist('unsupported', false, 5), false);
});

test('Settings says so only when the browser hasn’t agreed to keep Margins', () => {
  assert.equal(persistNote('kept', true), undefined);
  assert.equal(persistNote('unknown', false), undefined);
  assert.equal(persistNote('not-kept', false), undefined, 'not asked yet: nothing refused');
  assert.match(persistNote('not-kept', true) ?? '', /hasn’t agreed to keep your Margins/);
  assert.match(persistNote('unsupported', false) ?? '', /back them up/);
});

test('the last backup line reads a date, or says there hasn’t been one', () => {
  assert.equal(lastBackupLine(undefined), 'Not backed up yet.');
  assert.equal(lastBackupLine(''), 'Not backed up yet.');
  assert.equal(lastBackupLine('not a date'), 'Not backed up yet.');
  assert.match(lastBackupLine('2026-10-30T21:12:00', 'en-GB'), /^Last backed up 30 Oct 2026, 21:12\.$/);
});

test('#5648: the app’s own writes are background ones, so a card keeps naming what the listener asked for', () => {
  for (const kind of ['position', 'setting', 'refresh'] as const) assert.equal(isBackgroundWrite(kind), true, kind);
  for (const kind of ['margin', 'follow', 'episode', 'library', 'unfollow', 'dismiss', 'delete-margin'] as const) assert.equal(isBackgroundWrite(kind), false, kind);
});
