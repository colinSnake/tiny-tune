export const songProviders = ['originals', 'artist', 'bilibili', 'bilibili-video', 'jamendo', 'lrclib'] as const;
export type SongProvider = typeof songProviders[number];
export const songProviderLabels: Record<SongProvider, string> = { originals: '授权原档', artist: '作者曲库', bilibili: 'B 站授权曲库', 'bilibili-video': 'B 站搜索', jamendo: 'Jamendo', lrclib: 'LRCLIB' };
export type SongAvailability = 'ready' | 'audio-only' | 'stream-only' | 'missing-lyrics' | 'review' | 'lyrics-only';
export const audioMime = { mp3: 'audio/mpeg', m4a: 'audio/mp4', flac: 'audio/flac' } as const;
export type AudioFormat = keyof typeof audioMime;
export const originalByteLimit = 128 * 1024 * 1024;
export type SongSummary = {
  audioFormat?: AudioFormat;
  codec?: string;
  /** An authorized recording can be paired with explicitly confirmed external timing. */
  acceptsTiming?: boolean;
  embeddedLyrics?: boolean;
  provider: SongProvider; id: string; title: string; artist: string; album: string; duration: number;
  availability: SongAvailability;
  /** Catalog-scoped ID of the verified release, not a video collection or a display label. */
  releaseId?: string;
  aliases?: { titles?: readonly string[]; artists?: readonly string[] };
  /** Server-side search evidence for this Bilibili result. */
  videoSearchContext?: string;
  videoTitleUncertain?: boolean;
  videoSourceTitle?: string;
  versionHint?: string;
  lyricsKind?: 'plain' | 'timed';
};
export type SongDetail = SongSummary & {
  sourceUrl: string; licenseUrl: string | null; previewUrl: string | null;
  rightsUrl?: string; lyricSourceUrl?: string; credits?: string; bilibiliVideoId?: string; bilibiliPage?: number; bilibiliCid?: number; downloadNote?: string;
  lyrics: { kind: 'timed' | 'plain'; text: string; duration?: number } | null;
};
export type SongCoverCandidate = { releaseId: string; title: string; artist: string; date?: string; imageUrl: string; sourceUrl: string };
export type SongCatalogStatus = { configured: boolean; bundlesEnabled: boolean; featured?: boolean; sources?: SongProvider[] };

export const normalizeSearch = (value: string) => value.normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
const compact = (track: Pick<SongSummary, 'title' | 'artist'>) => [normalizeSearch(track.title), normalizeSearch(track.artist)];

export function songMatchScore(track: Pick<SongSummary, 'title' | 'artist' | 'aliases'>, query: string) {
  const needle = normalizeSearch(query);
  if (!needle) return 0;
  const titles = [track.title, ...(track.aliases?.titles ?? [])].map(normalizeSearch);
  const artists = [track.artist, ...(track.aliases?.artists ?? [])].map(normalizeSearch);
  const combined = titles.flatMap(title => artists.flatMap(artist => [title + artist, artist + title]));
  if (combined.includes(needle)) return 4;
  if (titles.includes(needle)) return 3;
  if (artists.includes(needle)) return 2;
  const terms = query.trim().split(/\s+/u).map(normalizeSearch).filter(Boolean);
  return combined.some(credit => credit.includes(needle) || terms.length > 1 && terms.every(term => credit.includes(term))) ? 1 : 0;
}

/** A label is evidence of a special version, never proof of studio or lossless quality. */
export function recordingVariant(name: string) {
  if (/片段|试听片段|試聽片段|节选|節選|预告|預告|片花|\b(?:teaser|snippet|preview|short ver|sample)\b/iu.test(name)) return '片段';
  if (/演唱[会會]|[现現][场場]|\b(?:live|concert|unplugged)\b/iu.test(name)) return '现场';
  if (/翻唱|\bcover\b/iu.test(name)) return '翻唱';
  if (/伴奏|[纯純]音[乐樂]|\b(?:instrumental|karaoke)\b/iu.test(name)) return '伴奏或纯音乐';
  if (/加速版|降[调調]|[变變]速|慢速版|\b(?:slowed|sped[ -]?up|nightcore)\b/iu.test(name)) return '变速或变调';
  if (/串[烧燒]|混音|混剪|混搭|循环单曲|循環單曲|\b(?:remix|mashup|medley|dj|loop)\b/iu.test(name)) return '混音或剪辑';
  if (/\bdemo\b|小[样樣]/iu.test(name)) return '小样';
}

export function songVariant(track: Pick<SongSummary, 'title' | 'album' | 'videoSourceTitle' | 'versionHint' | 'provider'>) {
  return track.versionHint ?? recordingVariant(track.videoSourceTitle ?? track.title) ??
    (track.provider === 'bilibili-video' ? undefined : recordingVariant(track.album));
}

const priority: Record<SongAvailability, number> = { ready: 0, 'audio-only': 1, 'missing-lyrics': 2, 'lyrics-only': 4, 'stream-only': 5, review: 6 };
export function rankSongs(tracks: readonly SongSummary[], query: string) {
  const position = (track: SongSummary) => track.provider === 'bilibili-video' && (track.availability === 'stream-only' || track.availability === 'review') ? 3 : priority[track.availability];
  const requested = recordingVariant(query);
  const versionRank = (track: SongSummary) => {
    const variant = songVariant(track);
    return variant === requested ? 0 : variant ? 2 : 1;
  };
  const sourceRank = (track: SongSummary) => track.provider === 'originals' || track.provider === 'artist' && track.availability === 'ready' ||
    track.provider === 'jamendo' && (track.availability === 'ready' || track.acceptsTiming) ? 0 : 1;
  return [...tracks].sort((a, b) => versionRank(a) - versionRank(b) || sourceRank(a) - sourceRank(b) || position(a) - position(b) ||
    songMatchScore(b, query) - songMatchScore(a, query) || Number(b.lyricsKind === 'timed') - Number(a.lyricsKind === 'timed'));
}

export function pickAutomaticSong(tracks: readonly SongSummary[], query: string) {
  const exact = tracks.filter(track => songMatchScore(track, query) >= 3);
  if (exact.some(track => track.provider === 'bilibili-video')) return undefined;
  if (exact.length === 1) return exact[0];
  const recordings = exact.filter(track => track.availability !== 'lyrics-only');
  if (recordings.length !== 1) return undefined;
  const [recording] = recordings;
  const album = normalizeSearch(recording.album);
  const [title, artist] = compact(recording);
  // A parallel lyric listing for the same named release is not another playable recording.
  // This only decides what to open, never which lyrics may be bound to the audio or ZIP.
  return album && exact.every(track => track === recording || (normalizeSearch(track.title) === title && normalizeSearch(track.artist) === artist &&
    normalizeSearch(track.album) === album && Math.abs(track.duration - recording.duration) <= 2)) ? recording : undefined;
}
