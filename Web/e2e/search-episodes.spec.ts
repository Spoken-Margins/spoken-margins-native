// Episode search in the Follow sheet (#5510): a remembered episode is found by name and plays at once without
// following its show; following the show later keeps the one episode; a refused episode search leaves the shows; and
// a Library search that finds nothing opens the sheet with the name. Phone size, Apple's search answered from the
// recorded fixture.
import { readFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import { FEED_ORIGIN, serveFixtures, shot } from './fixtures.ts';

const EPISODE_ANSWER = JSON.parse(
  readFileSync(new URL('../../Contracts/fixtures/podcast-search/itunes-episode-responses/hard-fork-jensen-huang.json', import.meta.url), 'utf8'),
) as { results: Array<Record<string, unknown>> };
const SEARCH_FEED = `${FEED_ORIGIN}/search-episode-show.rss`;
const FIRST = EPISODE_ANSWER.results[0] as { trackId: number; trackName: string };
const TITLE = "Trump's Mission to Get Jensen Huang Back at Nvidia";
const SHOWN_TITLE = 'Trump’s Mission to Get Jensen Huang Back at Nvidia';
const tab = (page: Page, name: string) => page.getByRole('navigation', { name: 'Sections' }).getByRole('button', { name }).click();
const cors = { 'content-type': 'application/json', 'access-control-allow-origin': '*' };

async function routeSearch(page: Page, { episodeStatus = 200 }: { episodeStatus?: number } = {}): Promise<void> {
  await page.unroute('https://itunes.apple.com/search*');
  await page.route(
    (url) => url.href.startsWith('https://itunes.apple.com/search'),
    (route) => {
      const url = new URL(route.request().url());
      if (url.searchParams.get('entity') === 'podcastEpisode') {
        if (episodeStatus !== 200) return route.fulfill({ status: episodeStatus, headers: cors, body: '{}' });
        const results = EPISODE_ANSWER.results.map((r, i) =>
          i === 0 ? { ...r, episodeUrl: 'https://media.example.com/hard-fork/jensen.mp3', feedUrl: SEARCH_FEED } : r,
        );
        return route.fulfill({ status: 200, headers: cors, body: JSON.stringify({ resultCount: results.length, results }) });
      }
      return route.fulfill({
        status: 200,
        headers: cors,
        body: JSON.stringify({ resultCount: 1, results: [{ kind: 'podcast', collectionId: 1528594034, collectionName: 'Hard Fork', artistName: 'The New York Times', feedUrl: SEARCH_FEED }] }),
      });
    },
  );
}

test.beforeEach(async ({ page }, info) => {
  test.skip(info.project.name !== 'phone', 'Runs at phone size (390×844).');
  await serveFixtures(page);
});

test('an episode found by name plays at once, its show stays unfollowed, and following it later keeps one episode', async ({ page }, info) => {
  await routeSearch(page);
  // Something already playing, from a followed show.
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  const sheet = page.getByRole('dialog', { name: 'Find a show or episode' });
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill(`${FEED_ORIGIN}/enclosure-only-episodes.rss`);
  await sheet.getByRole('button', { name: 'Follow' }).click();
  await expect(page.getByText(/Following .*Open it to pick episodes/)).toBeVisible();

  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill('hard fork jensen huang');
  await sheet.getByRole('button', { name: 'Search' }).click();
  const episodes = sheet.getByRole('list', { name: 'Episodes that match' });
  await expect(episodes.getByRole('listitem').first()).toContainText(SHOWN_TITLE);
  await expect(sheet.getByRole('list', { name: 'Shows that match' })).toContainText('Hard Fork');
  await shot(page, info, '5510-1-results');

  await sheet.getByTestId(`search-episode-${FIRST.trackId}`).click();
  await expect(sheet).toHaveCount(0);
  const nowPlaying = page.getByRole('button', { name: 'Close Now Playing' });
  await expect(nowPlaying).toBeVisible();
  await expect(page.getByText(TITLE).first()).toBeVisible();
  await expect.poll(async () => page.evaluate(() => document.querySelector('audio')?.currentTime ?? 0), { timeout: 15_000 }).toBeGreaterThan(1);
  await nowPlaying.click();

  // Not followed: Following still lists only the one show.
  await expect(page.getByRole('list', { name: 'Shows and friends you follow, newest first' }).getByRole('listitem')).toHaveCount(1);
  await tab(page, 'Library');
  await expect(page.getByRole('list', { name: 'Episodes, newest first' })).toContainText(TITLE);

  // Following the show now finds the same episode, once, in the Library.
  await tab(page, 'Following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill('hard fork jensen huang');
  await sheet.getByRole('button', { name: 'Search' }).click();
  await sheet.getByRole('list', { name: 'Shows that match' }).getByRole('button', { name: 'Follow' }).click();
  await expect(page.getByText(/Following Hard Fork/)).toBeVisible();
  await page.getByRole('button', { name: /^Open Hard Fork/ }).click();
  const showEpisodes = page.getByRole('list', { name: 'Episodes of Hard Fork' });
  await expect(showEpisodes.getByRole('listitem')).toHaveCount(1);
  await expect(showEpisodes.getByText(TITLE, { exact: true })).toHaveCount(1);
  await expect(showEpisodes.getByText('In Library', { exact: true })).toHaveCount(1);
});

test('a refused episode search leaves the shows, with a quiet line and no alert', async ({ page }, info) => {
  await routeSearch(page, { episodeStatus: 403 });
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  const sheet = page.getByRole('dialog', { name: 'Find a show or episode' });
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill('hard fork');
  await sheet.getByRole('button', { name: 'Search' }).click();
  await expect(sheet.getByRole('list', { name: 'Shows that match' })).toContainText('Hard Fork');
  await expect(sheet.getByRole('status')).toHaveText('Episode search didn’t answer. Tap Search to try again.');
  await expect(sheet.getByRole('alert')).toHaveCount(0);
  await expect(sheet.getByRole('heading', { name: 'Episodes' })).toHaveCount(0);
  await shot(page, info, '5510-2-episodes-refused');
});

test('a Library search that finds nothing opens the Follow sheet with the name', async ({ page }, info) => {
  await routeSearch(page);
  await page.goto('./#following');
  await page.getByRole('button', { name: 'Follow a show' }).first().click();
  const sheet = page.getByRole('dialog', { name: 'Find a show or episode' });
  await sheet.getByLabel('Name of a show or episode, or a feed link').fill(`${FEED_ORIGIN}/enclosure-only-episodes.rss`);
  await sheet.getByRole('button', { name: 'Follow' }).click();
  await expect(page.getByText(/Following .*Open it to pick episodes/)).toBeVisible();
  // Something in the Library, so it has a search box.
  await page.getByRole('button', { name: /^Open Spoken Margins Test Show/ }).click();
  await page.getByRole('button', { name: /^Add .* to your Library$/ }).first().click();
  await tab(page, 'Library');
  await page.getByRole('searchbox').fill('zzzz');
  await page.getByRole('button', { name: 'Search all podcasts for “zzzz”' }).click();
  await expect(sheet).toBeVisible();
  await expect(sheet.getByLabel('Name of a show or episode, or a feed link')).toHaveValue('zzzz');
  await shot(page, info, '5510-3-library-no-match');
});
