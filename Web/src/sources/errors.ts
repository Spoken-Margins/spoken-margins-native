// The errors a read or a parse throws, apart from the code that reads and parses, so the app can name them and word them
// without that code: it loads only when something is read, outside the offline shell (app/online-sources.ts, #6873).
// read.ts and feed.ts export them again. App code imports them from here.

/** The direct read failed and the relay needs the listener's consent first. Ask once, then retry with `consent: true`. */
export class NeedsRelayConsent extends Error {
  readonly url: string;
  constructor(url: string) {
    super('This site does not allow reading from a browser. Reading it through the Spoken Margins server needs your OK.');
    this.name = 'NeedsRelayConsent';
    this.url = url;
  }
}

/** A Substack post page was asked for without a listener tap. */
export class PostPageReadRefused extends Error {
  readonly url: string;
  constructor(url: string) {
    super('A Substack post page is read only when the listener taps that post.');
    this.name = 'PostPageReadRefused';
    this.url = url;
  }
}

/** The site or the relay answered, with an error status. */
export class ReadHttpError extends Error {
  readonly status: number;
  readonly via: 'direct' | 'relay';
  /**
   * The relay's own reason, from its `{"error": "<code>"}` body: `disabled` (switched off) and `busy` both come as
   * 503, and they mean different things to a listener. Unset for a direct read or a body without one.
   */
  readonly code: string | undefined;
  constructor(status: number, via: 'direct' | 'relay', code?: string) {
    super(`Reading failed with status ${status}${via === 'relay' ? ' (through the server)' : ''}${code ? ` (${code})` : ''}.`);
    this.name = 'ReadHttpError';
    this.status = status;
    this.via = via;
    this.code = code;
  }
}

/**
 * The relay itself couldn't be reached: the request threw, as a browser's `fetch` does when the server is down, when
 * it doesn't list this web app's origin (a CORS refusal), or when the device is offline.
 */
export class RelayUnreachable extends Error {
  constructor() {
    super('The Spoken Margins server could not be reached.');
    this.name = 'RelayUnreachable';
  }
}

/** A tapped Substack post is for paid subscribers, and its page, read without anyone's sign-in, gives no voice. */
export class PaidPostNoVoice extends Error {
  readonly url: string;
  constructor(url: string) {
    super('This post is for paid subscribers, and its page offers no voice without a sign-in.');
    this.name = 'PaidPostNoVoice';
    this.url = url;
  }
}

/** The body was larger than the cap. */
export class ReadTooLarge extends Error {
  constructor(limit: number) {
    super(`The page is larger than ${limit} bytes.`);
    this.name = 'ReadTooLarge';
  }
}

/** The relay was needed and consented to, but no relay address was configured. */
export class RelayNotConfigured extends Error {
  constructor() {
    super('No Spoken Margins server address is configured for the relay.');
    this.name = 'RelayNotConfigured';
  }
}

export class FeedParseError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'FeedParseError';
  }
}
