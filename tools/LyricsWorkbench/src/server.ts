import { randomUUID } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { relative, resolve } from 'node:path';
import { readFile } from 'node:fs/promises';
import Fastify, { type FastifyReply, type FastifyRequest } from 'fastify';
import fastifyStatic from '@fastify/static';
import type { MusicSources } from './providers';
import { isMbid, MusicSources as DefaultMusicSources, UpstreamError } from './providers';
import type { Artist, LyricCandidate, Track } from './types';
import { LocalMusicLibrary } from './local-library';
import { localBatchLimit, localTrackId, type LocalLyricChoice } from './local-library-types';
import { isSongId, JamendoCatalog, songSourceError, songZip, SongError, type SongCatalog } from './songs';
import { hasLyricCoverage } from './lyric-quality';
import { matchesRecordingTags } from './embedded-lyrics';
import { compatiblePreview } from './original-audio';
import { OriginalCatalog } from './originals';
import { PublishedCatalog } from './published-songs';
import { BilibiliCatalog } from './bilibili-songs';
import { BilibiliDiscovery, isBilibiliVideoId } from './bilibili-discovery';
import { lyricText } from './export';
import { songTitleStem } from './song-archive';
import { parseLyricScript } from './lyric-script';
import { saveLyricsLocally, saveSongLocally, type SongLocalSaveResult } from './song-local-save';
import { LyricsCatalog } from './lyrics-catalog';
import { candidateResult, matchLyrics } from './match';
import { chooseLyrics } from './workbench';
import { manualVideoArtist, manualVideoTitle, matchesLyricIdentity, matchVideoLyrics, timedCandidates, videoLyricQuery, videoSearchEvidence, type VideoSearchEvidence } from './video-lyrics';
import { rankSongs, recordingVariant, songProviders, songProviderLabels, type SongDetail, type SongProvider } from './song-types';

type Sources = Pick<MusicSources, 'artists' | 'recordings' | 'collect'>;
type ServerOptions = {
  sources?: Sources; musicSources?: MusicSources; songs?: SongCatalog; publishedSongs?: SongCatalog | false; lyricSongs?: SongCatalog | false;
  bilibiliSongs?: SongCatalog | false; bilibiliVideos?: BilibiliDiscovery | false; songDownloadTimeout?: number;
  developmentRoot?: string; developmentCacheDir?: string; staticRoot?: string; logger?: boolean;
  localFontPath?: string;
  originalsRoot?: string; localLibraryRoot?: string; localLyricSearch?: MusicSources['searchLyrics'];
};

function isTrack(data: unknown): data is Track {
  if (!data || typeof data !== 'object') return false;
  const track = data as Record<string, unknown>;
  const text = (value: unknown): value is string => typeof value === 'string' && value.length <= 1024;
  return typeof track.id === 'string' && isMbid(track.id) && text(track.title) && !!track.title.trim() &&
    text(track.artist) && !!track.artist.trim() && Array.isArray(track.albums) && track.albums.length <= 24 &&
    track.albums.every(text) && (track.duration === null ||
      typeof track.duration === 'number' && Number.isFinite(track.duration) && track.duration > 0);
}

function badInput(reply: FastifyReply, message: string) {
  return reply.code(400).send({ error: message });
}

function sourceError(error: unknown, signal: AbortSignal, reply: FastifyReply) {
  if (signal.aborted) return reply.code(499).send();
  const upstream = error instanceof UpstreamError ? error : undefined;
  const retryAt = upstream?.retryAt;
  const message = upstream?.message ?? '采集失败，请重试。';
  if (retryAt) reply.header('Retry-After', String(Math.max(1, Math.ceil((retryAt - Date.now()) / 1000))));
  return reply.code(upstream?.status ?? (retryAt ? 429 : 502)).send({ error: message, retryAt });
}

function requestSignal(request: FastifyRequest, reply: FastifyReply) {
  const controller = new AbortController();
  const abort = () => controller.abort();
  const close = () => { if (!reply.raw.writableEnded) abort(); };
  request.raw.once('aborted', abort);
  reply.raw.once('close', close);
  return {
    signal: controller.signal,
    dispose() {
      request.raw.off('aborted', abort);
      reply.raw.off('close', close);
    },
  };
}

// The filesystem workflow is available only on the workbench's loopback origin.
// Checking the literal Host also prevents another hostname resolving to loopback.
function localOrigin(request: FastifyRequest) {
  const host = request.headers.host;
  if (!['127.0.0.1', '::1', '::ffff:127.0.0.1'].includes(request.ip) ||
      !host || !/^(?:127\.0\.0\.1|localhost|\[::1\])(?::\d{1,5})?$/.test(host)) return false;
  const { origin, 'sec-fetch-site': site } = request.headers;
  if (site && site !== 'same-origin' && site !== 'none') return false;
  if (origin || request.method === 'POST') return origin === `${request.protocol}://${host}`;
  return true;
}

function localChoices(body: unknown): LocalLyricChoice[] | undefined {
  const tracks = (body as { tracks?: unknown } | null)?.tracks;
  if (!Array.isArray(tracks) || !tracks.length || tracks.length > localBatchLimit) return;
  const ids = new Set<string>();
  for (const track of tracks) {
    if (!track || typeof track.id !== 'string' || !localTrackId.test(track.id) || ids.has(track.id) ||
      !Number.isSafeInteger(track.candidateId) || track.candidateId <= 0 || typeof track.confirmed !== 'boolean' ||
      track.mode !== undefined && track.mode !== 'original' && track.mode !== 'plain' ||
      track.upgradePlain !== undefined && (typeof track.upgradePlain !== 'boolean' || track.upgradePlain && tracks.length !== 1)) return;
    ids.add(track.id);
  }
  return tracks;
}

function audioRange(value: string, size: number): { start: number; end: number } | undefined {
  const m = /^bytes=(\d*)-(\d*)$/.exec(value);
  if (!m || !m[1] && !m[2]) return;
  if (!m[1]) {
    const suffix = Number(m[2]);
    return suffix > 0 && Number.isSafeInteger(suffix) ? { start: Math.max(0, size - suffix), end: size - 1 } : undefined;
  }
  const start = Number(m[1]);
  const end = m[2] ? Number(m[2]) : size - 1;
  if (start < size && end >= start && Number.isSafeInteger(end)) return { start, end: Math.min(size - 1, end) };
}

export async function createServer(options: ServerOptions = {}) {
  const app = Fastify({ logger: options.logger ?? false });
  const defaultSources = options.musicSources ?? new DefaultMusicSources();
  const sources = options.sources ?? defaultSources;
  const artistSearches = new Map<string, { artists: Artist[]; expiresAt: number }>();

  if (options.localFontPath) {
    try {
      const font = await readFile(options.localFontPath);
      app.get('/local-assets/ruantang.ttf', async (_request, reply) => reply
        .type('font/ttf')
        .header('Cache-Control', 'private, max-age=31536000, immutable')
        .send(font));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
    }
  }

  async function searchArtists(query: string, signal: AbortSignal) {
    const cached = artistSearches.get(query);
    if (cached && cached.expiresAt > Date.now()) return cached.artists;
    artistSearches.delete(query);
    const artists = await sources.artists(query, signal);
    signal.throwIfAborted();
    artistSearches.set(query, { artists, expiresAt: Date.now() + 2 * 60_000 });
    const oldest = artistSearches.size > 64 ? artistSearches.keys().next().value : undefined;
    if (oldest !== undefined) artistSearches.delete(oldest);
    return artists;
  }

  app.get('/api/catalog', async (request, reply) => {
    const params = new URL(request.url, 'http://127.0.0.1').searchParams;
    const query = params.get('q')?.trim();
    const artistId = params.get('artist');
    const context = requestSignal(request, reply);
    try {
      if (query && !artistId && query.length <= 120) {
        return { artists: await searchArtists(query, context.signal) };
      }
      if (artistId && !query && isMbid(artistId)) {
        const offset = params.get('offset') ?? '0';
        if (!/^\d{1,6}$/.test(offset)) return badInput(reply, '无效的分页位置。');
        return await sources.recordings(artistId, Number(offset), 50, context.signal);
      }
      return badInput(reply, '输入歌手名称或有效的 MusicBrainz 歌手 ID。');
    } catch (error) {
      return sourceError(error, context.signal, reply);
    } finally {
      context.dispose();
    }
  });

  app.post('/api/lyrics', async (request, reply) => {
    const origin = request.headers.origin;
    const expectedOrigin = `${request.protocol}://${request.host}`;
    if (origin && origin !== expectedOrigin) return reply.code(403).send();
    if (!request.headers['content-type']?.startsWith('application/json')) {
      return badInput(reply, '请求必须使用 JSON。');
    }
    if (!isTrack(request.body)) return badInput(reply, '曲目信息不完整，无法匹配歌词。');

    const context = requestSignal(request, reply);
    try {
      return await sources.collect(request.body, context.signal);
    } catch (error) {
      return sourceError(error, context.signal, reply);
    } finally {
      context.dispose();
    }
  });

  const lyricCandidates = async (track: Track, signal?: AbortSignal, video = false) => {
    if (!options.localLyricSearch) return defaultSources.lyricCandidates(track, signal, video);
    const query = video ? videoLyricQuery(track) : `${track.title} ${track.artist}`;
    return (await options.localLyricSearch(query, signal)).slice(0, 100);
  };
  const originals = options.originalsRoot ? new OriginalCatalog(options.originalsRoot, options.localLibraryRoot) : false;
  const local = options.localLibraryRoot ? new LocalMusicLibrary(options.localLibraryRoot,
    (track, signal) => lyricCandidates(track, signal, !!track.confirmTiming)) : undefined;
  const localHeaders = (request: FastifyRequest, reply: FastifyReply) => {
    reply.header('Cache-Control', 'no-store').header('Cross-Origin-Resource-Policy', 'same-origin');
    return localOrigin(request);
  };
  app.get<{ Querystring: { q?: string | string[] } }>('/api/local-library', async (request, reply) => {
    if (!localHeaders(request, reply)) return reply.code(403).send();
    if (!local) return { enabled: false, tracks: [] };
    const params = new URL(request.url, 'http://127.0.0.1').searchParams;
    const q = params.getAll('q').map(value => value.trim());
    if (!q.length) return { enabled: true, root: local.root, tracks: [] };
    if (q.length > 12 || q.some(value => !value || value.length > 120)) return badInput(reply, '歌名或歌手名称无效。');
    try { return await local.search(q); }
    catch { return reply.code(503).send({ error: '本地曲库暂不可读，请检查 Web 服务的目录访问权限。' }); }
  });
  app.post<{ Params: { id: string }; Body?: { searchTiming?: boolean; lyricSource?: 'recording' | 'lrclib' } }>('/api/local-library/:id/lyrics', { bodyLimit: 1024 }, async (request, reply) => {
    if (!localHeaders(request, reply)) return reply.code(403).send();
    if (!local || !localTrackId.test(request.params.id)) return reply.code(404).send({ error: '找不到本地录音。' });
    const lyricSource = request.body?.lyricSource;
    if (lyricSource !== undefined && lyricSource !== 'lrclib' && lyricSource !== 'recording') return badInput(reply, '不支持的歌词来源。');
    const context = requestSignal(request, reply);
    try {
      return await local.lookup(request.params.id, context.signal, request.body?.searchTiming === true, lyricSource) ?? reply.code(404).send({ error: '本地音频已变化，请重新搜索歌手。' });
    } catch (error) { return sourceError(error, context.signal, reply); }
    finally { context.dispose(); }
  });
  let activePreviews = 0;
  for (const [route, source] of [
    ['/api/local-library/:id/audio', local?.audio.bind(local)],
    ['/api/originals/:id/audio', originals && originals.preview.bind(originals)],
  ] as const) {
    app.get<{ Params: { id: string }; Querystring: { preview?: string } }>(route, async (request, reply) => {
      if (!localHeaders(request, reply)) return reply.code(403).send();
      const audio = source && localTrackId.test(request.params.id) ? await source(request.params.id).catch(() => undefined) : undefined;
      if (!audio) return reply.code(404).send({ error: '找不到本地音频，请重新搜索歌手。' });
      let output: Pick<typeof audio, 'file' | 'size' | 'mime'> = audio;
      if (request.query.preview === 'flac' && audio.mime === 'audio/mp4' && audio.duration) {
        if (activePreviews >= 2) { await audio.file.close(); return reply.code(429).send(); }
        const context = requestSignal(request, reply);
        activePreviews++;
        try { output = await compatiblePreview(audio.file, audio.duration, context.signal); }
        catch { return reply.code(422).send({ error: '无法生成兼容试听音频，请检查 ffmpeg。' }); }
        finally { activePreviews--; context.dispose(); await audio.file.close(); }
      }
      const { file, size, mime } = output;
      const header = request.headers.range;
      const range = header ? audioRange(header, size) : undefined;
      if (header && !range) {
        await file.close();
        return reply.header('Content-Range', `bytes */${size}`).code(416).send();
      }
      reply.type(mime).header('Accept-Ranges', 'bytes').header('X-Content-Type-Options', 'nosniff')
        .header('Content-Length', range ? range.end - range.start + 1 : size);
      if (range) reply.code(206).header('Content-Range', `bytes ${range.start}-${range.end}/${size}`);
      if (request.method === 'HEAD') { await file.close(); return reply.send(); }
      return reply.send(file.createReadStream(range));
    });
  }
  app.post('/api/local-library/save', { bodyLimit: 12_000 }, async (request, reply) => {
    if (!localHeaders(request, reply)) return reply.code(403).send();
    if (!local) return reply.code(404).send({ error: '尚未配置本地曲库。' });
    const choices = localChoices(request.body);
    if (!choices) return badInput(reply, `请选择 1–${localBatchLimit} 首已核对的本地录音。`);
    const lyricScript = parseLyricScript((request.body as { lyricScript?: unknown }).lyricScript);
    if (!lyricScript) return badInput(reply, '请选择简体中文或保留原文。');
    try { return { results: await local.save(choices, lyricScript) }; }
    catch { return reply.code(503).send({ error: '暂时无法访问本地曲库，请重新搜索后重试。' }); }
  });

  app.post('/api/local-library/lyrics-only', { bodyLimit: 12_000 }, async (request, reply) => {
    if (!localHeaders(request, reply)) return reply.code(403).send();
    if (!local) return reply.code(404).send({ error: '尚未配置本地曲库。' });
    const body = request.body as { track?: unknown; candidateId?: number; lyricScript?: unknown } | null;
    if (!isTrack(body?.track) || (body.candidateId !== undefined && (!Number.isSafeInteger(body.candidateId) || body.candidateId <= 0))) {
      return badInput(reply, '请选择有效的歌曲和歌词版本。');
    }
    const { track, candidateId } = body;
    const lyricScript = parseLyricScript(body.lyricScript);
    if (!lyricScript) return badInput(reply, '请选择简体中文或保留原文。');
    return withSongRequest(request, reply, 25_000, async signal => {
      const { result } = await sources.collect(track, signal);
      const chosen = (result.status !== 'review' || candidateId !== undefined) && chooseLyrics(result, candidateId, track);
      const text = chosen && lyricText(chosen.result);
      if (!chosen || !text || candidateId !== undefined && chosen.candidate.id !== candidateId ||
          !matchesLyricIdentity(track, chosen.candidate)) {
        return reply.code(409).send({ error: '没有核对到可保存的歌词，请重新选择歌词版本。' });
      }
      if (chosen.result.status !== 'timed') return reply.code(409).send({ error: '这份歌词没有有效时码，无法用于播放联动，未保存。' });
      signal.throwIfAborted();
      return saveLyricsLocally(local.root, track, text, result.status === 'review' ? `歌词 ${chosen.candidate.id}` : undefined, lyricScript);
    });
  });

  const songs = options.songs ?? new JamendoCatalog({
    clientId: process.env.JAMENDO_CLIENT_ID,
    allowBundles: process.env.JAMENDO_BUNDLE_AUTHORIZED === '1',
    approvedFlacHashes: Object.fromEntries((process.env.JAMENDO_APPROVED_FLAC_SHA256 ?? '').split(',').map(entry => entry.trim().split(':', 2))),
    approvedTrackHashes: Object.fromEntries((process.env.JAMENDO_APPROVED_MP3_SHA256 ?? '').split(',').map(entry => entry.trim().split(':', 2))),
  });
  const publishedSongs = options.publishedSongs ?? (options.songs ? false : new PublishedCatalog());
  // Explicit fixtures must opt into independent sources; the normal server shares LRCLIB's queue with local matching.
  const lyricSongs = options.lyricSongs ?? (options.songs || options.publishedSongs !== undefined || options.sources
    ? false : new LyricsCatalog(defaultSources));
  const bilibiliSongs = options.bilibiliSongs ?? (options.songs || options.publishedSongs !== undefined || options.lyricSongs !== undefined || options.sources
    ? false : new BilibiliCatalog());
  const bilibiliVideos = options.bilibiliVideos ?? (options.songs || options.publishedSongs !== undefined || options.lyricSongs !== undefined ||
    options.bilibiliSongs !== undefined || options.sources ? false : new BilibiliDiscovery({ approved: process.env.BILIBILI_APPROVED_AUDIO_SHA256 }));
  const catalogs: Record<SongProvider, SongCatalog | false> = { originals, artist: publishedSongs, bilibili: bilibiliSongs,
    'bilibili-video': bilibiliVideos, jamendo: songs, lrclib: lyricSongs };
  const validId = (provider: string, id: string) => provider === 'originals' ? localTrackId.test(id) : provider === 'bilibili-video' ? isBilibiliVideoId(id) : isSongId(id);
  const getSongCatalog = (value: string) => {
    const provider = songProviders.find(candidate => candidate === value);
    return provider ? catalogs[provider] : false;
  };
  app.get<{ Params: { releaseId: string } }>('/api/song-covers/:releaseId/image', async (request, reply) => {
    const { releaseId } = request.params;
    if (!isMbid(releaseId)) return badInput(reply, '无效的专辑封面记录。');
    return withSongRequest(request, reply, 20_000, async signal => {
      const cover = await defaultSources.coverArt(releaseId, signal);
      reply.header('Content-Type', cover.mime);
      reply.header('Cache-Control', 'public, max-age=86400');
      reply.header('X-Content-Type-Options', 'nosniff');
      return reply.send(cover.data);
    });
  });
  app.get<{ Querystring: { provider?: string; id?: string; title?: string; artist?: string; album?: string } }>('/api/song-covers', async (request, reply) => {
    const { provider, id, title, artist, album } = request.query;
    if (!provider || !id || !validId(provider, id)) return badInput(reply, '无效的歌曲封面查询。');
    if (provider === 'originals' && !localHeaders(request, reply)) return reply.code(403).send();
    if (typeof title !== 'string' || !title.trim() || title.length > 120 || typeof artist !== 'string' || !artist.trim() || artist.length > 120 ||
        album !== undefined && (typeof album !== 'string' || album.length > 120)) return badInput(reply, '请输入有效的歌名和歌手。');
    return withSongRequest(request, reply, 20_000, async signal => ({ covers: await defaultSources.coverCandidates(title.trim(), artist.trim(), album?.trim() ?? '', signal) }));
  });
  const searchSources = (request: FastifyRequest) => songProviders.filter(provider => {
    if (provider === 'originals' && !localOrigin(request)) return false;
    const catalog = catalogs[provider];
    return catalog && catalog.status().configured;
  });
  const videoSearches = new Map<string, { evidence: VideoSearchEvidence; ids: Set<string> }>();
  const lookUpVideoArtists = !options.bilibiliVideos || !!options.sources || !!options.musicSources;
  const videoMetadataSources = [publishedSongs, bilibiliSongs, options.bilibiliVideos && !options.lyricSongs && !options.musicSources ? false : lyricSongs]
    .flatMap(catalog => catalog ? [catalog] : []);
  async function searchVideos(query: string, signal: AbortSignal) {
    if (!bilibiliVideos) return [];
    const budget = AbortSignal.any([signal, AbortSignal.timeout(4500)]);
    const evidence = Promise.all([
      lookUpVideoArtists ? searchArtists(query, budget).catch(() => []) : [],
      Promise.all(videoMetadataSources.map(catalog => catalog.search(query, budget).catch(() => []))),
    ]).then(([artists, tracks]) => videoSearchEvidence(query, artists, tracks.flat()));
    const tracks = await bilibiliVideos.search(query, signal, evidence);
    const resolved = await evidence;
    if (!tracks.length || !resolved.artist && !resolved.tracks.length) return tracks;
    const key = randomUUID();
    videoSearches.set(key, { evidence: resolved, ids: new Set(tracks.map(track => track.id)) });
    if (videoSearches.size > 128) videoSearches.delete(videoSearches.keys().next().value!);
    return tracks.map(track => ({ ...track, videoSearchContext: key }));
  }

  function videoEvidence(id: string, key: unknown) {
    if (key === undefined) return;
    const search = typeof key === 'string' ? videoSearches.get(key) : undefined;
    if (!search?.ids.has(id)) throw new SongError('这条搜索结果已失效，请重新搜索并确认歌曲。', 409);
    return search.evidence;
  }

  let activeDownloads = 0;

  async function withSongRequest(request: FastifyRequest, reply: FastifyReply, timeout: number,
    action: (signal: AbortSignal) => Promise<unknown>) {
    const context = requestSignal(request, reply);
    const deadline = AbortSignal.timeout(timeout);
    reply.header('Cache-Control', 'no-store');
    try {
      return await action(AbortSignal.any([context.signal, deadline]));
    } catch (error) {
      if (context.signal.aborted) return reply.code(499).send();
      if (deadline.aborted) return reply.code(504).send({ error: '连接曲库或准备下载超时，请重试。' });
      const { message, status, retryAt } = songSourceError(error);
      if (retryAt) reply.header('Retry-After', String(Math.max(1, Math.ceil((retryAt - Date.now()) / 1000))));
      return reply.code(status).send({ error: message, retryAt });
    } finally {
      context.dispose();
    }
  }

  // Bind explicit timing approval to the precise recording and candidates shown in this session.
  const recordingTiming = new Map<string, { recording: string; candidates: LyricCandidate[]; expires: number }>();
  const recordingKey = (track: SongDetail) => JSON.stringify([track.provider, track.id, track.bilibiliCid, track.title, track.artist, track.duration,
    track.provider === 'bilibili-video' ? null : [track.album, track.releaseId, track.audioFormat]]);

  async function songLyrics(track: SongDetail, signal: AbortSignal, preview = false) {
    const video = track.provider === 'bilibili-video';
    const { title, artist } = track;
    const recording: Track = { id: `${track.provider}:${track.id}`, title, artist,
      albums: !video && track.album ? [track.album] : [], duration: track.duration || null };
    if (!title || !artist) return { track: recording, result: { status: 'missing' as const } };
    const candidates = await lyricCandidates(recording, signal, video);
    signal.throwIfAborted();
    const result = (video || track.acceptsTiming ? matchVideoLyrics : matchLyrics)(recording, candidates);
    // A collection can say "live" while each part lists only the song title.
    const hiddenVariant = track.versionHint && track.versionHint !== recordingVariant(title);
    const timed = (video || track.acceptsTiming) && preview && !hiddenVariant ? timedCandidates(recording, candidates)
      .filter(candidate => video || matchesRecordingTags(candidate.synced, recording) && hasLyricCoverage(candidate.synced, track.duration)) : [];
    if (!timed.length) {
      const timingAlternatives = (video || track.acceptsTiming) && preview ? candidates
        .filter(candidate => matchesLyricIdentity(recording, candidate) && candidateResult(candidate).status === 'timed')
        .sort((a, b) => {
          const distance = (duration: number | null) => track.duration === null || duration === null ? Infinity : Math.abs(track.duration - duration);
          return distance(a.duration) - distance(b.duration);
        }).slice(0, 5).map(candidate => ({ id: candidate.id, title: candidate.title, artist: candidate.artist, album: candidate.album,
          duration: candidate.duration, durationDifferenceSeconds: candidate.duration !== null && track.duration !== null
            ? Math.round(candidate.duration - track.duration) : null })) : [];
      const rejectedTiming = timingAlternatives.length > 0;
      const timingNote = hiddenVariant ? '投稿标有特殊版本，无法用普通版时码配套。'
        : '找到带时码的候选，但暂时无法确认与当前录音同版。候选版本和时长如下，供核对。';
      return { track: recording, result, ...(rejectedTiming ? { timingNote, timingAlternatives } : {}) };
    }
    const timingKey = randomUUID();
    recordingTiming.set(timingKey, { recording: recordingKey(track), candidates: timed, expires: Date.now() + 30 * 60_000 });
    if (recordingTiming.size > 64) recordingTiming.delete(recordingTiming.keys().next().value!);
    const plain = result.status === 'review' ? result.candidates.filter(c => !timed.some(t => t.id === c.id)) : [];
    return { track: recording, result, timingKey, timing: { status: 'review', candidates: [...timed, ...plain] } };
  }

  app.get('/api/songs/status', async (request, reply) => {
    const sources = searchSources(request);
    return reply.header('Cache-Control', 'no-store').send({
      configured: sources.length > 0, bundlesEnabled: sources.some(provider => {
        const catalog = catalogs[provider];
        return catalog && catalog.status().bundlesEnabled;
      }), featured: !!publishedSongs, sources,
    });
  });
  app.get<{ Querystring: { q?: string; source?: string } }>('/api/songs', async (request, reply) => {
    const q = typeof request.query.q === 'string' ? request.query.q.trim() : '';
    if (!q || q.length > 120) return badInput(reply, '请输入歌名或歌手（最多 120 个字符）。');
    const source = request.query.source;
    if (source === 'originals' && !localHeaders(request, reply)) return reply.code(403).send();
    if (!source && originals) reply.header('Cache-Control', 'no-store');
    if (source !== undefined) {
      const provider = songProviders.find(candidate => candidate === source);
      if (!provider) return badInput(reply, '不支持的搜索来源。');
      const catalog = catalogs[provider];
      if (!catalog) return reply.code(404).send({ error: '搜索来源未启用。' });
      return withSongRequest(request, reply, 18_000, async signal => ({ tracks: rankSongs(await (provider === 'bilibili-video' ? searchVideos(q, signal) : catalog.search(q, signal)), q) }));
    }
    return withSongRequest(request, reply, 18_000, async signal => {
      const active = searchSources(request);
      if (!active.length) return { tracks: await songs.search(q, signal) };
      const results = await Promise.allSettled(active.map(async provider => {
        const catalog = catalogs[provider];
        return provider === 'bilibili-video' ? searchVideos(q, signal) : catalog ? catalog.search(q, signal) : [];
      }));
      signal.throwIfAborted();
      const failures = results.flatMap((result, i) => result.status === 'rejected' ? [{ provider: active[i], error: result.reason }] : []);
      if (failures.length === active.length) throw failures[0].error;
      const tracks = rankSongs(results.flatMap(result => result.status === 'fulfilled' ? result.value : []), q);
      const warnings = failures.map(({ provider }) => `${songProviderLabels[provider]} 暂不可用`);
      if (!tracks.length && !songs.status().configured) warnings.push('Jamendo 尚未配置');
      return { tracks, ...(warnings.length ? { warning: `${warnings.join('；')}。` } : {}) };
    });
  });
  app.get<{ Params: { provider: string; id: string }; Querystring: { videoSearchContext?: string } }>('/api/songs/:provider/:id', async (request, reply) => {
    const { id, provider } = request.params;
    if (provider === 'originals' && !localHeaders(request, reply)) return reply.code(403).send();
    if (!validId(provider, id)) return badInput(reply, '无效的录音 ID。');
    const catalog = getSongCatalog(provider);
    if (!catalog) return reply.code(404).send({ error: '录音来源未启用。' });
    return withSongRequest(request, reply, 18_000, async signal => {
      const key = request.query.videoSearchContext;
      const { track } = provider === 'bilibili-video' && bilibiliVideos
        ? await bilibiliVideos.detail(id, signal, videoEvidence(id, key))
        : await catalog.detail(id, signal);
      return { track: key && track.provider === 'bilibili-video' ? { ...track, videoSearchContext: key } : track };
    });
  });
  app.post<{ Params: { provider: string; id: string; mode: string } }>('/api/songs/:provider/:id/:mode', { bodyLimit: 1024 }, async (request, reply) => {
    if (request.headers.origin && request.headers.origin !== `${request.protocol}://${request.host}`) return reply.code(403).send();
    const { id, provider, mode } = request.params;
    if (mode !== 'download' && mode !== 'mp3' && mode !== 'save' && mode !== 'lyrics' || mode === 'mp3' && (provider !== 'bilibili-video' || !bilibiliVideos)) {
      return reply.code(404).send({ error: '这个来源没有该下载方式。' });
    }
    if (mode === 'save' && (!localHeaders(request, reply) || !options.localLibraryRoot)) return reply.code(403).send({ error: '本地保存未启用或请求并非来自本机页面。' });
    if (provider === 'originals' && !localHeaders(request, reply)) return reply.code(403).send();
    if (!validId(provider, id)) return badInput(reply, '无效的录音 ID。');
    const catalog = getSongCatalog(provider);
    if (!catalog) return reply.code(404).send({ error: '录音来源未启用。' });
    const optionsBody = request.body as { lyricScript?: unknown; alternate?: unknown; lyricSource?: unknown; timingKey?: unknown; confirmedTimingId?: unknown;
      videoSearchContext?: unknown; manualArtist?: unknown; manualTitle?: unknown; coverReleaseId?: unknown } | undefined | null;
    const key = optionsBody?.videoSearchContext;
    const lyricSource = optionsBody?.lyricSource;
    if (lyricSource !== undefined && lyricSource !== 'lrclib' && lyricSource !== 'recording') return badInput(reply, '不支持的歌词来源。');
    function confirmTiming(track: SongDetail): SongDetail {
      if (optionsBody?.timingKey === undefined && optionsBody?.confirmedTimingId === undefined) return track;
      const approval = typeof optionsBody?.timingKey === 'string' ? recordingTiming.get(optionsBody.timingKey) : undefined;
      const candidate = approval?.candidates.find(c => c.id === optionsBody?.confirmedTimingId);
      if (!(track.provider === 'bilibili-video' || track.acceptsTiming) || !approval || !candidate || approval.expires <= Date.now() ||
          approval.recording !== recordingKey(track) || lyricSource === 'recording' || !candidate.duration) {
        throw new SongError('录音或歌词候选已变化，请重新查词并确认时码版本。', 409);
      }
      return { ...track, availability: 'ready', lyrics: { kind: 'timed', text: candidate.synced, duration: candidate.duration },
        lyricSourceUrl: `https://lrclib.net/api/get/${candidate.id}` };
    }
    const manualArtist = manualVideoArtist(optionsBody?.manualArtist);
    if (optionsBody?.manualArtist !== undefined && !manualArtist) return badInput(reply, '请输入有效的歌手名称（最多 120 个字符，不含路径或控制字符）。');
    const manualTitle = manualVideoTitle(optionsBody?.manualTitle);
    if (optionsBody?.manualTitle !== undefined && (!manualTitle || provider !== 'bilibili-video' || !['save', 'mp3', 'lyrics'].includes(mode))) {
      return badInput(reply, '请输入有效的歌名（最多 120 个字符，不含路径或控制字符）。');
    }
    const coverReleaseId = typeof optionsBody?.coverReleaseId === 'string' ? optionsBody.coverReleaseId : undefined;
    if (optionsBody?.coverReleaseId !== undefined && (!coverReleaseId || !isMbid(coverReleaseId) || provider !== 'bilibili-video')) {
      return badInput(reply, '请选择有效的 B 站录音专辑封面。');
    }
    if (mode === 'lyrics') return withSongRequest(request, reply, 25_000, async signal => {
      const { track } = provider === 'bilibili-video' && bilibiliVideos
        ? await bilibiliVideos.detail(id, signal, videoEvidence(id, key))
        : await catalog.detail(id, signal);
      if (track.provider !== 'bilibili-video') return songLyrics(track, signal, true);
      const title = manualTitle ?? track.title;
      const artist = manualArtist ?? track.artist;
      if (track.videoTitleUncertain && !manualTitle) throw new SongError('请先确认投稿的实际歌名。', 409);
      return songLyrics({ ...track, title, artist }, signal, true);
    });
    const lyricScript = parseLyricScript(optionsBody?.lyricScript);
    if (!lyricScript) return badInput(reply, '请选择简体中文或保留原文。');
    if (provider === 'bilibili-video' && mode === 'download') return reply.code(409).send({ error: '未核对到同版本歌词，不能打包 ZIP。' });
    if (provider === 'lrclib') {
      if (mode !== 'save' || !local) return reply.code(409).send({ error: '该结果只有歌词，没有可下载的同版本音频。' });
      return withSongRequest(request, reply, 25_000, async signal => {
        const { track } = await catalog.detail(id, signal);
        if (track.availability !== 'lyrics-only' || !track.lyrics) return reply.code(409).send({ error: '没有可保存的歌词。' });
        if (track.lyrics.kind !== 'timed') return reply.code(409).send({ error: '这份歌词没有可用时码，无法用于播放联动，未保存。' });
        signal.throwIfAborted();
        const alternate = optionsBody?.alternate === true;
        const result = await saveLyricsLocally(local.root, track, track.lyrics.text, alternate ? `歌词 ${id}` : undefined, lyricScript);
        if (result.status === 'lyrics-saved') local.invalidate();
        return result;
      });
    }
    if (activeDownloads >= 2) {
      reply.header('Retry-After', '3');
      return reply.code(429).send({ error: '正在准备其他下载，请稍后再试。', retryAt: Date.now() + 3000 });
    }
    activeDownloads++;
    let workDone = false, responseDone = false;
    const release = () => { if (workDone && responseDone) activeDownloads--; };
    const close = () => {
      reply.raw.off('finish', close);
      reply.raw.off('close', close);
      responseDone = true;
      release();
    };
    reply.raw.once('finish', close);
    reply.raw.once('close', close);
    try {
      // The curated archive can take longer to serve a complete file; keep the same
      // byte and concurrency limits, and keep all other sources on the existing deadline.
      const timeout = options.songDownloadTimeout ?? (provider === 'artist' ? 120_000 : provider === 'bilibili-video' && mode === 'save' ? 75_000 : 60_000);
      return await withSongRequest(request, reply, timeout, async signal => {
        if (mode === 'save') {
          let track: SongDetail, download: () => Promise<Buffer>, legacyVideoTitle: string | undefined;
          let lyricsIssue: SongLocalSaveResult['lyricsIssue'];
          let videoSource: Awaited<ReturnType<BilibiliDiscovery['mp3Source']>> | undefined;
          if (provider === 'bilibili-video' && bilibiliVideos) {
            const cover = coverReleaseId ? () => defaultSources.coverArt(coverReleaseId, signal) : undefined;
            const result = videoSource = await bilibiliVideos.mp3Source(id, signal, manualArtist, manualTitle, videoEvidence(id, key), cover);
            track = result.track; download = result.audio; legacyVideoTitle = result.downloadTitle;
            if (optionsBody?.timingKey !== undefined || optionsBody?.confirmedTimingId !== undefined) {
              track = confirmTiming(track);
            } else if (lyricSource === 'recording') {
              if (!track.lyrics) lyricsIssue = 'missing';
            } else {
              try {
                const { result: found } = await songLyrics(track, AbortSignal.any([signal, AbortSignal.timeout(12_000)]));
                // A text match does not establish that the video's recording uses the provider's timeline.
                lyricsIssue = found.status === 'missing' ? 'missing' : 'unsynced';
              } catch {
                signal.throwIfAborted();
                lyricsIssue = 'unavailable';
              }
            }
          } else {
            const record = await catalog.detail(id, signal);
            track = confirmTiming(record.track);
            if (track.acceptsTiming && track.lyrics?.kind !== 'timed') throw new SongError('请先试听并确认同版时码，音频和歌词将一起保存。', 409);
            if (track.availability !== 'ready') return reply.code(409).send({ error: '这版录音未开放整曲与歌词下载。' });
            download = () => catalog.audio(record, signal);
          }
          signal.throwIfAborted();
          const videoTargets = local && track.provider === 'bilibili-video' ? await local.videoSaveTargets(track, videoSource?.originalTitle) : undefined;
          const result = await saveSongLocally(options.localLibraryRoot!, track, async () => {
            signal.throwIfAborted();
            const audio = await download();
            signal.throwIfAborted();
            return audio;
          }, legacyVideoTitle, lyricScript, videoTargets, signal);
          if (result.status === 'saved' || result.status === 'lyrics-added') local?.invalidate();
          return { ...result, ...(result.audio && !result.lyrics && lyricsIssue ? { lyricsIssue } : {}),
            };
        }
        let body: Buffer, filename: string;
        if (mode === 'mp3' && bilibiliVideos) {
          const cover = coverReleaseId ? () => defaultSources.coverArt(coverReleaseId, signal) : undefined;
          const download = await bilibiliVideos.mp3(id, signal, manualArtist, manualTitle, videoEvidence(id, key), cover);
          const { title, artist } = download.track;
          const identity = encodeURIComponent(JSON.stringify({ title, artist }));
          reply.header('X-Tinytune-Song', identity);
          body = download.body;
          filename = `${songTitleStem(download.track.title)}.mp3`;
        } else ({ body, filename } = await songZip(catalog, id, signal, lyricScript, confirmTiming));
        const extension = mode === 'mp3' ? 'mp3' : 'zip';
        const encoded = encodeURIComponent(filename).replace(/[!'()*]/g, char => `%${char.charCodeAt(0).toString(16).toUpperCase()}`);
        return reply.type(mode === 'mp3' ? 'audio/mpeg' : 'application/zip').header('X-Content-Type-Options', 'nosniff')
          .header('Content-Disposition', `attachment; filename="tinytune-song.${extension}"; filename*=UTF-8''${encoded}`).send(body);
      });
    } finally { workDone = true; release(); }
  });

  if (options.developmentRoot) {
    const [{ default: middie }, { createServer: createViteServer }] = await Promise.all([
      import('@fastify/middie'),
      import('vite'),
    ]);
    await app.register(middie);
    const vite = await createViteServer({
      root: options.developmentRoot,
      cacheDir: options.developmentCacheDir,
      appType: 'mpa',
      // Let Node --watch own config restarts instead of Vite replacing its server in place.
      configLoader: 'native',
      server: {
        middlewareMode: true,
        ws: { server: app.server },
        cors: false,
        watch: { ignored: ['**/vite.config.ts', '**/.env*'] },
      },
    });
    app.use((request, response, next) => {
      if (request.method !== 'GET' && request.method !== 'HEAD') return next();
      let path: string;
      try {
        path = decodeURI(request.url?.split('?', 1)[0] ?? '/');
      } catch {
        return next();
      }
      // Match Fastify's decoding of unreserved URL characters before excluding server routes.
      if (path === '/api' || path.startsWith('/api/') || path === '/local-assets/ruantang.ttf') return next();
      vite.middlewares(request, response, next);
    });
    // Close upgraded HMR connections before Fastify closes the HTTP listener.
    app.addHook('preClose', () => vite.close());
  } else if (options.staticRoot) {
    await app.register(fastifyStatic, {
      root: options.staticRoot,
      prefix: '/',
      index: ['index.html'],
      preCompressed: true,
      setHeaders(reply, path) {
        const asset = relative(options.staticRoot!, path).replaceAll('\\', '/');
        const fingerprinted = /^assets\/[^/]+-[\w-]{8,}\.[^/]+$/.test(asset);
        reply.header('Cache-Control', fingerprinted ? 'public, max-age=31536000, immutable' : 'no-cache');
      },
    });
  }

  return app;
}

async function main() {
  const production = process.env.NODE_ENV === 'production';
  const root = fileURLToPath(new URL('..', import.meta.url));
  const projectRoot = resolve(root, production ? '..' : '.');
  const workspaceRoot = resolve(projectRoot, '../..');
  const app = await createServer({
    logger: true,
    originalsRoot: process.env.TINYTUNE_ORIGINALS_DIR,
    localLibraryRoot: process.env.TINYTUNE_AUDIO_LIBRARY,
    localFontPath: resolve(workspaceRoot, '.local/fonts/ruantang.ttf'),
    ...(production ? { staticRoot: resolve(root, 'public') } : { developmentRoot: root }),
  });
  try {
    const address = await app.listen({
      host: '127.0.0.1',
      port: Number(process.env.PORT ?? (production ? 9120 : 9117)),
    });
    console.log(`TINYTUNE 访问地址：${new URL('/', address).href}`);
  } catch (error) {
    await app.close();
    throw error;
  }
  const close = () => { void app.close(); };
  process.once('SIGINT', close);
  process.once('SIGTERM', close);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch(error => {
    console.error(error);
    process.exitCode = 1;
  });
}
