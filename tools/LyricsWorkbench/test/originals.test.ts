import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test, type TestContext } from 'node:test';
import JSZip from 'jszip';
import { createServer } from '../src/server';
import { JamendoCatalog, sha256, songZip } from '../src/songs';
import { inspectOriginal } from '../src/original-audio';
import { embeddedLyrics } from '../src/embedded-lyrics';
import { prepareSongBatch } from '../app/song-downloads';
import type { SongDetail, SongSummary } from '../src/song-types';
import { workspaceRows } from '../src/workbench';

const ffmpeg = { skip: spawnSync('ffmpeg', ['-version']).status === 0 ? false : 'ffmpeg unavailable' };
const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
const synced = '[00:00.20]悄悄出发\n[00:02.20]我们走到桥边\n[00:04.80]天色渐亮';
const artist = '原档歌手', album = '测试唱片';
const searchUrl = '/api/songs?source=originals&q=' + encodeURIComponent(artist);
const signal = new AbortController().signal;
async function fixture(t: TestContext) {
  const root = await mkdtemp(join(tmpdir(), 'tt-originals-'));
  const originalsRoot = join(root, 'source'), localLibraryRoot = join(root, 'saved');
  await Promise.all([mkdir(originalsRoot), mkdir(localLibraryRoot)]);
  let requests = 0;
  const app = await createServer({ originalsRoot, localLibraryRoot, songs: new JamendoCatalog(), localLyricSearch: async () => {
    requests++;
    return [{ id: 42, title: '外部时码', artist, album, duration: 6, synced, plain: '', instrumental: false }];
  } });
  t.after(async () => { await app.close(); await rm(root, { recursive: true, force: true }); });
  const search = async () => {
    const response = await app.inject({ url: searchUrl, headers });
    assert.equal(response.statusCode, 200, response.body);
    assert.ok(!response.body.includes(root) && !response.body.includes('悄悄'));
    return response.json().tracks as SongSummary[];
  };
  const post = (url: string, payload = {}) => app.inject({ method: 'POST', url, headers, payload });
  return { app, search, post, originalsRoot, localLibraryRoot, get requests() { return requests; } };
}

async function synth(root: string, title: string, codec: 'flac' | 'aac' | 'alac', lyrics?: string, bitrate = '224k') {
  const path = join(root, title + (codec === 'flac' ? '.flac' : '.m4a'));
  execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=6', '-ac', '2',
    '-metadata', 'artist=' + artist, '-metadata', 'title=' + title, '-metadata', 'album=' + album,
    ...(lyrics ? ['-metadata', 'lyrics=' + lyrics] : []), '-c:a', codec, ...(codec === 'aac' ? ['-b:a', bitrate] : []), path]);
  return readFile(path);
}

test('授权原档只在本机可见，播放支持 Range，保存与混合打包保留 FLAC、ALAC 和 AAC 的全部原字节', ffmpeg, async t => {
  const f = await fixture(t);
  const bytes = new Map<string, Buffer>();
  for (const codec of ['flac', 'alac', 'aac'] as const) {
    bytes.set(codec, await synth(f.originalsRoot, codec, codec, codec === 'flac' ? undefined : synced));
  }
  await writeFile(join(f.originalsRoot, 'flac.lrc'), synced);
  await symlink(join(f.originalsRoot, 'flac.flac'), join(f.originalsRoot, 'link.flac'));
  const songs = await f.search();
  assert.equal(songs.length, 3);
  assert.equal((await f.app.inject({ url: searchUrl, headers: { host: 'example.com' } })).statusCode, 403);
  assert.ok(!(await f.app.inject({ url: '/api/songs?q=a', headers: { host: 'example.com' } })).body.includes('originals'));
  const video: SongSummary = { ...songs[0], provider: 'bilibili-video', availability: 'audio-only', acceptsTiming: false };
  assert.equal(workspaceRows([], [], [video, ...songs], artist).at(-1)?.key, 'bilibili-video:' + video.id);
  for (const song of songs) {
    const url = '/api/songs/originals/' + song.id;
    assert.equal(song.availability, 'ready');
    assert.equal((await f.app.inject({ url, headers: { host: 'evil.example' } })).statusCode, 403);
    const { track } = (await f.app.inject({ url, headers })).json();
    assert.equal(track.lyrics.text, synced);
    const preview = await f.app.inject({ url: track.previewUrl, headers: { ...headers, range: 'bytes=0-16' } });
    assert.equal(preview.statusCode, 206);
    assert.deepEqual(preview.rawPayload, bytes.get(song.title)!.subarray(0, 17));
    if (song.audioFormat === 'm4a') {
      const compat = await f.app.inject({ url: track.previewUrl + '?preview=flac', headers: { ...headers, range: 'bytes=0-3' } });
      assert.equal(compat.statusCode, 206, compat.body);
      assert.equal(compat.body, 'fLaC');
      assert.equal(compat.headers['content-type'], 'audio/flac');
    }
    const saved = await f.post(url + '/save');
    assert.equal(saved.json().status, 'saved', saved.body);
    assert.deepEqual(await readFile(join(f.localLibraryRoot, saved.json().audio)), bytes.get(song.title));
    assert.equal(await readFile(join(f.localLibraryRoot, saved.json().lyrics), 'utf8'), synced);
    assert.equal((await f.post(url + '/save')).json().status, 'exists');
  }
  const batch = await prepareSongBatch(songs, signal, () => {}, async path => {
    const res = await f.post(path);
    return new Response(new Uint8Array(res.rawPayload), { status: res.statusCode, headers: { 'Content-Type': String(res.headers['content-type']) } });
  });
  assert.equal(batch.completed.length, 3, batch.error?.message);
  const archive = await JSZip.loadAsync(await batch.archive!.arrayBuffer());
  const { tracks } = JSON.parse(await archive.file('manifest.json')!.async('string'));
  for (const { audio, lyrics, title } of tracks) {
    assert.equal(audio.format, title === 'flac' ? 'flac' : 'm4a');
    assert.equal(audio.file, lyrics.file.replace(/lrc$/, audio.format));
    assert.deepEqual(await archive.file(audio.file)!.async('nodebuffer'), bytes.get(title));
  }
  assert.equal(f.requests, 0);
});

test('原档缺少同步歌词时只允许使用本次录音的已确认候选，失效或跨曲的选择拒绝写入', ffmpeg, async t => {
  const f = await fixture(t);
  await synth(f.originalsRoot, '外部时码', 'alac', '悄悄出发\n我们走到桥边\n天色渐亮');
  await synth(f.originalsRoot, '另一首', 'flac');
  const songs = await f.search();
  const url = (title: string) => '/api/songs/originals/' + songs.find(s => s.title === title)!.id;
  const path = url('外部时码');
  assert.equal((await f.post(path + '/save')).statusCode, 409);
  const found = (await f.post(path + '/lyrics')).json();
  assert.equal(found.timing.candidates[0].id, 42);
  const confirm = { timingKey: found.timingKey, confirmedTimingId: 42 };
  assert.equal((await f.post(url('另一首') + '/save', confirm)).statusCode, 409);
  assert.equal((await f.post(path + '/download', { ...confirm, confirmedTimingId: 41 })).statusCode, 409);
  assert.deepEqual(await readdir(f.localLibraryRoot), []);
  assert.equal((await f.post(path + '/download', confirm)).statusCode, 200);
  assert.equal((await f.post(path + '/save', confirm)).json().status, 'saved');
  await writeFile(join(f.originalsRoot, '外部时码.m4a'), 'changed');
  assert.equal((await f.post(path + '/save', confirm)).statusCode, 409);
});

test('本地音频内嵌 LRC 可离线提取，不覆盖外置歌词，不修改源文件', ffmpeg, async t => {
  const f = await fixture(t);
  const bytes = await synth(f.localLibraryRoot, '歌', 'flac', synced);
  const [song] = (await f.app.inject({ url: '/api/local-library?q=' + encodeURIComponent(artist), headers })).json().tracks;
  const { track, result } = (await f.post('/api/local-library/' + song.id + '/lyrics', { searchTiming: true })).json();
  assert.equal(track.embeddedLyrics, true);
  assert.equal(result.status, 'timed');
  const tracks = [{ id: song.id, candidateId: result.candidate.id, confirmed: false }];
  assert.equal((await f.post('/api/local-library/save', { tracks })).json().results[0].status, 'saved');
  assert.equal(await readFile(join(f.localLibraryRoot, '歌.lrc'), 'utf8'), synced);
  assert.deepEqual(await readFile(join(f.localLibraryRoot, '歌.flac')), bytes);
  assert.equal(f.requests, 0);
});

test('内嵌歌词拒绝同候选污染、坏时码、相互冲突的时间轴', () => {
  const track = { id: '1', title: '歌', artist, albums: [album], duration: 6 };
  const tag = { id: 'LYRICS', value: synced };
  for (const other of ['<html>歌词</html>', '[00:07]超时', synced.replace('00:00', '00:01')]) {
    assert.equal(embeddedLyrics({ vorbis: [tag, { id: 'UNSYNCEDLYRICS', value: other }] }, track), undefined);
  }
});

test('整曲不使用错版标签或只有开头的内嵌时间轴，保留有效毫秒 SYLT', () => {
  const track = { id: '1', title: '歌', artist, albums: [album], duration: 180 };
  for (const value of [synced, '[ar:另一位歌手]\n' + synced + '\n[01:30]中间\n[02:30]结尾']) {
    assert.equal(embeddedLyrics({ vorbis: [{ id: 'LYRICS', value }] }, track), undefined);
  }
  const value = { contentType: 1, timeStampFormat: 2, syncText: [
    { timestamp: 1234, text: '开头' }, { timestamp: 91000, text: '中间' }, { timestamp: 155000, text: '结尾' }] };
  const found = embeddedLyrics({ 'ID3v2.4': [{ id: 'SYLT', value }] }, track);
  assert.equal(found?.synced, '[00:01.234]开头\n[01:31.000]中间\n[02:35.000]结尾');
});

test('拒绝低码率 AAC、伪装格式、残缺 FLAC 和音频与标签时长冲突', ffmpeg, async t => {
  const f = await fixture(t);
  const aac = await synth(f.originalsRoot, '低码率', 'aac', synced, '64k');
  const flac = await synth(f.originalsRoot, '整轨', 'flac', synced);
  const songs = await f.search();
  const track = songs.find(s => s.title === '整轨') as SongDetail;
  const low = await f.post('/api/songs/originals/' + songs.find(s => s.title === '低码率')!.id + '/save');
  assert.match(low.body, /128 kbps/);
  await assert.rejects(inspectOriginal(aac, track, signal));
  await assert.rejects(inspectOriginal(flac.subarray(0, flac.length / 2), track, signal));
  await assert.rejects(inspectOriginal(flac, { ...track, duration: 15 }, signal));
  assert.deepEqual(await readdir(f.localLibraryRoot), []);
});

test('Jamendo 仅按独立 FLAC 授权摘要取整轨，拒绝用其他格式或不同摘要替代', ffmpeg, async t => {
  const f = await fixture(t);
  const data = await synth(f.originalsRoot, '整轨', 'flac');
  const catalog = (digest: string) => new JamendoCatalog({ clientId: 'test', allowBundles: true, spacing: 0,
    approvedFlacHashes: { '42': digest }, approvedTrackHashes: { '42': sha256(data) }, fetcher: async url => {
      const request = new URL(String(url));
      if (request.hostname !== 'api.jamendo.com') return new Response(new Uint8Array(data), { headers: { 'Content-Type': 'audio/flac' } });
      assert.equal(request.searchParams.get('audiodlformat'), 'flac');
      return Response.json({ headers: { status: 'success', code: 0 }, results: [{ id: '42', name: '整轨', artist_name: artist,
        album_name: album, album_id: '7', duration: 6, audiodownload_allowed: true, lyrics: synced,
        license_ccurl: 'https://creativecommons.org/licenses/by/3.0/', audiodownload: 'https://storage.jamendo.com/42' }] });
    } });
  const zip = await JSZip.loadAsync((await songZip(catalog(sha256(data)), '42', signal)).body);
  assert.deepEqual(await zip.file(artist + '/' + album + '/' + artist + ' - 整轨.flac')!.async('nodebuffer'), data);
  await assert.rejects(songZip(catalog('0'.repeat(64)), '42', signal), /不一致/);
});
