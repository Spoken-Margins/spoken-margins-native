// The parts of the sources that only work online (#6184, #6248): podcast search, reading a feed, and finding a post's or
// an Apple episode's voice. Each needs the network to do anything, so `services.ts` loads them with import() on the
// listener's search or refresh, and the build writes them outside the offline shell (vite.config.ts, ONLINE_DIR). Offline,
// the failed load is a TypeError the error words already read as "offline", as a failed fetch is.
export { findAppleEpisodeAudio, lookInShowFeed } from '../sources/apple.ts';
export { searchPodcasts, searchShowsAndEpisodes } from '../sources/search.ts';
export { readFeed, readSubstackVoice } from '../sources/read.ts';
