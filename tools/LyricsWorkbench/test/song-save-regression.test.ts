import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { videoSongIdentity } from '../src/video-lyrics';
import { saveSongLocally } from '../src/song-local-save';
import { tagSongMp3 } from '../src/song-metadata';
import { BilibiliDiscovery } from '../src/bilibili-discovery';
import { createServer } from '../src/server';
import { MusicSources } from '../src/providers';
import type { SongDetail, SongSummary } from '../src/song-types';
import { videoMetadataPayload, videoArtistRequests } from '../app/workbench-save-confirmation';
const recording: SongDetail = { provider: 'bilibili-video', id: 'BV1FPjy6TEiE-1', title: '晴天', artist: '周杰伦', album: '合集 · 第 1 P', duration: 270,
  availability: 'audio-only', sourceUrl: 'https://www.bilibili.com/video/BV1FPjy6TEiE/', licenseUrl: null, previewUrl: null, lyrics: null };
test('real Jay Chou numbered posts keep performer and song separate', () => {
  assert.deepEqual(videoSongIdentity('001.周杰伦-晴天', '【周杰伦】50首精选合集/后台播放/无损音质'), { title: '晴天', artist: '周杰伦' });
  assert.deepEqual(videoSongIdentity('1.兰亭序', '【4K Hi-Res】周杰伦无损音质动态歌词合集'), { title: '兰亭序', artist: '周杰伦' });
  assert.deepEqual(videoSongIdentity('周杰倫-七里香'), { title: '七里香', artist: '周杰伦' });
});
test('mixed collections never invent one performer', () => {
  assert.deepEqual(videoSongIdentity('1.兰亭序', '【周杰伦、林俊杰合集】'), { title: '兰亭序', artist: '' });
});
test('editorial collection names are not used as performer credits', () => {
  for (const parent of ['盘点李健的经典歌曲合集', '【回顧李健合集】', '細數李健金曲大全']) {
    assert.deepEqual(videoSongIdentity('5.异乡人', parent), { title: '异乡人', artist: '' });
    assert.deepEqual(videoSongIdentity('6.当你老了 - 李健', parent), { title: '当你老了 - 李健', artist: '', videoTitleUncertain: true });
  }
  assert.deepEqual(videoSongIdentity('5.异乡人', '李健经典歌曲合集'), { title: '异乡人', artist: '李健' });
});
test('an explicitly matched video lyric without verified timing leaves the audio awaiting an LRC', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-regression-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const result = await saveSongLocally(root, { ...recording, lyrics: { kind: 'plain', text: `測試歌詞
第二行` } }, Buffer.from('fixture-recording'));
  assert.equal(result.audio, '周杰伦/晴天.mp3');
  assert.equal(result.lyrics, undefined);
  assert.equal(result.lyricsIssue, 'unsynced');
  assert.deepEqual(await readdir(join(root, '周杰伦')), ['晴天.mp3']);
});
test('manually arranged audio remains byte-identical on same-name conflicts', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-manual-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  await mkdir(join(root, '周杰伦'));
  await writeFile(join(root, '周杰伦/周杰伦 - 晴天.mp3'), 'my different recording');
  const result = await saveSongLocally(root, { ...recording, lyrics: { kind: 'plain', text: 'matched words' } }, Buffer.from('provider recording'));
  assert.equal(result.status, 'conflict');
  assert.equal(await readFile(join(root, '周杰伦/周杰伦 - 晴天.mp3'), 'utf8'), 'my different recording');
  assert.deepEqual(await readdir(join(root, '周杰伦')), ['周杰伦 - 晴天.mp3']);
});

async function videoSaveFixture(t: import('node:test').TestContext) {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-video-dedupe-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const audio = (marker: number) => Buffer.concat(Array.from({ length: 306 }, () => {
    const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]); frame[50] = marker; return frame;
  }));
  const current = audio(1), different = audio(2);
  const track = { provider: 'bilibili-video', id: 'BV1WCdhYgEmm-1', title: '天后', artist: '陈势安' } as const;
  let fetches = 0;
  const bilibiliVideos = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => { fetches++; return current; } },
    request: async () => Response.json({ code: 0, data: { bvid: 'BV1WCdhYgEmm',
      title: '精选【陈势安】经典歌曲合集！分集播放，带歌词，无损音质，推荐收藏！！！',
      state: 0, rights: { download: 1 }, pages: [{ page: 1, cid: 31, part: '天后-陈势安', duration: 8 },
        { page: 2, cid: 32, part: '心之所往-陈势安', duration: 8 }] } }) });
  let lyricSearches = 0;
  const app = await createServer({ bilibiliVideos, localLibraryRoot: root, localLyricSearch: async () => { lyricSearches++; return []; } });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const place = async (folder: string, name: string, bytes: Buffer) => {
    const dir = join(root, folder);
    await mkdir(dir, { recursive: true });
    await writeFile(join(dir, `${name}.mp3`), bytes);
    await writeFile(join(dir, `${name}.lrc`), '测试原歌词');
  };
  const save = async (payload = {}) => {
    const res = await app.inject({ method: 'POST', url: `/api/songs/${track.provider}/${track.id}/save`, headers, payload });
    assert.equal(res.statusCode, 200, res.body);
    return res.json();
  };
  return { root, track, current, different, place, save, fetches: () => fetches, lyricSearches: () => lyricSearches };
}

test('numbered Wang Leehom parts save to one artist directory instead of song directories', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-numbered-parts-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1WCdhYgEmm';
  const parts = [[1, '天地龍鱗'], [12, '唯一'], [3, '我們的歌'], [17, '改變自己']] as const;
  const bilibiliVideos = new BilibiliDiscovery({ spacing: 0,
    media: { available: true, audio: async () => Buffer.from('fixture recording') },
    request: async () => Response.json({ code: 0, data: {
      bvid, title: '【4K】王力宏經典合集', state: 0, rights: { download: 1 },
      pages: parts.map(([page, title]) => ({ page, cid: 100 + page, duration: 200, part: `${String(page).padStart(2, '0')} 王力宏 - ${title}` })),
    } }) });
  const app = await createServer({ bilibiliVideos, localLibraryRoot: root });
  t.after(() => app.close());
  for (const [page, title] of parts) {
    const res = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-${page}/save`,
      headers: { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' }, payload: { lyricSource: 'recording' } });
    assert.equal(res.statusCode, 200, res.body);
    assert.equal(res.json().audio, `王力宏/${title}.mp3`);
    assert.equal(res.json().status, 'saved');
  }
  assert.deepEqual(await readdir(root), ['王力宏']);
  assert.deepEqual((await readdir(join(root, '王力宏'))).sort(), parts.map(([, title]) => `${title}.mp3`).sort());
});

test('Yang Qianhua parts save under the artist directory with song-title filenames', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-yang-qianhua-parts-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1WCdhYgEmm';
  const parts = [
    [1, '野孩子'],
    [2, '可惜我是水瓶座'],
    [3, '处处吻'],
    [4, '小城大事'],
  ] as const;
  const frame = Buffer.alloc(417);
  frame.set([0xff, 0xfb, 0x90, 0x64]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const headline = '怀旧歌曲精选合集';
  const bilibiliVideos = new BilibiliDiscovery({
    spacing: 0,
    media: { available: true, audio: async () => audio },
    request: async input => new URL(String(input)).pathname.endsWith('/all/v2')
      ? Response.json({ code: 0, data: { result: [{ result_type: 'video', data: [
        { bvid, title: headline, typename: '音乐综合', duration: '20:00' },
      ] }] } })
      : Response.json({ code: 0, data: { bvid, title: headline, state: 0, rights: { download: 1 },
        pages: parts.map(([page, title]) => ({ page, cid: 100 + page, duration: 200, part: `杨千嬅 - ${title}` })),
      } }),
  });
  const musicSources = new MusicSources(async input => new URL(String(input)).hostname === 'musicbrainz.org'
    ? Response.json({ artists: [{ id: 'test-artist', name: '杨千嬅', aliases: [{ name: 'Miriam Yeung' }] }] })
    : Response.json([]), 0);
  const app = await createServer({ bilibiliVideos, localLibraryRoot: root, musicSources });
  t.after(() => app.close());
  const search = await app.inject('/api/songs?source=bilibili-video&q=Miriam+Yeung');
  const tracks = search.json().tracks as SongSummary[];
  assert.equal(search.statusCode, 200, search.body);
  assert.equal(videoArtistRequests(tracks).length, 0);
  assert.equal(tracks.length, 4);
  for (const [page, title] of parts) {
    const path = `/api/songs/bilibili-video/${bvid}-${page}`;
    const row = tracks.find(track => track.id === `${bvid}-${page}`)!;
    assert.deepEqual([row.title, row.artist], [title, '杨千嬅']);
    const detail = await app.inject(`${path}?videoSearchContext=${row.videoSearchContext}`);
    assert.deepEqual([detail.json().track.title, detail.json().track.artist], [title, '杨千嬅']);
    const response = await app.inject({ method: 'POST', url: `${path}/save`,
      headers: { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' }, payload: { lyricSource: 'recording', ...videoMetadataPayload(row) } });
    assert.equal(response.statusCode, 200, response.body);
    assert.equal(response.json().audio, `杨千嬅/${title}.mp3`);
    assert.equal(response.json().status, 'saved');
  }
  assert.deepEqual(await readdir(root), ['杨千嬅']);
  assert.deepEqual((await readdir(join(root, '杨千嬅'))).sort(), parts.map(([, title]) => `${title}.mp3`).sort());
  const { parseBuffer } = await import('music-metadata');
  for (const [, title] of parts) {
    const { common } = await parseBuffer(await readFile(join(root, '杨千嬅', `${title}.mp3`)), { mimeType: 'audio/mpeg' });
    assert.equal(common.title, title);
    assert.equal(common.artist, '杨千嬅');
  }
});

test('saving a video in recording-only mode saves audio without searching an external lyric source', async t => {
  const f = await videoSaveFixture(t);
  const res = await f.save({ lyricSource: 'recording' });
  assert.equal(res.status, 'saved');
  assert.equal(res.audio, '陈势安/天后.mp3');
  assert.equal(res.lyrics, undefined);
  assert.equal(res.lyricsIssue, 'missing');
  assert.deepEqual(await readdir(join(f.root, '陈势安')), ['天后.mp3']);
  assert.equal(f.fetches(), 1);
  assert.equal(f.lyricSearches(), 0);
});

test('a source-tagged video with wrong legacy title and artist is reused at its actual location', async t => {
  const f = await videoSaveFixture(t);
  const old = tagSongMp3(f.current, { ...f.track, title: '天后-陈势安', artist: '经典' });
  await f.place('旧分类', '我改过的文件名', old);
  assert.deepEqual(await f.save(), { status: 'exists', audio: '旧分类/我改过的文件名.mp3', lyrics: '旧分类/我改过的文件名.lrc', lyricsKind: 'plain' });
  assert.equal(f.fetches(), 0);
  assert.deepEqual(await readdir(f.root), ['旧分类']);
  assert.deepEqual(await readFile(join(f.root, '旧分类/我改过的文件名.mp3')), old);
});

test('multiple copies with the same source ID are flagged without writing or choosing a path', async t => {
  const f = await videoSaveFixture(t);
  const old = tagSongMp3(f.current, { ...f.track, artist: '旧署名' });
  await f.place('旧目录一', '文件一', old);
  await f.place('旧目录二', '文件二', old);
  assert.deepEqual(await f.save(), { status: 'conflict' });
  assert.equal(f.fetches(), 0);
  assert.deepEqual((await readdir(f.root)).sort(), ['旧目录一', '旧目录二']);
});

test('an equally long recording from a different video is not mistaken for the requested video', async t => {
  const f = await videoSaveFixture(t);
  const other = tagSongMp3(f.different, { ...f.track, id: 'BV1FPjy6TEiE-1' });
  await f.place('收藏', '另一个版本', other);
  const result = await f.save();
  assert.equal(result.status, 'saved');
  assert.equal(result.audio, '陈势安/天后.mp3');
  assert.equal(f.fetches(), 1);
  assert.deepEqual(await readFile(join(f.root, '收藏/另一个版本.mp3')), other);
});

test('a different recording in the intended slot is a conflict even if it already has a sidecar', async t => {
  const f = await videoSaveFixture(t);
  const other = tagSongMp3(f.different, { title: f.track.title, artist: f.track.artist });
  await f.place('陈势安', '天后', other);
  assert.deepEqual(await f.save(), { status: 'conflict' });
  assert.equal(f.fetches(), 1);
  assert.deepEqual(await readFile(join(f.root, '陈势安/天后.mp3')), other);
  assert.equal(await readFile(join(f.root, '陈势安/天后.lrc'), 'utf8'), '测试原歌词');
});

test('an untagged copy moved by the user is reused only after comparing its MP3 audio', async t => {
  const f = await videoSaveFixture(t);
  const metadata = { title: f.track.title, artist: f.track.artist };
  await f.place('收藏', '一个副本', tagSongMp3(f.current, metadata));
  await f.place('收藏', '另一录音', tagSongMp3(f.different, metadata));
  assert.deepEqual(await f.save(), { status: 'exists', audio: '收藏/一个副本.mp3', lyrics: '收藏/一个副本.lrc', lyricsKind: 'plain' });
  assert.equal(f.fetches(), 1);
  assert.deepEqual(await readdir(f.root), ['收藏']);
});

test('editing the title still recognizes an untagged recording under its original clean title', async t => {
  const f = await videoSaveFixture(t);
  const bytes = tagSongMp3(f.current, { title: f.track.title, artist: f.track.artist });
  await f.place('收藏', '之前的文件名', bytes);
  const saved = await f.save({ manualTitle: '天后（修正）', lyricSource: 'recording' });
  assert.equal(saved.status, 'exists');
  assert.equal(saved.audio, '收藏/之前的文件名.mp3');
  assert.equal(f.fetches(), 1, 'compare the audio data before reusing an untagged file');
  assert.deepEqual(await readFile(join(f.root, saved.audio)), bytes);
  assert.deepEqual(await readdir(f.root), ['收藏']);
});

test('a real video save embeds title, artist and post cover and follows a manually renamed copy', async t => {
  const { BilibiliDiscovery } = await import('../src/bilibili-discovery');
  const { createServer } = await import('../src/server');
  const { parseBuffer } = await import('music-metadata');
  const { rename } = await import('node:fs/promises');
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-assets-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const cover = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/c2kAAAAASUVORK5CYII=', 'base64');
  let audioRequests = 0;
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => { audioRequests++; return audio; } },
    request: async input => {
      const url = new URL(String(input));
      if (url.hostname === 'i0.hdslb.com') return new Response(new Uint8Array(cover), { headers: { 'content-type': 'image/png' } });
      return Response.json({ code: 0, data: { bvid: 'BV1FPjy6TEiE', title: '周杰伦-晴天', pic: 'http://i0.hdslb.com/bfs/archive/test.png',
        state: 0, rights: { download: 1 }, pages: [{ page: 1, cid: 31, part: '周杰伦-晴天', duration: 8 }] } });
    } });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root,
    localLyricSearch: async () => [{ id: 101, title: '晴天', artist: '周杰伦', album: '叶惠美', duration: 8, instrumental: false, synced: '[00:01]測試歌詞', plain: '' }] });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const save = () => app.inject({ method: 'POST', url: '/api/songs/bilibili-video/BV1FPjy6TEiE-1/save', headers, payload: {} });
  const response = await save();
  assert.equal(response.statusCode, 200, response.body);
  const saved = response.json();
  assert.equal(saved.audio, '周杰伦/晴天.mp3');
  assert.equal(saved.lyrics, undefined);
  assert.equal(saved.lyricsIssue, 'unsynced');
  const { LocalMusicLibrary } = await import('../src/local-library');
  const library = new LocalMusicLibrary(root, async () => []);
  const scanned = await library.search(['周杰伦']);
  assert.equal(scanned.tracks[0].confirmTiming, true, 'tagged video downloads must retain the unverified-timing safety boundary');
  const bytes = await readFile(join(root, saved.audio));
  const metadata = await parseBuffer(bytes, { mimeType: 'audio/mpeg' });
  assert.equal(metadata.common.title, '晴天');
  assert.equal(metadata.common.artist, '周杰伦');
  assert.equal(metadata.common.picture?.[0].format, 'image/png');
  assert.deepEqual(metadata.common.picture?.[0].data, new Uint8Array(cover));
  await mkdir(join(root, '周杰伦/我的收藏'));
  await rename(join(root, saved.audio), join(root, '周杰伦/我的收藏/晴天（自定义）.mp3'));
  const again = await save();
  assert.equal(again.json().status, 'exists', again.body);
  assert.equal(again.json().audio, '周杰伦/我的收藏/晴天（自定义）.mp3');
  assert.deepEqual(await readFile(join(root, again.json().audio)), bytes);
  assert.equal(audioRequests, 1, 'a renamed source-tagged recording must not be downloaded again');
});

test('unidentified video performers are rejected instead of creating an unknown artist folder', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-unknown-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  await assert.rejects(saveSongLocally(root, { ...recording, artist: '' }, Buffer.from('audio')), /歌手/);
  assert.deepEqual(await readdir(root), []);
});

test('an explicitly credited decorated single uses song credits rather than the upload headline for saving', async () => {
  const { BilibiliDiscovery } = await import('../src/bilibili-discovery');
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => Buffer.from('audio') },
    request: async () => Response.json({ code: 0, data: { bvid: 'BV1FPjy6TEiE', title: '【4K Hi-Res】《告白气球》——周杰伦',
      state: 0, rights: { download: 1 }, pages: [{ page: 1, cid: 31, part: '告白气球', duration: 214 }] } }) });
  const { track } = await discovery.mp3Source('BV1FPjy6TEiE-1', new AbortController().signal);
  assert.equal(track.artist, '周杰伦');
  assert.equal(track.title, '告白气球');
});

test('cover URLs cannot reach arbitrary hosts, local addresses or redirects', async () => {
  const { bilibiliCoverUrl } = await import('../src/song-metadata');
  for (const url of ['http://127.0.0.1/private.jpg', 'https://evil.example/a.png', 'https://i0.hdslb.com@evil.example/bfs/a.jpg',
    'https://i0.hdslb.com:9443/bfs/a.jpg', 'file:///etc/passwd']) assert.equal(bilibiliCoverUrl(url), undefined);
  assert.equal(bilibiliCoverUrl('http://i0.hdslb.com/bfs/archive/a.jpg'), 'https://i0.hdslb.com/bfs/archive/a.jpg');
});

test('legacy untagged artist-prefixed filenames remain discoverable after manual moves', async t => {
  const { LocalMusicLibrary } = await import('../src/local-library');
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-legacy-moved-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  await mkdir(join(root, '周杰伦/我的收藏'), { recursive: true });
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  await writeFile(join(root, '周杰伦/我的收藏/周杰伦-七里香.mp3'), Buffer.concat(Array.from({ length: 306 }, () => frame)));
  const scanned = await new LocalMusicLibrary(root, async () => []).search(['周杰伦']);
  assert.equal(scanned.tracks[0].title, '七里香');
  assert.equal(scanned.tracks[0].file, '周杰伦/我的收藏/周杰伦-七里香.mp3');
  assert.equal(scanned.tracks[0].confirmTiming, true);
});

test('an invalid or unavailable post cover does not prevent tagged audio or write invalid pictures', async () => {
  const { BilibiliDiscovery } = await import('../src/bilibili-discovery');
  const { parseBuffer } = await import('music-metadata');
  for (const mode of ['invalid', 'unavailable', 'untrusted']) {
    let coverRequests = 0;
    const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
    const bytes = Buffer.concat(Array.from({ length: 306 }, () => frame));
    const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => bytes }, request: async input => {
      const url = new URL(String(input));
      if (url.pathname.startsWith('/bfs/')) {
        coverRequests++;
        return mode === 'invalid' ? new Response('html, not an image', { headers: { 'content-type': 'image/jpeg' } }) : new Response(null, { status: 302, headers: { location: 'http://127.0.0.1/private' } });
      }
      return Response.json({ code: 0, data: { bvid: 'BV1FPjy6TEiE', title: '周杰伦-晴天', pic: mode === 'untrusted' ? 'http://127.0.0.1/bfs/a.jpg' : 'https://i0.hdslb.com/bfs/a.jpg',
        state: 0, rights: { download: 1 }, pages: [{ page: 1, cid: 31, part: '晴天', duration: 8 }] } });
    } });
    const source = await discovery.mp3Source('BV1FPjy6TEiE-1', new AbortController().signal);
    const metadata = await parseBuffer(await source.audio(), { mimeType: 'audio/mpeg' });
    assert.equal(metadata.common.artist, '周杰伦');
    assert.equal(metadata.common.picture?.length ?? 0, 0);
    assert.equal(source.coverIssue, mode === 'untrusted' ? 'missing' : 'unavailable');
    assert.equal(coverRequests, mode === 'untrusted' ? 0 : 1);
  }
});

test('a credited 许嵩 collection saves 素颜 by title and recognizes the old tagged filename', async t => {
  const { BilibiliDiscovery } = await import('../src/bilibili-discovery');
  const { createServer } = await import('../src/server');
  const { tagSongMp3 } = await import('../src/song-metadata');
  const { parseBuffer } = await import('music-metadata');
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-duet-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const bytes = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const bvid = 'BV1k3411f7mX', id = `${bvid}-3`;
  let downloads = 0;
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => { downloads++; return bytes; } },
    request: async () => Response.json({ code: 0, data: { bvid, title: '许嵩经典歌曲合集', state: 0, rights: { download: 1 },
      pages: [{ page: 1, cid: 1, part: '灰色头像', duration: 8 }, { page: 3, cid: 3, part: '素颜-许嵩/何曼婷', duration: 8 }] } }) });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root,
    localLyricSearch: async () => [{ id: 31, title: '素颜', artist: '许嵩', album: '', duration: 8, instrumental: false, synced: '', plain: '合成测试唱词' }] });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const request = (mode: string) => app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${id}/${mode}`, headers, payload: {} });
  const detail = await app.inject({ url: `/api/songs/bilibili-video/${id}` });
  assert.equal(detail.json().track.title, '素颜');
  const result = await request('save');
  assert.equal(result.statusCode, 200, result.body);
  assert.equal(result.json().audio, '许嵩/素颜.mp3');
  assert.equal(result.json().lyrics, undefined);
  assert.equal(result.json().lyricsIssue, 'unsynced');
  const embedded = await parseBuffer(await readFile(join(root, '许嵩/素颜.mp3')), { mimeType: 'audio/mpeg' });
  assert.equal(embedded.common.title, '素颜');
  assert.equal(embedded.common.artist, '许嵩');
  const attachment = await request('mp3');
  assert.equal(attachment.statusCode, 200, attachment.body);
  assert.match(decodeURIComponent(String(attachment.headers['content-disposition'])), /filename\*=UTF-8''素颜\.mp3$/);

  await rm(join(root, '许嵩/素颜.mp3'));
  const legacyStem = '许嵩/收藏/许嵩 - 素颜-许嵩 何曼婷';
  await mkdir(join(root, '许嵩/收藏'));
  await writeFile(join(root, `${legacyStem}.mp3`), tagSongMp3(bytes, { title: '素颜-许嵩/何曼婷', artist: '许嵩', id, provider: 'bilibili-video' }));
  await writeFile(join(root, `${legacyStem}.lrc`), '已有歌词');
  const again = (await request('save')).json();
  assert.equal(again.status, 'exists');
  assert.equal(again.audio, `${legacyStem}.mp3`);
  assert.equal(await readFile(join(root, again.lyrics), 'utf8'), '已有歌词');
  assert.equal(downloads, 2, 'one local save and one browser attachment; no download for the existing copy');
  assert.deepEqual(await readdir(join(root, '许嵩')), ['收藏']);
});

test('credit parsing leaves an uncredited slash title and a recording version intact', async () => {
  const { videoSongIdentity } = await import('../src/video-lyrics');
  const album = '许嵩经典歌曲合集';
  assert.deepEqual(videoSongIdentity('黑/白 - 许嵩', album), { title: '黑/白', artist: '许嵩' });
  assert.deepEqual(videoSongIdentity('许嵩/何曼婷 - 素颜（Live）', album), { title: '素颜（Live）', artist: '许嵩' });
  assert.deepEqual(videoSongIdentity('灰色头像 - 无损/高清', album), { title: '灰色头像 - 无损/高清', artist: '许嵩' });
});

test('the 陈势安 collection saves 天后 under the credited artist, not the tag 经典', async t => {
  const { BilibiliDiscovery } = await import('../src/bilibili-discovery');
  const { createServer } = await import('../src/server');
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-chen-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1WCdhYgEmm';
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => Buffer.from('test MP3 payload') },
    request: async () => Response.json({ code: 0, data: { bvid, state: 0, rights: { download: 1 },
      title: '精选【陈势安】经典歌曲合集！分集播放，带歌词，无损音质，推荐收藏！！！',
      pages: [{ page: 1, cid: 11, part: '天后-陈势安', duration: 291 }, { page: 2, cid: 12, part: '心之所往 - 陈势安-', duration: 184 }] } }) });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root, localLyricSearch: async () => [] });
  t.after(() => app.close());
  const result = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/save`,
    headers: { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' }, payload: {} });
  assert.equal(result.statusCode, 200, result.body);
  assert.equal(result.json().audio, '陈势安/天后.mp3');
  assert.deepEqual(await readdir(root), ['陈势安']);
  assert.deepEqual(await readdir(join(root, '陈势安')), ['天后.mp3']);
});

test('a Zhang Jie part credit is not overwritten by a song name in the collection title', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-zhangjie-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1zJieTes01';
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const bytes = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => bytes },
    request: async () => Response.json({ code: 0, data: { bvid, title: '铭记华语歌曲合集', state: 0, rights: { download: 1 },
      pages: [{ page: 1, cid: 31, part: '张杰 - 铭记', duration: 250 }, { page: 2, cid: 32, part: '张杰 - 天下', duration: 219 }] } }) });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root, localLyricSearch: async () => [] });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const detail = await app.inject({ url: `/api/songs/bilibili-video/${bvid}-1` });
  assert.equal(detail.json().track.title, '铭记');
  assert.equal(detail.json().track.artist, '张杰');
  const saved = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/save`, headers, payload: {} });
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().audio, '张杰/铭记.mp3');
  const { parseBuffer } = await import('music-metadata');
  const metadata = await parseBuffer(await readFile(join(root, '张杰/铭记.mp3')), { mimeType: 'audio/mpeg' });
  assert.equal(metadata.common.title, '铭记');
  assert.equal(metadata.common.artist, '张杰');
});

test('an unspaced Wang Leehom single credit is recognized and saved under the artist folder', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-wang-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1WangLiHon';
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => Buffer.from('test MP3 payload') },
    request: async input => new URL(String(input)).pathname === '/x/web-interface/search/all/v2'
      ? Response.json({ code: 0, data: { result: [{ result_type: 'video', data: [{ bvid, title: '天地龙鳞-王力宏', typename: '音乐综合', duration: '3:37', author: '测试投稿者' }] }] } })
      : Response.json({ code: 0, data: { bvid, state: 0, rights: { download: 1 }, title: '天地龙鳞-王力宏',
        pages: [{ page: 1, cid: 11, part: '天地龙鳞-王力宏', duration: 217 }] } }) });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root, localLyricSearch: async () => [] });
  t.after(() => app.close());
  const search = await app.inject(`/api/songs?source=bilibili-video&q=${encodeURIComponent('天地龙鳞-王力宏')}`);
  assert.equal(search.json().tracks[0].title, '天地龙鳞');
  assert.equal(search.json().tracks[0].artist, '王力宏');
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const detail = await app.inject({ url: `/api/songs/bilibili-video/${bvid}-1` });
  assert.equal(detail.json().track.title, '天地龙鳞');
  assert.equal(detail.json().track.artist, '王力宏');
  const saved = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/save`, headers, payload: {} });
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().audio, '王力宏/天地龙鳞.mp3');
  assert.deepEqual(await readdir(root), ['王力宏']);
});

test('a song-title search uses the independent track credit and sends the same identity to download and save', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-save-song-search-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1FPjy6TEiE', title = '时光 - 回声', artist = '北岸乐队';
  const raw = `${artist} - ${title}`;
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  let audioCalls = 0;
  const discovery = new BilibiliDiscovery({ spacing: 0,
    media: { available: true, audio: async () => { audioCalls++; return audio; } },
    request: async input => new URL(String(input)).pathname.endsWith('/all/v2')
      ? Response.json({ code: 0, data: { result: [{ result_type: 'video', data: [
        { bvid, title: raw, typename: '音乐综合', duration: '3:24' },
      ] }] } })
      : Response.json({ code: 0, data: { bvid, title: raw, state: 0, rights: { download: 1 },
        pages: [{ page: 1, cid: 31, part: raw, duration: 204 }] } }),
  });
  const musicSources = new MusicSources(async input => new URL(String(input)).hostname === 'musicbrainz.org'
    ? Response.json({ artists: [] }) : Response.json([{ id: 101, trackName: title, artistName: artist,
      duration: 204, plainLyrics: 'First line\nSecond line' }]), 0);
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root, musicSources });
  t.after(() => app.close());
  const path = `/api/songs/bilibili-video/${bvid}-1`;
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const save = (payload = {}) => app.inject({ method: 'POST', url: `${path}/save`, headers, payload });
  assert.equal((await save({ saveArtistHint: title })).statusCode, 409);
  assert.equal((await save({ manualArtist: artist })).statusCode, 409, 'an ambiguous title also requires a value');
  assert.equal(audioCalls, 0);
  const search = await app.inject(`/api/songs?source=bilibili-video&q=${encodeURIComponent(title)}`);
  assert.equal(search.statusCode, 200, search.body);
  const row = search.json().tracks[0] as SongSummary;
  assert.deepEqual([row.title, row.artist], [title, artist]);
  assert.equal((await save({ videoSearchContext: 'invalid' })).statusCode, 409);
  const payload = videoMetadataPayload(row);
  const exported = await app.inject({ method: 'POST', url: `${path}/mp3`, headers, payload });
  assert.equal(exported.statusCode, 200);
  assert.deepEqual(JSON.parse(decodeURIComponent(String(exported.headers['x-tinytune-song']))), { title, artist });
  const { parseBuffer } = await import('music-metadata');
  const { common } = await parseBuffer(exported.rawPayload, 'audio/mpeg');
  assert.deepEqual([common.title, common.artist], [title, artist]);

  const saved = await save({ ...payload, lyricSource: 'recording' });
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().audio, `${artist}/${title}.mp3`);
  assert.deepEqual(await readdir(root), [artist]);
});

test('a batch of six Eason songs saves audio without source-credit confirmation', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-eason-batch-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const titles = ['爱情转移', '富士山下', '红玫瑰', '十年', '好久不见', '淘汰'];
  const bvid = 'BV1FPjy6TEiE';
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const lyricQueries: string[] = [];
  const discovery = new BilibiliDiscovery({ spacing: 0,
    media: { available: true, audio: async () => audio },
    request: async () => Response.json({ code: 0, data: { bvid, title: '歌曲列表', state: 0, rights: { download: 1 },
      pages: titles.map((title, index) => ({ page: index + 1, cid: 31 + index, part: `陈奕迅-${title}`, duration: 204 })) } }),
  });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root,
    localLyricSearch: async query => {
      lyricQueries.push(query);
      return titles.filter(title => query.includes(title)).map((title, index) => ({ id: 101 + index, title,
        artist: '陈奕迅', album: '', duration: 204, instrumental: false, synced: '', plain: '测试歌词第一行\n测试歌词第二行' }));
    } });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  for (const [index, title] of titles.entries()) {
    const saved = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-${index + 1}/save`, headers, payload: {} });
    assert.equal(saved.statusCode, 200, saved.body);
    assert.equal(saved.json().audio, `陈奕迅/${title}.mp3`);
    assert.equal(saved.json().lyrics, undefined);
    assert.equal(saved.json().lyricsIssue, 'unsynced');
  }
  assert.deepEqual(lyricQueries, titles.map(title => `${title} 陈奕迅`));
  assert.equal((await readdir(join(root, '陈奕迅'))).filter(name => name.endsWith('.mp3')).length, 6);
  assert.equal((await readdir(join(root, '陈奕迅'))).filter(name => name.endsWith('.lrc')).length, 0);
});


test('manual artists outside the automatic allowlist resume saving and MP3 export without changing source credits', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-manual-artist-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1FPjy6TEiE', title = 'Love Story', artist = 'Taylor Swift';
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  let audioCalls = 0, lyricsAvailable = false;
  const queries: string[] = [];
  const discovery = new BilibiliDiscovery({ spacing: 0,
    media: { available: true, audio: async () => { audioCalls++; return audio; } },
    request: async () => Response.json({ code: 0, data: { bvid, title, state: 0, rights: { download: 1 },
      pages: [{ page: 1, cid: 31, part: title, duration: 204 }] } }),
  });
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root,
    localLyricSearch: async query => {
      queries.push(query);
      return lyricsAvailable ? [{ id: 801, title, artist, album: '', duration: 204, instrumental: false,
        synced: '', plain: 'We were both young\nWhen I first saw you' }] : [];
    } });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const save = (payload: object) => app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/save`, headers, payload });
  for (const manualArtist of ['', '  ', '../Taylor Swift', 'Taylor/Swift', 'Taylor\\Swift', 'Taylor／Swift', '．．', 'Taylor\nSwift', '.', '..', 'x'.repeat(121), 42, null]) {
    const invalid = await save({ manualArtist });
    assert.equal(invalid.statusCode, 400, JSON.stringify(manualArtist));
  }
  assert.equal(audioCalls, 0);
  assert.deepEqual(await readdir(root), []);
  const noLyrics = await save({ manualArtist: artist });
  assert.equal(noLyrics.statusCode, 200, noLyrics.body);
  assert.equal(noLyrics.json().status, 'saved');
  assert.equal(noLyrics.json().audio, `${artist}/${title}.mp3`);
  assert.equal(noLyrics.json().lyrics, undefined);
  assert.equal(noLyrics.json().lyricsIssue, 'missing');
  assert.equal(audioCalls, 1);
  assert.deepEqual(await readdir(join(root, artist)), [`${title}.mp3`]);
  lyricsAvailable = true;
  const saved = await save({ manualArtist: `  ${artist}  ` });
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().audio, `${artist}/${title}.mp3`);
  assert.equal(saved.json().lyrics, undefined);
  assert.equal(saved.json().lyricsIssue, 'unsynced');
  assert.equal(saved.json().status, 'exists');
  assert.equal(audioCalls, 1);
  assert.deepEqual(queries, [`${title} ${artist}`, `${title} ${artist}`]);
  const { parseBuffer } = await import('music-metadata');
  assert.equal((await parseBuffer(await readFile(join(root, saved.json().audio)), 'audio/mpeg')).common.artist, artist);
  const exported = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/mp3`, headers,
    payload: { manualArtist: artist } });
  assert.equal(exported.statusCode, 200, exported.body);
  assert.equal((await parseBuffer(exported.rawPayload, 'audio/mpeg')).common.artist, artist);
  assert.equal((await discovery.detail(`${bvid}-1`, new AbortController().signal)).track.artist, '');
  const repeated = await save({ manualArtist: artist });
  assert.equal(repeated.statusCode, 200, repeated.body);
  assert.equal(repeated.json().status, 'exists');
  assert.deepEqual(await readdir(join(root, artist)), [`${title}.mp3`]);
});


test('a confirmed artist edit replaces a parsed performer in saved files and MP3 tags without changing source metadata', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-manual-credit-protection-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1FPjy6TEiE';
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const discovery = new BilibiliDiscovery({ spacing: 0,
    media: { available: true, audio: async () => audio },
    request: async () => Response.json({ code: 0, data: { bvid, title: '周杰伦-晴天', state: 0, rights: { download: 1 },
      pages: [{ page: 1, cid: 31, part: '周杰伦-晴天', duration: 204 }] } }),
  });
  const queries: string[] = [];
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root,
    localLyricSearch: async query => { queries.push(query); return []; } });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const request = (mode: string) => app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/${mode}`, headers,
    payload: { manualArtist: 'Taylor Swift' } });
  const saved = await request('save');
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().audio, 'Taylor Swift/晴天.mp3');
  const exported = await request('mp3');
  assert.equal(exported.statusCode, 200);
  const { parseBuffer } = await import('music-metadata');
  for (const bytes of [await readFile(join(root, saved.json().audio)), exported.rawPayload]) {
    assert.equal((await parseBuffer(bytes, 'audio/mpeg')).common.artist, 'Taylor Swift');
  }
  assert.deepEqual(queries, ['晴天 Taylor Swift']);
  assert.deepEqual(await readdir(root), ['Taylor Swift']);
  assert.equal((await discovery.detail(`${bvid}-1`, new AbortController().signal)).track.artist, '周杰伦');
});


test('a manual video title controls lyric lookup, new local files and MP3 tags without changing source or existing recordings', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-manual-title-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const bvid = 'BV1FPjy6TEiE';
  const title = '进阶', artist = '林俊杰';
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const original = '林俊杰《进阶》《吞噬星空 第3季》片头曲';
  let audioRequests = 0;
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => { audioRequests++; return audio; } },
    request: async () => Response.json({ code: 0, data: { bvid, title: original, state: 0, rights: { download: 1 },
      pages: [{ page: 1, cid: 1, part: original, duration: 8 }] } }) });
  const queries: string[] = [];
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root, localLyricSearch: async query => {
    queries.push(query);
    return [{ id: 99, title, artist, album: '', duration: 8, instrumental: false, synced: '', plain: '测试歌词第一行\n测试歌词第二行' }];
  } });
  t.after(() => app.close());
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const request = (mode: string, manualTitle: unknown) => app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${bvid}-1/${mode}`,
    headers, payload: { manualTitle, manualArtist: artist, lyricSource: 'lrclib' } });
  for (const badTitle of ['', '..', '../进阶', '全角／路径', '带\n控制符', 'x'.repeat(121), 42, null]) {
    assert.equal((await request('save', badTitle)).statusCode, 400, JSON.stringify(badTitle));
  }
  assert.equal(audioRequests, 0);
  const saved = await request('save', `  ${title}  `);
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().audio, `${artist}/${title}.mp3`);
  assert.equal(saved.json().lyrics, undefined);
  assert.equal(saved.json().lyricsIssue, 'unsynced');
  assert.deepEqual(queries, [`${title} ${artist}`]);
  const recorded = await readFile(join(root, saved.json().audio));
  const exported = await request('mp3', title);
  assert.equal(exported.statusCode, 200, exported.body);
  assert.match(exported.headers['content-disposition']!, new RegExp(`${encodeURIComponent(title)}\\.mp3$`));
  const { parseBuffer } = await import('music-metadata');
  for (const bytes of [recorded, exported.rawPayload]) {
    const { common } = await parseBuffer(bytes, 'audio/mpeg');
    assert.equal(common.title, title);
    assert.equal(common.artist, artist);
  }
  const before = (await discovery.detail(`${bvid}-1`, new AbortController().signal)).track;
  assert.equal(before.title, original);
  const repeat = await request('save', '另一个歌名');
  assert.equal(repeat.statusCode, 200, repeat.body);
  assert.equal(repeat.json().status, 'exists');
  assert.equal(repeat.json().audio, `${artist}/${title}.mp3`);
  assert.deepEqual(await readFile(join(root, repeat.json().audio)), recorded);
  assert.deepEqual((await readdir(join(root, artist))).sort(), [`${title}.mp3`]);
});


test('all six reviewed songs save under the correct artist and missing lyrics never block the recording', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-video-review-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const artist = '李健';
  const titles = ['贝加尔湖畔', '风吹麦浪', '假如爱有天意', '传奇', '异乡人', '当你老了'];
  const ids = ['BV1eL411y7dn', 'BV1ex1pzXEm1'];
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  const discovery = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => audio }, request: async input => {
    const bvid = new URL(String(input)).searchParams.get('bvid')!;
    const editorial = bvid === ids[1];
    return Response.json({ code: 0, data: { bvid, title: editorial ? '盘点李健的经典歌曲合集' : '李健经典歌曲合集',
      state: 0, rights: { download: 1 }, pages: titles.map((title, index) => ({ page: index + 1, cid: index + 1, part: `${index + 1}.${title}`, duration: 8 })) } });
  } });
  const queries: string[] = [];
  const app = await createServer({ bilibiliVideos: discovery, localLibraryRoot: root, localLyricSearch: async query => {
    queries.push(query);
    return query === `异乡人 ${artist}` ? [{ id: 99, title: '异乡人', artist, album: '', duration: 8, instrumental: false,
      synced: '[00:01.00]测试歌词第一行\n[00:05.00]测试歌词第二行', plain: '测试歌词第一行\n测试歌词第二行' }] : [];
  } });
  t.after(() => app.close());
  const tracks = await Promise.all(titles.map(async (_, index) => (await discovery.detail(`${ids[index < 4 ? 0 : 1]}-${index + 1}`, new AbortController().signal)).track));
  assert.deepEqual(videoArtistRequests(tracks), tracks);
  assert.deepEqual(tracks.map(track => track.artist), [artist, artist, artist, artist, '', '']);
  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  for (const [index, track] of tracks.entries()) {
    const response = await app.inject({ method: 'POST', url: `/api/songs/${track.provider}/${track.id}/save`, headers,
      payload: { lyricSource: 'lrclib', ...videoMetadataPayload(track, { manualArtist: artist }) } });
    assert.equal(response.statusCode, 200, response.body);
    assert.equal(response.json().audio, `${artist}/${titles[index]}.mp3`);
    assert.equal(response.json().lyricsIssue, index === 4 ? 'unsynced' : 'missing');
    assert.equal(response.json().lyrics, undefined);
  }
  assert.deepEqual(queries, titles.map(title => `${title} ${artist}`));
  assert.deepEqual(await readdir(root), [artist]);
  assert.deepEqual((await readdir(join(root, artist))).sort(), titles.map(title => `${title}.mp3`).sort());
});
