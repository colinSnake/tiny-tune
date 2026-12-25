import assert from 'node:assert/strict';
import { mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import test from 'node:test';
import { BilibiliDiscovery } from '../src/bilibili-discovery';
import { MusicSources } from '../src/providers';
import { createServer } from '../src/server';
import { readCompleteAudio } from '../src/songs';
import type { SongSummary } from '../src/song-types';
import { chooseLyrics, planLocalWrite, workspaceRows } from '../src/workbench';
import { fetchDetail } from '../app/workbench-state';

const track = { title: '测试曲', artist: '测试歌手', duration: 8, albums: ['首发'], id: 'test' };
const row = { id: 1, trackName: track.title, artistName: track.artist, albumName: '首发', duration: 8,
  plainLyrics: '第一行\n第二行', syncedLyrics: '[00:01]第一行\n[00:06]第二行' };

test('plain and wrong-duration hits do not stop search, and a clean exact timeline wins even beyond row 20', async () => {
  const seen: URL[] = [];
  const sources = new MusicSources(async url => {
    seen.push(new URL(String(url)));
    const plain = { ...row, id: 2, syncedLyrics: '' };
    if (seen.length === 1) return Response.json([plain, { ...row, id: 3, duration: 42 }]);
    return Response.json([{}, ...Array(20).fill(plain), { ...row, id: 4, plainLyrics: '<div>bad</div>' }, row]);
  }, 0);
  const result = await sources.lyrics(track);
  assert.equal(result.status, 'timed');
  assert.equal(result.candidate.id, row.id);
  assert.equal(seen.length, 2);
});

test('ambiguity across different searches requires review, with timed options ahead of text', async () => {
  const sources = new MusicSources(async url => {
    const query = new URL(String(url)).searchParams.get('q');
    if (query === track.title) return Response.json([{ ...row, id: 2, syncedLyrics: row.syncedLyrics.replace('01', '02') }, row]);
    if (query) return Response.json([{ ...row, id: 3, albumName: '合辑' }]);
    return Response.json([{ ...row, id: 4, syncedLyrics: '' }]);
  }, 0);
  const result = await sources.lyrics(track);
  assert.equal(result.status, 'review');
  assert.deepEqual(result.candidates.map(c => c.id), [2, 1, 3, 4]);
});

test('live collections and a different transcript never become an automatic studio match', async () => {
  const sources = new MusicSources(async () => Response.json([row, { ...row, albumName: 'Live at the hall', id: 3 },
    { ...row, id: 2, syncedLyrics: '', plainLyrics: '不同的词' }]), 0);
  const result = await sources.lyrics(track);
  assert.equal(result.status, 'review');
  assert.deepEqual(result.candidates.map(c => c.id), [1, 2]);
});

test('script variants require explicit approval and cannot erase live or performer differences', async () => {
  const seen: string[] = [];
  const sources = new MusicSources(async url => {
    const query = new URL(String(url)).searchParams.get('q') ?? '';
    seen.push(query);
    const other = { ...row, trackName: '測試曲', artistName: '測試歌手' };
    return Response.json(query === '測試曲' ? [other, { ...other, id: 2, trackName: '測試曲 - Live' },
      { ...other, id: 3, artistName: '其他歌手' }] : []);
  }, 0);
  const result = await sources.lyrics(track);
  assert.equal(result.status, 'review');
  assert.deepEqual(seen, ['', '测试曲 测试歌手', '测试曲', '測試曲']);
  assert.deepEqual(result.candidates.map(c => c.id), [1]);
  const local = { ...track, file: '测试曲.mp3', hasLyrics: false };
  assert.equal(planLocalWrite(local, result).status, 'version-approval');
  assert.equal(planLocalWrite(local, result, 1).status, 'ready');
});

test('supplementary query failure preserves readable lyrics, but caller cancellation still wins', async () => {
  for (const cancel of [false, true]) {
    const controller = new AbortController();
    let calls = 0;
    const sources = new MusicSources(async () => {
      if (++calls === 1) return Response.json([{ ...row, syncedLyrics: '' }]);
      if (cancel) controller.abort();
      return new Response('', { status: 429, headers: { 'Retry-After': '60' } });
    }, 0);
    const lookup = sources.lyrics(track, controller.signal);
    if (cancel) await assert.rejects(lookup, { name: 'AbortError' });
    else assert.equal((await lookup).status, 'plain');
    assert.equal(calls, 2);
  }
});

test('artist results rank special versions below other recordings and open timed lyric listings first', () => {
  const base: SongSummary = { ...track, provider: 'bilibili-video', availability: 'audio-only', album: '投稿' };
  const variants = ['Live', '混音', '加速版', '片段'].map(label => ({ ...base, id: label, title: track.title + ' (' + label + ')' }));
  const plain: SongSummary = { ...base, id: '1', provider: 'lrclib', availability: 'lyrics-only', lyricsKind: 'plain' };
  const timed: SongSummary = { ...plain, id: '2', lyricsKind: 'timed' };
  const all = [...variants, base, plain, timed];
  const rows = workspaceRows([], [], all, track.artist);
  assert.equal(rows[0].track.id, base.id);
  const lyrics = rows.at(-1)!;
  assert.equal(lyrics.kind, 'song');
  assert.deepEqual(lyrics.versions.map(item => item.id), ['2', '1']);
  assert.equal(workspaceRows([], [], all, '测试歌手 现场')[0].track.id, 'Live');
});

test('automatic mode keeps attached timing, falls back on plain lyrics and preserves them on failure', async t => {
  const original = globalThis.fetch;
  t.after(() => { globalThis.fetch = original; });
  const summary: SongSummary = { ...track, provider: 'artist', availability: 'ready', album: '首发' };
  const item = { kind: 'song' as const, key: 'artist:test', track: summary, versions: [summary] };
  let timed = true, attempts = 0;
  globalThis.fetch = async input => {
    if (String(input).endsWith('/lyrics')) { attempts++; return Response.json({ error: 'offline' }, { status: 502 }); }
    return Response.json({ track: { ...summary, lyrics: timed ? { kind: 'timed', text: row.syncedLyrics } : { kind: 'plain', text: row.plainLyrics } } });
  };
  const load = (source: 'auto' | 'recording') => fetchDetail(item, AbortSignal.timeout(3000), undefined, undefined, false, source);
  assert.equal((await load('auto')).result.status, 'timed');
  timed = false;
  assert.equal((await load('recording')).result.status, 'plain');
  assert.equal(attempts, 0);
  const fallback = await load('auto');
  assert.equal(fallback.result.status, 'plain');
  assert.equal(fallback.timing?.status, 'error');
  assert.equal(attempts, 1);
});

test('timing approval follows the corrected title and CID and writes exactly the chosen sidecar', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-confirmed-video-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const frame = Buffer.alloc(417);
  frame.set([0xff, 0xfb, 0x90, 0x64]);
  const audio = Buffer.concat(Array(306).fill(frame));
  const bvid = 'BV1aaaaaaaaa';
  let cid = 1, shortened = false;
  let queries = 0;
  const videos = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => shortened ? audio.subarray(0, 150 * frame.length) : audio },
    request: async () => Response.json({ code: 0, data: { bvid, title: '署名待补', state: 0, rights: { download: 1 }, pages: [
      { page: 1, cid, part: '原始标题', duration: 8 },
    ] } }) });
  const app = await createServer({ localLibraryRoot: root, bilibiliVideos: videos, localLyricSearch: async q => {
    assert.equal(q, '测试曲 测试歌手');
    queries++;
    return [1, 2].map(id => ({ id, title: track.title, artist: track.artist, duration: 8, album: '首发', instrumental: false,
      synced: row.syncedLyrics.replace('01', '0' + id), plain: row.plainLyrics }));
  } });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const request = (mode: string, body: object = {}) => app.inject({ method: 'POST', url: '/api/songs/bilibili-video/' + bvid + '-1/' + mode,
    headers, payload: { manualTitle: track.title, manualArtist: track.artist, ...body } });
  const { timing, timingKey, result, track: recording } = (await request('lyrics')).json();
  assert.equal(result.status, 'plain');
  assert.equal(timing.status, 'review');
  assert.equal(chooseLyrics(timing, undefined, recording)?.mode, 'plain');
  assert.equal(chooseLyrics(timing, 2, recording)?.result.status, 'timed');
  const approved = { timingKey, confirmedTimingId: 2 };
  for (const invalid of [{ ...approved, timingKey: 'expired' }, { ...approved, confirmedTimingId: 42 },
    { ...approved, manualArtist: '其他歌手' }, { ...approved, lyricSource: 'recording' }]) {
    assert.equal((await request('save', invalid)).statusCode, 409);
  }
  cid++;
  assert.equal((await request('save', approved)).statusCode, 409);
  assert.deepEqual(await readdir(root), []);
  cid--;
  shortened = true;
  assert.equal((await request('save', approved)).statusCode, 409);
  assert.deepEqual(await readdir(root), []);
  shortened = false;
  const saved = (await request('save', approved)).json();
  assert.equal(saved.status, 'saved');
  assert.equal(saved.lyrics, '测试歌手/测试曲.lrc');
  assert.equal(await readFile(join(root, saved.lyrics), 'utf8'), timing.candidates[1].synced);
  assert.equal(queries, 1);
});

test('爱与诚 keeps its plain lyric when only a different-length timed release is found', async t => {
  const bvid = 'BV1bbbbbbbbb';
  const videos = new BilibiliDiscovery({ spacing: 0, request: async () => Response.json({ code: 0, data: {
    bvid, title: '待确认标题', state: 0, rights: { download: 0 }, pages: [{ page: 1, cid: 1, part: '原始标题', duration: 222 }],
  } }) });
  const app = await createServer({ bilibiliVideos: videos, localLyricSearch: async query => {
    assert.equal(query, '爱与诚 古巨基');
    return [
      { id: 16574109, title: '愛與誠', artist: '古巨基', duration: 222, album: '最终幻想', instrumental: false,
        synced: '', plain: '测试文本第一句\n测试文本第二句' },
      { id: 16574110, title: '愛與誠', artist: '古巨基', duration: 252, album: '另一发行', instrumental: false,
        synced: '[00:05]测试文本第一句\n[04:00]测试文本第二句', plain: '测试文本第一句\n测试文本第二句' },
    ];
  } });
  t.after(() => app.close());

  const response = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/lyrics`,
    payload: { manualTitle: '爱与诚', manualArtist: '古巨基' } });
  assert.equal(response.statusCode, 200, response.body);
  const { result, timing, timingKey, timingNote, timingAlternatives } = response.json();
  assert.equal(result.status, 'plain');
  assert.equal(result.candidate.id, 16574109);
  assert.equal(result.candidate.title, '愛與誠');
  assert.equal(result.candidate.album, '最终幻想');
  assert.equal(timing, undefined);
  assert.equal(timingKey, undefined);
  assert.equal(timingNote, '找到带时码的候选，但暂时无法确认与当前录音同版。候选版本和时长如下，供核对。');
  assert.deepEqual(timingAlternatives, [{ id: 16574110, title: '愛與誠', artist: '古巨基', album: '另一发行', duration: 252,
    durationDifferenceSeconds: 30 }]);
});

test('a complete low bitrate MP3 cannot pass by carrying a large ID3 tag', async () => {
  const frame = Buffer.alloc(313);
  frame.set([0xff, 0xfb, 0x70, 0x64]);
  const data = Buffer.concat([Buffer.from([73,68,51,3,0,0,0,4,0,0]), Buffer.alloc(65536), ...Array(115).fill(frame)]);
  const response = new Response(data, { headers: { 'content-type': 'audio/mpeg' } });
  await assert.rejects(readCompleteAudio(response, { duration: 3 }, AbortSignal.timeout(1000)), /96 kbps/);
});
