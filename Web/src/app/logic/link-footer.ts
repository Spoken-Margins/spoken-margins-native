// The share-link page's expiry line (#2168). Only that page shows it, so it loads with it, outside the offline shell (#6873).

/** What the footer says when no usable expiry day reached the page (an older server, a missing or odd header). */
export const LINK_FOOTER_DEFAULT = 'This link works for 30 days.';

/**
 * The footer sentence for a link. With a valid expiry day: "This link works until 6 December." in the browser's
 * locale, with the year only when it isn't this year. Anything else keeps the old 30-day wording.
 */
export function linkFooterText(expires: string | undefined, now: Date = new Date(), locale?: string | string[]): string {
  const match = expires === undefined ? null : /^(\d{4})-(\d{2})-(\d{2})$/.exec(expires);
  if (!match) return LINK_FOOTER_DEFAULT;
  const [year, month, day] = [Number(match[1]), Number(match[2]), Number(match[3])];
  const date = new Date(Date.UTC(year, month - 1, day, 12));
  // Reject a day that rolled over (2026-02-31) rather than word a date nobody meant.
  if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) return LINK_FOOTER_DEFAULT;
  try {
    const words = new Intl.DateTimeFormat(locale, {
      day: 'numeric',
      month: 'long',
      ...(year === now.getUTCFullYear() ? {} : { year: 'numeric' as const }),
      timeZone: 'UTC',
    }).format(date);
    return `This link works until ${words}.`;
  } catch {
    return LINK_FOOTER_DEFAULT;
  }
}
