import { useEffect, useMemo, useRef, useState } from 'react';
import { exactArtist, mergeTracks } from '../src/collection';
import { candidateResult } from '../src/match';
import type { LocalLibrarySearch, LocalLyricsLookup, LocalTrack, TimingLookup } from '../src/local-library-types';
import { songProviderLabels, songProviders, type SongAvailability, type SongCatalogStatus, type SongDetail, type SongProvider, type SongSummary } from '../src/song-types';
import type { Artist, ItemState, Track, TrackPage } from '../src/types';
import { localSearchTerms, workspaceRows, type WorkspaceRow } from '../src/workbench';
import { checked, failure, SongSearchRequest, type SourceResult } from './song-requests';
import { songKey, trackPath } from './song-downloads';
import { videoLyricArtistHint } from '../src/video-lyrics';
import { useToast } from './toast';

export async function jsonRequest<T>(url: string, signal?: AbortSignal, body?: unknown): Promise<T> {
  const response = await checked(await fetch(url, { signal: signal ? AbortSignal.any([signal, AbortSignal.timeout(url.endsWith('/save') ? 150_000 : 30_000)]) : AbortSignal.timeout(url.endsWith('/save') ? 150_000 : 30_000),
    ...(body !== undefined ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) } : {}) }));
  return response.json() as Promise<T>;
}
export type WorkbenchDetail = { key: string; track: Track; result: ItemState; local?: LocalTrack; song?: SongDetail; timing?: TimingLookup; findingTiming?: boolean; lyricLookupHint?: string };
export function rowTrack(row: WorkspaceRow): Track {
  return row.kind === 'song' ? { ...row.track, duration: row.track.duration || null, albums: row.track.album ? [row.track.album] : [] } : row.track;
}
export type SongSearchSource = 'all' | 'local' | 'musicbrainz' | SongProvider;
const includesLocal = (source: SongSearchSource) => source === 'all' || source === 'local';
const songSearchProviders = (source: SongSearchSource, providers: SongProvider[]) => source === 'all' ? providers : providers.filter(provider => provider === source);

export type LyricSource = 'recording' | 'lrclib';

export function detailCacheKey(row: WorkspaceRow, version: SongSummary | undefined, source: LyricSource) {
  return JSON.stringify([row.key, version && songKey(version), source]);
}

export async function refreshLyrics(detail: WorkbenchDetail, signal: AbortSignal, source?: LyricSource,
  searchTiming = false, searchQuery = '', onReady?: (detail: WorkbenchDetail) => void): Promise<WorkbenchDetail> {
  const { song, local } = detail;
  if (song) {
    const lookup = song.lyricIdentity ?? song;
    const artistHint = song.provider === 'bilibili-video' && !lookup.artist ? videoLyricArtistHint(searchQuery) : undefined;
    if (song.lyrics && (source !== 'lrclib' || song.provider === 'lrclib')) {
      return { ...detail, lyricLookupHint: undefined, result: candidateResult({ id: Number(song.id) || -1, title: song.title,
        artist: song.artist, album: song.album, duration: song.duration || null, instrumental: false,
        synced: song.lyrics.kind === 'timed' ? song.lyrics.text : '', plain: song.lyrics.kind === 'plain' ? song.lyrics.text : '' }) };
    }
    if (source === 'recording' || !lookup.title || !(lookup.artist || artistHint)) return { ...detail, lyricLookupHint: undefined, result: { status: 'missing' } };
    onReady?.({ ...detail, result: { status: 'running' }, lyricLookupHint: artistHint });
    try {
      const response = await jsonRequest<{ result: ItemState; lyricArtistHint?: string }>(`${trackPath(song)}/lyrics`, signal,
        artistHint ? { artistHint } : {});
      return { ...detail, result: response.result, lyricLookupHint: response.lyricArtistHint };
    } catch (error) {
      signal.throwIfAborted();
      return { ...detail, result: { status: 'error', message: failure(error).message }, lyricLookupHint: artistHint };
    }
  }
  if (local) {
    const response = await jsonRequest<LocalLyricsLookup>(`/api/local-library/${local.id}/lyrics`, signal, {
      ...(searchTiming ? { searchTiming } : {}), ...(source ? { lyricSource: source } : {}),
    });
    return { ...response, key: detail.key, local: response.track };
  }
  if (source === 'recording') return { ...detail, result: { status: 'missing' } };
  const response = await jsonRequest<{ track: Track; result: ItemState }>('/api/lyrics', signal, detail.track);
  return { ...response, key: detail.key };
}

export async function fetchDetail(row: WorkspaceRow, signal: AbortSignal, version?: SongSummary, onReady?: (detail: WorkbenchDetail) => void,
  searchTiming = false, searchQuery = '', source?: LyricSource): Promise<WorkbenchDetail> {
  if (row.kind === 'song') {
    const { track: song } = await jsonRequest<{ track: SongDetail }>(trackPath(version ?? row.track), signal);
    const track: Track = { ...song, id: songKey(song), duration: song.duration || null, albums: song.album ? [song.album] : [] };
    return refreshLyrics({ key: row.key, track, song, result: { status: 'missing' } }, signal, source, searchTiming, searchQuery, onReady);
  }
  return refreshLyrics({ key: row.key, track: row.track, result: { status: 'missing' }, ...(row.kind === 'local' ? { local: row.track } : {}) },
    signal, source, searchTiming, searchQuery);
}

export function useWorkbench() {
  const notify = useToast();
  const [query, setQuery] = useState('');
  const [submitted, setSubmitted] = useState('');
  const [local, setLocal] = useState<LocalTrack[]>([]);
  const [root, setRoot] = useState('');
  const [localEnabled, setLocalEnabled] = useState(false);
  const [localBusy, setLocalBusy] = useState(false);
  const [catalog, setCatalog] = useState<Track[]>([]);
  const [artist, setArtist] = useState<Artist>();
  const [artists, setArtists] = useState<Artist[]>([]);
  const [catalogBusy, setCatalogBusy] = useState(false);
  const [artistLookupFailed, setArtistLookupFailed] = useState(false);
  const [next, setNext] = useState<number | null>(null);
  const [availability, setAvailability] = useState<ReadonlyMap<string, SongAvailability>>(new Map());
  const [songSource, setSongSource] = useState<SongSearchSource>('all');
  const [submittedSongSource, setSubmittedSongSource] = useState<SongSearchSource>('all');
  const [lyricSource, setLyricSource] = useState<LyricSource>('recording');
  const [providers, setProviders] = useState<SongProvider[]>([]);
  const activeSongSource = useRef<SongSearchSource>('all');
  const [sources, setSources] = useState<readonly SourceResult[]>([]);
  const [statusReady, setStatusReady] = useState(false);
  const [statusAttempt, setStatusAttempt] = useState(0);
  const known = useRef<SongCatalogStatus | undefined>(undefined);
  const searchTask = useRef<AbortController | undefined>(undefined);
  const localTask = useRef<AbortController | undefined>(undefined);
  const songSearch = useRef<SongSearchRequest | undefined>(undefined);
  const catalogTask = useRef<AbortController | undefined>(undefined);
  const reportedCatalog = useRef<AbortController | undefined>(undefined);
  const reportedSources = useRef(new WeakSet<SourceResult>());
  const [selection, setSelection] = useState<{ key: string; autoPlay: boolean }>();
  const selectedKey = selection?.key ?? '';
  const autoPlayPending = useRef(false);
  const [versions, setVersions] = useState<ReadonlyMap<string, SongSummary>>(new Map());
  const [detailAttempt, setDetailAttempt] = useState(0);
  const [detail, setDetail] = useState<WorkbenchDetail>();
  const loaded = useRef<{ key: string; detail: WorkbenchDetail } | undefined>(undefined);
  const cache = useRef(new Map<string, WorkbenchDetail>());
  const songs = useMemo(() => sources.flatMap(source => source.state === 'done' ? source.tracks : []), [sources]);
  const rows = useMemo(() => workspaceRows(local, catalog, songs, submitted, availability), [local, catalog, songs, submitted, availability]);
  const selected = rows.find(row => row.key === selectedKey);
  const version = versions.get(selectedKey);
  const rowsRef = useRef(rows); rowsRef.current = rows;

  useEffect(() => {
    const task = new AbortController();
    setStatusReady(false);
    void jsonRequest<SongCatalogStatus>('/api/songs/status', task.signal).then(status => {
      if (task.signal.aborted) return;
      if (!Array.isArray(status.sources) || status.sources.some(source => !songProviders.includes(source))) throw new Error('来源列表无效');
      known.current = status;
      setProviders(status.sources);
      setStatusReady(true);
      songSearch.current?.setProviders(songSearchProviders(activeSongSource.current, status.sources));
    }).catch(error => {
      if (task.signal.aborted) return;
      const issue = failure(error);
      notify({ kind: 'error', message: `在线来源：${issue.message}`, retry: { at: issue.retryAt, run: () => setStatusAttempt(n => n + 1) } });
      setStatusReady(true);
    });
    return () => task.abort();
  }, [notify, statusAttempt]);
  useEffect(() => {
    const task = new AbortController();
    void jsonRequest<LocalLibrarySearch>('/api/local-library', task.signal).then(data => {
      if (!task.signal.aborted) { setRoot(data.root ?? ''); setLocalEnabled(data.enabled); }
    }).catch(error => {
      if (!task.signal.aborted) notify({ kind: 'error', message: `本地曲库：${failure(error).message}` });
    });
    return () => task.abort();
  }, [notify]);
  useEffect(() => () => { searchTask.current?.abort(); localTask.current?.abort(); catalogTask.current?.abort(); songSearch.current?.cancel(); }, []);

  async function findLocal(names: string[], search: AbortController) {
    localTask.current?.abort();
    const task = new AbortController(); localTask.current = task; setLocalBusy(true);
    try {
      const params = new URLSearchParams(localSearchTerms(names).map(name => ['q', name]));
      const data = await jsonRequest<LocalLibrarySearch>(`/api/local-library?${params}`, AbortSignal.any([search.signal, task.signal]));
      if (task.signal.aborted || search.signal.aborted) return;
      setLocal(data.tracks); setRoot(data.root ?? ''); setLocalEnabled(data.enabled);
      if (data.limited) notify({ kind: 'info', message: '本地结果较多，仅显示前一部分。可输入更完整的歌手或歌名。' });
    } catch (error) {
      if (!search.signal.aborted && !task.signal.aborted) notify({ kind: 'warning', message: `本地曲库：${failure(error).message}` });
    }
    finally { if (localTask.current === task && !search.signal.aborted) setLocalBusy(false); }
  }
  async function loadArtist(target: Artist, offset: number, search: AbortController) {
    catalogTask.current?.abort(); const task = new AbortController(); catalogTask.current = task;
    setCatalogBusy(true);
    if (!offset) { setCatalog([]); setNext(null); }
    setArtist(target); setArtists([]);
    try {
      const page = await jsonRequest<TrackPage>(`/api/catalog?artist=${target.id}&offset=${offset}`, AbortSignal.any([search.signal, task.signal]));
      if (search.signal.aborted || task.signal.aborted) return;
      setCatalog(current => offset ? mergeTracks(current, page.tracks) : page.tracks); setNext(page.next);
    } catch (error) {
      if (!task.signal.aborted && !search.signal.aborted) {
        const issue = failure(error);
        notify({ kind: 'warning', message: `歌手曲目：${issue.message}`, retry: { at: issue.retryAt, run: () => {
          if (!search.signal.aborted && catalogTask.current === task) void loadArtist(target, offset, search);
        } } });
      }
    }
    finally { if (catalogTask.current === task && !search.signal.aborted) setCatalogBusy(false); }
  }
  function search(text = query) {
    const term = text.trim(); if (!term) return;
    searchTask.current?.abort(); localTask.current?.abort(); catalogTask.current?.abort(); songSearch.current?.cancel();
    const task = new AbortController(); searchTask.current = task;
    activeSongSource.current = songSource;
    setSubmittedSongSource(songSource);
    setSubmitted(term); setAvailability(new Map()); setLocal([]); setCatalog([]); setArtist(undefined); setArtists([]); setArtistLookupFailed(false);
    autoPlayPending.current = true;
    setSelection(undefined); setVersions(new Map()); setDetail(undefined); setNext(null); cache.current.clear(); loaded.current = undefined;
    if (includesLocal(songSource)) void findLocal([term], task);
    else setLocalBusy(false);
    const request = new SongSearchRequest(term, songSearchProviders(songSource, known.current?.sources ?? []), results => { if (!task.signal.aborted) setSources(results); });
    songSearch.current = request; request.start();
    if (songSource !== 'all' && songSource !== 'musicbrainz') { setCatalogBusy(false); return; }
    setCatalogBusy(true);
    void jsonRequest<{ artists: Artist[] }>(`/api/catalog?q=${encodeURIComponent(term)}`, task.signal).then(async data => {
      if (task.signal.aborted) return;
      const match = exactArtist(term, data.artists) ?? (data.artists.length === 1 ? data.artists[0] : undefined);
      if (match) {
        if (includesLocal(activeSongSource.current)) void findLocal([...new Set([term, match.name, ...match.aliases])], task);
        await loadArtist(match, 0, task);
      }
      else { setArtists(data.artists.slice(0, 5)); setCatalogBusy(false); }
    }).catch(() => {
      if (!task.signal.aborted) { setArtistLookupFailed(true); setCatalogBusy(false); }
    });
  }
  const searching = !!submitted && (localBusy || catalogBusy || !statusReady || sources.some(source => source.state === 'pending'));
  useEffect(() => {
    const search = searchTask.current, request = songSearch.current;
    if (!search || !request || searching || search.signal.aborted) return;
    const failed = sources.filter(source => source.state === 'failed');
    for (const source of failed) {
      if (reportedSources.current.has(source)) continue;
      reportedSources.current.add(source);
      notify({ kind: rows.length ? 'warning' : 'error', message: `${songProviderLabels[source.provider]}：${source.error.message}`,
        retry: { at: source.error.retryAt, run: () => request.retry(source.provider) } });
    }
    // Artist lookup supplements song search. Its failure does not affect songs already found.
    if (artistLookupFailed && !rows.length && !failed.length && reportedCatalog.current !== search) {
      reportedCatalog.current = search;
      notify({ kind: 'warning', message: '暂时无法按歌手查找，可尝试输入完整歌名。' });
    }
  }, [artistLookupFailed, notify, rows.length, searching, sources]);
  useEffect(() => {
    const first = rows[0];
    if (selectedKey || !first) return;
    // Keep the selected recording when a slower source adds results.
    const autoPlay = autoPlayPending.current;
    autoPlayPending.current = false;
    setSelection(current => current ?? { key: first.key, autoPlay });
  }, [rows, selectedKey]);
  useEffect(() => {
    const row = rowsRef.current.find(item => item.key === selectedKey);
    if (!row) { setDetail(undefined); return; }
    const task = new AbortController();
    const cacheKey = detailCacheKey(row, version, lyricSource);
    const recordingKey = JSON.stringify([row.key, version && songKey(version)]);
    const remembered = cache.current.get(cacheKey);
    const current = loaded.current?.key === recordingKey ? loaded.current.detail : undefined;
    function publish(data: WorkbenchDetail) {
      if (task.signal.aborted) return;
      loaded.current = { key: recordingKey, detail: data };
      setDetail(data);
      if (data.song) {
        const song = data.song;
        setAvailability(previous => previous.get(songKey(song)) === song.availability ? previous : new Map(previous).set(songKey(song), song.availability));
      }
    }
    if (remembered && !detailAttempt) { publish(remembered); return; }
    const localPlain = lyricSource === 'lrclib' && current?.local?.lyricsKind === 'plain' && current.result.status === 'plain' ? current : undefined;
    const base = current ?? { key: row.key, track: rowTrack(row), result: { status: 'pending' as const },
      ...(row.kind === 'local' ? { local: row.track } : {}) };
    setDetail(localPlain ? { ...localPlain, timing: undefined, findingTiming: true }
      : { ...base, result: { status: 'running' }, timing: undefined, findingTiming: false, lyricLookupHint: undefined });
    const refresh = current && (current.song || row.kind !== 'song');
    const searchTiming = row.kind === 'local' && lyricSource === 'lrclib';
    const request = refresh
      ? refreshLyrics(base, task.signal, lyricSource, searchTiming, submitted)
      : fetchDetail(row, task.signal, version, publish, searchTiming, submitted, lyricSource);
    void request.then(data => {
      if (task.signal.aborted) return;
      if (data.result.status !== 'error' && data.timing?.status !== 'error') cache.current.set(cacheKey, data);
      const failed = data.timing?.status === 'error' ? data.timing : data.result;
      if (failed.status === 'error') notify({ kind: 'warning', message: `查找歌词：${failed.message}` });
      publish(data);
    }).catch(error => {
      if (task.signal.aborted) return;
      const issue = failure(error);
      notify({ kind: 'error', message: `${refresh ? '查找歌词' : '打开歌曲'}：${issue.message}` });
      publish(localPlain ? { ...localPlain, timing: { status: 'error', message: issue.message } }
        : { ...base, result: { status: 'error', message: issue.message }, timing: undefined, findingTiming: false });
    });
    return () => task.abort();
  }, [selectedKey, version, detailAttempt, lyricSource, submitted, notify]);

  return { query, setQuery, submitted, rows, selected, autoPlay: selection?.autoPlay ?? false, detail, version, versions, root, localEnabled, localBusy, artist, artists, next,
    catalogBusy, searching, cache, songSource, setSongSource, submittedSongSource, providers, lyricSource,
    changeLyricSource: (source: LyricSource) => { setDetailAttempt(0); setLyricSource(source); },
    search, select: (row: WorkspaceRow) => { autoPlayPending.current = false; setDetailAttempt(0); setSelection({ key: row.key, autoPlay: false }); },
    chooseVersion: (song: SongSummary) => { setDetailAttempt(0); setVersions(current => new Map(current).set(selectedKey, song)); },
    retryDetail: () => setDetailAttempt(n => n + 1),
    chooseArtist: (target: Artist) => { const task = searchTask.current; if (task) { setSelection(undefined); setDetail(undefined); setVersions(new Map()); cache.current.clear(); loaded.current = undefined; if (includesLocal(activeSongSource.current)) void findLocal([submitted, target.name, ...target.aliases], task); void loadArtist(target, 0, task); } },
    loadMore: () => { if (artist && next !== null && searchTask.current && !catalogBusy) void loadArtist(artist, next, searchTask.current); },
    markLocalSaved: (ids: ReadonlySet<string>) => {
      if (!ids.size) return;
      setLocal(current => current.map(track => ids.has(track.id) ? { ...track, hasLyrics: true, lyricsKind: 'timed' } : track));
      for (const [key, value] of cache.current) if (value.local && ids.has(value.local.id)) cache.current.delete(key);
      if (ids.has(selectedKey)) setDetailAttempt(n => n + 1);
    },
  };
}
export type WorkbenchState = ReturnType<typeof useWorkbench>;
