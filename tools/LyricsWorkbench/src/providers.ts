import { parseIsrc } from './audio';
import { BodyTooLarge, readBounded } from './response-body';
import { Converter } from 'opencc-js/cn2t';
import { candidateResult, matchLyrics, normalize, timingFits } from './match';
import { lyricNameKey, matchVideoLyrics, matchesLyricIdentity, videoLyricQuery } from './video-lyrics';
import type { SongCover } from './song-metadata';
import type { SongCoverCandidate } from './song-types';
import type { Artist, LyricCandidate, Track, TrackPage } from './types';

export class UpstreamError extends Error {
  constructor(message: string, readonly retryAt?: number, readonly status?: 429 | 503) { super(message); }
}

const sleep = (ms: number, signal?: AbortSignal) => new Promise<void>((resolve, reject) => {
  if (signal?.aborted) { reject(signal.reason); return; }
  const cancel = () => { clearTimeout(timer); reject(signal?.reason); };
  const timer = setTimeout(() => { signal?.removeEventListener('abort', cancel); resolve(); }, ms);
  signal?.addEventListener('abort', cancel, { once: true });
});
const defaultClock = { now: Date.now, sleep, random: Math.random };

export class RequestQueue {
  private pending: (() => Promise<void>)[] = [];
  private busy = false;
  private available = 0;
  private cooldown?: UpstreamError;
  constructor(private spacing: number, private from: 'start' | 'end', private clock = defaultClock) {}

  private drain() {
    if (this.busy) return;
    const next = this.pending.shift();
    if (!next) return;
    this.busy = true;
    void next().finally(() => { this.busy = false; this.drain(); });
  }

  json(request: (signal: AbortSignal) => Promise<Response>, signal?: AbortSignal, maxBytes?: number, allowJavaScript = false): Promise<unknown> {
    const execute = async () => {
      for (let attempt = 0; ; attempt++) {
        signal?.throwIfAborted();
        const delay = this.available - this.clock.now();
        if (delay > 12_000) throw this.cooldown?.retryAt === this.available
          ? this.cooldown : new UpstreamError('数据源限流，请稍后再试。', this.available);
        if (delay > 0) await this.clock.sleep(delay, signal);
        signal?.throwIfAborted();
        const started = this.clock.now();
        const timeout = AbortSignal.timeout(12_000);
        try {
          const abort = signal ? AbortSignal.any([signal, timeout]) : timeout;
          const response = await request(abort);
          if (response.status === 429 || response.status === 503) {
            const header = response.headers.get('Retry-After');
            const wait = header && /^\d+$/.test(header) ? Number(header) * 1000 : header ? Date.parse(header) - this.clock.now() : 2000;
            const base = Number.isFinite(wait) ? Math.max(1000, wait) : 2000;
            this.available = this.clock.now() + base + Math.ceil(base * 0.2 * this.clock.random());
            const detail = response.status === 429 ? '数据源限流，请稍后再试。' : '数据源暂时不可用，请稍后再试。';
            this.cooldown = new UpstreamError(detail, this.available, response.status);
            await response.body?.cancel();
            if (!attempt && base <= 10_000) continue;
            throw this.cooldown;
          }
          const contentType = response.headers.get('content-type') ?? '';
          if (!response.ok || !contentType.includes('json') && !(allowJavaScript && contentType.includes('javascript'))) {
            await response.body?.cancel();
            throw new UpstreamError(`数据源返回异常响应（HTTP ${response.status}）。`);
          }
          try {
            return maxBytes === undefined ? await response.json() : JSON.parse((await readBounded(response, maxBytes, abort)).toString('utf8'));
          } catch (error) {
            abort.throwIfAborted();
            throw new UpstreamError(error instanceof BodyTooLarge ? '数据源返回的数据超过大小上限。' : '数据源返回了无法解析的数据。');
          }
        } catch (error) {
          signal?.throwIfAborted();
          if (error instanceof UpstreamError) throw error;
          throw new UpstreamError(timeout.aborted ? '请求数据源超时。' : '无法连接数据源，请检查网络。');
        } finally {
          this.available = Math.max(this.available, (this.from === 'start' ? started : this.clock.now()) + this.spacing);
        }
      }
    };
    return new Promise((resolve, reject) => {
      if (signal?.aborted) { reject(signal.reason); return; }
      const cancel = () => {
        const index = this.pending.indexOf(run);
        if (index !== -1) this.pending.splice(index, 1);
        reject(signal?.reason);
      };
      const run = () => {
        signal?.removeEventListener('abort', cancel);
        return execute().then(resolve, reject);
      };
      signal?.addEventListener('abort', cancel, { once: true });
      this.pending.push(run);
      this.drain();
    });
  }
}

type Row = Record<string, unknown>;
const object = (value: unknown): Row => value !== null && typeof value === 'object' ? value as Row : {};
const string = (value: unknown, max = 1024) => typeof value === 'string' ? value.slice(0, max) : '';
const positive = (value: unknown) => typeof value === 'number' && Number.isFinite(value) && value > 0 ? value : null;
const rows = (input: unknown, field: string): Row[] => {
  if (!Array.isArray(input)) throw new UpstreamError(`数据源缺少预期的 ${field} 列表。`);
  return input.map(object);
};
export const isMbid = (value: string) => /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value);
const agent = 'TinytuneLyricsWorkbench/0.1.0 (https://github.com/colinSnake/tiny-tune)';
const mbidPattern = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const quote = (value: string) => value.replace(/[\\"]/g, '\\$&').slice(0, 120);
const redirectStatuses = new Set([301, 302, 303, 307, 308]);

function appleArtworkUrl(value: string) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'https:' || url.username || url.password || url.port || !/^is\d+-ssl\.mzstatic\.com$/i.test(url.hostname) ||
        !/\/\d+x\d+bb\.jpe?g$/i.test(url.pathname)) return;
    url.pathname = url.pathname.replace(/\/\d+x\d+bb\.jpe?g$/i, '/600x600bb.jpg');
    return url.href;
  } catch { return; }
}

const coverAlbumKey = (value: string) => lyricNameKey(value).replace(/[\s\p{P}\p{S}]+/gu, '');

function coverArchiveRedirect(value: string | null, releaseId: string) {
  if (!value) return;
  try {
    const url = new URL(value, 'https://coverartarchive.org');
    if (url.protocol !== 'https:' || url.username || url.password || url.port || url.hash) return;
    if (url.hostname === 'coverartarchive.org' && !url.pathname.startsWith(`/release/${releaseId}/front`)) return;
    if (url.hostname === 'archive.org' && !url.pathname.startsWith(`/download/mbid-${releaseId}/`)) return;
    if (url.hostname !== 'coverartarchive.org' && url.hostname !== 'archive.org' && !url.hostname.endsWith('.archive.org')) return;
    return url.href;
  } catch { return; }
}

let traditional: ReturnType<typeof Converter> | undefined;

function alternateTitle(title: string) {
  if (!/\p{Script=Han}/u.test(title) || /[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u.test(title)) return;
  const simplified = lyricNameKey(title);
  if (simplified !== normalize(title)) return simplified;
  const other = (traditional ??= Converter({ from: 'cn', to: 't' }))(title);
  if (other !== title) return other;
}

export class MusicSources {
  private mb: RequestQueue;
  private lrc: RequestQueue;
  private apple: RequestQueue;
  private appleCoverUrls = new Map<string, string>();

  constructor(private request: typeof fetch = fetch, spacing = 1000) {
    this.mb = new RequestQueue(spacing, 'start');
    this.lrc = new RequestQueue(spacing, 'end');
    this.apple = new RequestQueue(spacing, 'start');
  }

  private query(source: 'catalog' | 'lyrics' | 'apple', path: string, params: Record<string, string>, signal?: AbortSignal, maxBytes?: number) {
    const base = source === 'catalog' ? 'https://musicbrainz.org' : source === 'lyrics' ? 'https://lrclib.net' : 'https://itunes.apple.com';
    const url = new URL(path, base);
    url.search = new URLSearchParams(params).toString();
    const headers: Record<string, string> = { 'User-Agent': agent, Accept: 'application/json' };
    const key = source === 'lyrics' ? process.env.LRCLIB_API_KEY : undefined;
    if (key) headers['Lrclib-Api-Key'] = key;
    const queue = source === 'catalog' ? this.mb : source === 'lyrics' ? this.lrc : this.apple;
    return queue.json(abort =>
      this.request(url, { signal: abort, headers, redirect: 'error', cache: 'no-store' }), signal, maxBytes, source === 'apple');
  }

  async artists(name: string, signal?: AbortSignal): Promise<Artist[]> {
    const quoted = name.replace(/[\\"]/g, '\\$&');
    const data = object(await this.query('catalog', '/ws/2/artist', {
      query: `artist:"${quoted}" OR alias:"${quoted}"`, fmt: 'json', limit: '20',
    }, signal));
    return rows(data.artists, 'artists').map(row => ({
      id: string(row.id), name: string(row.name), hint: string(row.disambiguation),
      area: string(object(row.area).name) || string(row.country),
      aliases: [...new Set((Array.isArray(row.aliases) ? row.aliases : []).map(alias => string(object(alias).name)).filter(Boolean))],
    })).map(artist => {
      if (!artist.id || !artist.name) throw new UpstreamError('数据源返回了无效的歌手记录。');
      return artist;
    });
  }

  async artist(id: string, signal?: AbortSignal): Promise<Artist> {
    const row = object(await this.query('catalog', `/ws/2/artist/${encodeURIComponent(id)}`, { fmt: 'json' }, signal));
    const name = string(row.name);
    if (!name) throw new UpstreamError('找不到该歌手的署名。');
    return { id, name, hint: string(row.disambiguation), area: string(object(row.area).name) || string(row.country), aliases: [] };
  }

  async recordings(id: string, offset: number, limit: number, signal?: AbortSignal): Promise<TrackPage> {
    const data = object(await this.query('catalog', '/ws/2/recording', {
      artist: id, offset: String(offset), limit: String(limit), fmt: 'json', inc: 'artist-credits',
    }, signal));
    const results = rows(data.recordings, 'recordings');
    const tracks = new Map<string, Track>();
    for (const row of results) {
      const id = string(row.id), title = string(row.title), length = positive(row.length);
      if (!id || !title) throw new UpstreamError('数据源返回了无效的曲目记录。');
      if (tracks.has(id)) continue;
      const credit = Array.isArray(row['artist-credit']) ? row['artist-credit'] : [];
      const artist = credit.map(x => (string(object(x).name) || string(object(object(x).artist).name)) + string(object(x).joinphrase)).join('');
      const releases = Array.isArray(row.releases) ? row.releases : [];
      const albums = [...new Set(releases.map(x => string(object(x).title)).filter(Boolean))].slice(0, 24);
      tracks.set(id, { id, title, artist, albums, duration: length === null ? null : length / 1000 });
    }
    const total = data['recording-count'];
    if (typeof total !== 'number' || !Number.isSafeInteger(total) || total < 0 || total < results.length) {
      throw new UpstreamError('数据源返回了无效的曲目计数。');
    }
    const consumed = offset + results.length;
    return { tracks: [...tracks.values()], next: results.length && consumed < total ? consumed : null, total };
  }

  async collect(track: Track, signal?: AbortSignal) {
    // MusicBrainz accepts `releases` on recording lookup, but not on recording browse.
    let full = track;
    if (!track.albums.length) {
      const row = object(await this.query('catalog', `/ws/2/recording/${encodeURIComponent(track.id)}`, { fmt: 'json', inc: 'releases+isrcs' }, signal));
      if (row.id !== track.id) throw new UpstreamError('无法核对曲目的专辑信息。');
      const releases = Array.isArray(row.releases) ? row.releases : [];
      const isrcs = [...new Set((Array.isArray(row.isrcs) ? row.isrcs : []).map(x => parseIsrc(string(x))).filter(Boolean))].slice(0, 24);
      full = { ...track, albums: [...new Set(releases.map(x => string(object(x).title)).filter(Boolean))].slice(0, 24),
        ...(isrcs.length ? { isrcs } : {}) };
    }
    return { track: full, result: await this.lyrics(full, signal) };
  }

  async coverCandidates(title: string, artist: string, album = '', signal?: AbortSignal): Promise<SongCoverCandidate[]> {
    const query = `recording:"${quote(title)}" AND artist:"${quote(artist)}"`;
    const data = object(await this.query('catalog', '/ws/2/recording', {
      query, fmt: 'json', limit: '10', inc: 'artist-credits+releases',
    }, signal, 1024 * 1024));
    const recordings = rows(data.recordings, 'recordings').slice(0, 10);
    const releases = new Map<string, { candidate: SongCoverCandidate; rank: number }>();
    const requestedTitle = normalize(title), requestedArtist = normalize(artist), requestedAlbum = normalize(album);
    for (const recording of recordings) {
      const recordingTitle = string(recording.title).trim();
      const credits = Array.isArray(recording['artist-credit']) ? recording['artist-credit'] : [];
      const recordingArtist = credits.map(value => {
        const credit = object(value);
        return (string(credit.name) || string(object(credit.artist).name)) + string(credit.joinphrase);
      }).join('').trim();
      const releaseRows = Array.isArray(recording.releases) ? recording.releases : [];
      for (const value of releaseRows) {
        const release = object(value);
        const releaseId = string(release.id);
        const releaseTitle = string(release.title).trim();
        const date = string(release.date, 32).trim();
        if (!mbidPattern.test(releaseId) || !releaseTitle || !recordingTitle || !recordingArtist) continue;
        const candidate: SongCoverCandidate = { releaseId, title: releaseTitle, artist: recordingArtist,
          ...(date ? { date } : {}), imageUrl: `/api/song-covers/${releaseId}/image`,
          sourceUrl: `https://musicbrainz.org/release/${releaseId}` };
        const rank = Number(normalize(recordingTitle) === requestedTitle) * 4 + Number(normalize(recordingArtist) === requestedArtist) * 2 +
          Number(!!requestedAlbum && normalize(releaseTitle) === requestedAlbum);
        if ((releases.get(releaseId)?.rank ?? -1) < rank) releases.set(releaseId, { candidate, rank });
      }
    }
    const ordered = [...releases.values()].sort((a, b) => b.rank - a.rank).slice(0, 10);
    const checks = await Promise.allSettled(ordered.map(async ({ candidate }) => {
      signal?.throwIfAborted();
      const previewUrl = `https://coverartarchive.org/release/${candidate.releaseId}/front-250`;
      const response = await this.request(previewUrl, { signal, redirect: 'manual', cache: 'no-store',
        headers: { 'User-Agent': agent, Accept: 'image/jpeg, image/png' } });
      if (response.status === 404) { await response.body?.cancel(); return undefined; }
      if (response.status === 429 || response.status === 503) {
        const seconds = Number(response.headers.get('retry-after'));
        await response.body?.cancel();
        throw new UpstreamError('封面来源暂时限流，请稍后重试。', Date.now() + (Number.isFinite(seconds) && seconds > 0 ? seconds : 30) * 1000,
          response.status);
      }
      const valid = redirectStatuses.has(response.status) && !!coverArchiveRedirect(response.headers.get('location'), candidate.releaseId);
      await response.body?.cancel();
      if (!valid) throw new UpstreamError('封面来源没有返回可用的专辑图片。');
      return candidate;
    }));
    signal?.throwIfAborted();
    const found = checks.flatMap(result => result.status === 'fulfilled' && result.value ? [result.value] : []);
    if (!found.length) {
      const error = checks.find(result => result.status === 'rejected') as PromiseRejectedResult | undefined;
      if (error) throw error.reason;
    }
    const display = found.slice(0, 6);
    try {
      const data = object(await this.query('apple', '/search', {
        term: `${title} ${artist}`, entity: 'song', limit: '200', country: 'HK',
      }, signal, 1024 * 1024));
      const artworkByAlbum = new Map<string, string>();
      for (const row of Array.isArray(data.results) ? data.results.map(object) : []) {
        if (lyricNameKey(string(row.trackName).trim()) !== lyricNameKey(title) ||
            lyricNameKey(string(row.artistName).trim()) !== lyricNameKey(artist)) continue;
        const albumTitle = coverAlbumKey(string(row.collectionName).trim());
        const artworkUrl = appleArtworkUrl(string(row.artworkUrl100));
        if (albumTitle && artworkUrl && !artworkByAlbum.has(albumTitle)) artworkByAlbum.set(albumTitle, artworkUrl);
      }
      for (const candidate of display) {
        const albumTitle = coverAlbumKey(candidate.title);
        let artworkUrl = artworkByAlbum.get(albumTitle);
        if (!artworkUrl) {
          try {
            const albumData = object(await this.query('apple', '/search', {
              term: `${candidate.title} ${artist}`, entity: 'album', limit: '50', country: 'HK',
            }, signal, 512 * 1024));
            for (const row of Array.isArray(albumData.results) ? albumData.results.map(object) : []) {
              if (lyricNameKey(string(row.artistName).trim()) !== lyricNameKey(artist) ||
                  coverAlbumKey(string(row.collectionName).trim()) !== albumTitle) continue;
              artworkUrl = appleArtworkUrl(string(row.artworkUrl100));
              if (artworkUrl) { artworkByAlbum.set(albumTitle, artworkUrl); break; }
            }
          } catch (error) {
            signal?.throwIfAborted();
            if (!(error instanceof UpstreamError)) throw error;
          }
        }
        if (!artworkUrl) continue;
        this.appleCoverUrls.set(candidate.releaseId, artworkUrl);
        while (this.appleCoverUrls.size > 256) this.appleCoverUrls.delete(this.appleCoverUrls.keys().next().value!);
      }
    } catch (error) {
      signal?.throwIfAborted();
      if (!(error instanceof UpstreamError)) throw error;
    }
    return display;
  }

  private async readCover(response: Response, signal: AbortSignal): Promise<SongCover> {
    const mime = response.headers.get('content-type')?.split(';')[0].trim().toLowerCase();
    const bytes = await readBounded(response, 5 * 1024 * 1024, signal).catch(error => {
      signal.throwIfAborted();
      throw new UpstreamError(error instanceof BodyTooLarge ? '专辑封面超过大小上限。' : '无法读取专辑封面。');
    });
    if (mime === 'image/jpeg' && bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255) return { mime, data: bytes };
    if (mime === 'image/png' && bytes.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]))) return { mime, data: bytes };
    throw new UpstreamError('专辑封面不是有效的 JPEG 或 PNG 图片。');
  }

  async coverArt(releaseId: string, signal?: AbortSignal): Promise<SongCover> {
    if (!mbidPattern.test(releaseId)) throw new UpstreamError('无效的专辑封面记录。');
    const requestSignal = signal ?? new AbortController().signal;
    const appleUrl = this.appleCoverUrls.get(releaseId);
    if (appleUrl) {
      try {
        const response = await this.request(appleUrl, { signal: requestSignal, redirect: 'error', cache: 'no-store',
          headers: { 'User-Agent': agent, Accept: 'image/jpeg, image/png' } });
        if (!response.ok) { await response.body?.cancel(); throw new UpstreamError('Apple 暂时无法提供这张专辑封面。'); }
        return await this.readCover(response, requestSignal);
      } catch (error) {
        requestSignal.throwIfAborted();
      }
    }
    let url = `https://coverartarchive.org/release/${releaseId}/front-1200`;
    for (let redirects = 0; redirects <= 3; redirects++) {
      requestSignal.throwIfAborted();
      const response = await this.request(url, { signal: requestSignal, redirect: 'manual', cache: 'no-store',
        headers: { 'User-Agent': agent, Accept: 'image/jpeg, image/png' } });
      if (response.status === 200) {
        return this.readCover(response, requestSignal);
      }
      if (response.status === 404) { await response.body?.cancel(); throw new UpstreamError('所选专辑没有可用封面。'); }
      if (response.status === 429 || response.status === 503) {
        const seconds = Number(response.headers.get('retry-after'));
        await response.body?.cancel();
        throw new UpstreamError('封面来源暂时限流，请稍后重试。', Date.now() + (Number.isFinite(seconds) && seconds > 0 ? seconds : 30) * 1000,
          response.status);
      }
      const destination = redirectStatuses.has(response.status) ? coverArchiveRedirect(response.headers.get('location'), releaseId) : undefined;
      await response.body?.cancel();
      if (!destination) throw new UpstreamError('专辑封面来源返回了无效的跳转地址。');
      url = destination;
    }
    throw new UpstreamError('专辑封面跳转次数过多。');
  }

  private lyricCandidate(row: Row): LyricCandidate {
    const id = positive(row.id);
    const title = (string(row.trackName) || string(row.name)).trim();
    const artist = string(row.artistName).trim();
    if (id === null || !Number.isSafeInteger(id) || !title || !artist) throw new UpstreamError('数据源返回了无效的歌词记录。');
    return { id, title, artist, album: string(row.albumName).trim(), duration: positive(row.duration),
      instrumental: row.instrumental === true, synced: string(row.syncedLyrics, 1_048_576), plain: string(row.plainLyrics, 1_048_576) };
  }

  private lyricRows(data: unknown, limit: number) {
    const records = rows(data, 'lyrics').slice(0, limit);
    const valid: LyricCandidate[] = [];
    for (const record of records) {
      try { valid.push(this.lyricCandidate(record)); }
      catch (error) { if (!(error instanceof UpstreamError)) throw error; }
    }
    if (records.length && !valid.length) throw new UpstreamError('数据源返回了无效的歌词记录。');
    return valid;
  }

  async searchLyrics(query: string, signal?: AbortSignal, limit: 20 | 100 = 20) {
    const data = await this.query('lyrics', '/api/search', { q: query }, signal, 512 * 1024);
    return this.lyricRows(data, limit);
  }

  async lyricRecord(id: string, signal?: AbortSignal) {
    if (!/^[1-9]\d{0,11}$/.test(id)) throw new UpstreamError('无效的歌词记录 ID。');
    const row = object(await this.query('lyrics', `/api/get/${id}`, {}, signal, 128 * 1024));
    if (String(row.id) !== id) throw new UpstreamError('歌词来源返回了不同的记录。');
    return this.lyricCandidate(row);
  }

  // Use the same bounded fallback for local audio, catalog recordings and video hints.
  async lyricCandidates(track: Track, signal?: AbortSignal, video = false) {
    if (!track.title.trim() || !track.artist.trim()) return [];
    const structured = async () => this.lyricRows(await this.query('lyrics', '/api/search',
      { track_name: track.title, artist_name: track.artist }, signal, 512 * 1024), 100);
    const combined = () => this.searchLyrics(video ? videoLyricQuery(track) : `${track.title} ${track.artist}`, signal, 100);
    const searches = video ? [combined, structured] : [structured, combined];
    searches.push(() => this.searchLyrics(track.title, signal, 100), async () => {
      const other = alternateTitle(track.title);
      return other ? this.searchLyrics(other, signal, 100) : [];
    });
    const found = new Map<number, { candidate: LyricCandidate; rank: number }>();
    const albums = new Set(track.albums.map(normalize).filter(Boolean));
    for (const search of searches) {
      signal?.throwIfAborted();
      let candidates: LyricCandidate[];
      try { candidates = await search(); }
      catch (error) {
        signal?.throwIfAborted();
        if (!found.size || !(error instanceof UpstreamError)) throw error;
        break; // Keep usable text on a failed supplementary request. Never retry through a cooldown.
      }
      signal?.throwIfAborted();
      let complete = false;
      for (const candidate of candidates) {
        if (!matchesLyricIdentity(track, candidate)) continue;
        const result = candidateResult(candidate);
        if (result.status === 'missing') continue;
        const timed = result.status === 'timed' && timingFits(track, candidate);
        const sameAlbum = albums.has(normalize(candidate.album));
        const exact = normalize(track.title) === normalize(candidate.title) && normalize(track.artist) === normalize(candidate.artist);
        const rank = Number(timed) * 8 + Number(exact) * 4 + Number(sameAlbum) * 2 + Number(!candidate.instrumental);
        if ((found.get(candidate.id)?.rank ?? -1) < rank) found.set(candidate.id, { candidate, rank });
        if (timed && (video || exact && (!albums.size || sameAlbum))) complete = true;
      }
      if (complete) break;
    }
    return [...found.values()].sort((a, b) => b.rank - a.rank).map(entry => entry.candidate);
  }

  async lyrics(track: Track, signal?: AbortSignal) {
    return matchLyrics(track, await this.lyricCandidates(track, signal));
  }

  async videoLyrics(track: Track, signal?: AbortSignal) {
    return matchVideoLyrics(track, await this.lyricCandidates(track, signal, true));
  }
}
