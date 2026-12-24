// Podcast search's own failure, apart from the search itself, so the error words can know it without the search code:
// the search loads only when a listener searches, outside the offline shell (app/online-sources.ts).
export class SearchError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'SearchError';
  }
}
