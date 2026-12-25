import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { parseBuffer } from 'music-metadata';
import { BilibiliDiscovery } from '../src/bilibili-discovery';
import { MusicSources } from '../src/providers';
import { createServer } from '../src/server';

const releaseId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const recordingId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/c2kAAAAASUVORK5CYII=', 'base64');
const location = `https://archive.org/download/mbid-${releaseId}/cover.png`;
const artworkUrl = 'https://is1-ssl.mzstatic.com/image/thumb/Music1/v4/example/cover.jpg/100x100bb.jpg';
const appleSearch = () => new Response(JSON.stringify({ results: [
  { trackName: '晴天', artistName: '周杰倫', collectionName: '葉惠美', artworkUrl100: artworkUrl },
] }), { headers: { 'content-type': 'text/javascript; charset=utf-8' } });

function coverSources(request: typeof fetch = async input => {
  const url = new URL(String(input));
  if (url.hostname === 'musicbrainz.org') return Response.json({ recordings: [{ id: recordingId, title: '晴天',
    'artist-credit': [{ name: '周杰伦' }], releases: [{ id: releaseId, title: '叶惠美', date: '2003-07-31' }] }] });
  if (url.hostname === 'coverartarchive.org') return new Response(null, { status: 307, headers: { location } });
  if (url.hostname === 'archive.org') return new Response(new Uint8Array(png), { headers: { 'content-type': 'image/png' } });
  if (url.hostname === 'itunes.apple.com') return appleSearch();
  if (url.hostname === 'is1-ssl.mzstatic.com') return new Response(new Uint8Array(png), { headers: { 'content-type': 'image/png' } });
  throw new Error(`Unexpected request ${url.href}`);
}) {
  return new MusicSources(request, 0);
}

test('cover search returns only MusicBrainz releases with a safe Cover Art Archive front image', async () => {
  const seen: URL[] = [];
  const sources = coverSources(async input => {
    const url = new URL(String(input)); seen.push(url);
    if (url.hostname === 'musicbrainz.org') return Response.json({ recordings: [{ id: recordingId, title: '晴天',
      'artist-credit': [{ name: '周杰伦' }], releases: [{ id: releaseId, title: '叶惠美', date: '2003-07-31' }] }] });
    if (url.hostname === 'coverartarchive.org') return new Response(null, { status: 307, headers: { location } });
    if (url.hostname === 'itunes.apple.com') return appleSearch();
    throw new Error(`Unexpected request ${url.href}`);
  });
  const covers = await sources.coverCandidates('晴天', '周杰伦', '叶惠美', new AbortController().signal);
  assert.deepEqual(covers, [{ releaseId, title: '叶惠美', artist: '周杰伦', date: '2003-07-31',
    imageUrl: `/api/song-covers/${releaseId}/image`, sourceUrl: `https://musicbrainz.org/release/${releaseId}` }]);
  assert.equal(seen[0].searchParams.get('inc'), 'artist-credits+releases');
  assert.equal(seen[1].hostname, 'coverartarchive.org');
  assert.equal(seen[2].hostname, 'itunes.apple.com');
});

test('selected cover downloads follow only the matching archive redirect and validate image bytes', async () => {
  const seen: URL[] = [];
  const sources = coverSources(async input => {
    const url = new URL(String(input)); seen.push(url);
    if (url.hostname === 'coverartarchive.org') return new Response(null, { status: 307, headers: { location } });
    if (url.hostname === 'archive.org') return new Response(new Uint8Array(png), { headers: { 'content-type': 'image/png' } });
    throw new Error(`Unexpected request ${url.href}`);
  });
  const cover = await sources.coverArt(releaseId, new AbortController().signal);
  assert.equal(cover.mime, 'image/png');
  assert.deepEqual(cover.data, png);
  assert.deepEqual(seen.map(url => url.hostname), ['coverartarchive.org', 'archive.org']);

  const unsafe = coverSources(async () => new Response(null, { status: 307, headers: { location: 'http://127.0.0.1/private.png' } }));
  await assert.rejects(unsafe.coverArt(releaseId, new AbortController().signal), /无效的跳转地址/);
});

test('workbench offers release covers and uses the selected art for local save and MP3 export', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-song-cover-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const sources = coverSources();
  const frame = Buffer.alloc(417); frame.set([255, 251, 144, 100]);
  const audio = Buffer.concat(Array.from({ length: 306 }, () => frame));
  let postThumbnailRequests = 0, selectedCoverDownloads = 0;
  const trackedSources = coverSources(async input => {
    const url = new URL(String(input));
    if (url.hostname === 'musicbrainz.org') return Response.json({ recordings: [{ id: recordingId, title: '晴天',
      'artist-credit': [{ name: '周杰伦' }], releases: [{ id: releaseId, title: '叶惠美', date: '2003-07-31' }] }] });
    if (url.hostname === 'itunes.apple.com') return appleSearch();
    if (url.hostname === 'is1-ssl.mzstatic.com') {
      selectedCoverDownloads++;
      return new Response(new Uint8Array(png), { headers: { 'content-type': 'image/png' } });
    }
    if (url.hostname === 'coverartarchive.org') {
      return new Response(null, { status: 307, headers: { location } });
    }
    if (url.hostname === 'archive.org') return new Response(new Uint8Array(png), { headers: { 'content-type': 'image/png' } });
    throw new Error(`Unexpected request ${url.href}`);
  });
  const videoId = 'BV1FPjy6TEiE';
  const video = new BilibiliDiscovery({ spacing: 0, media: { available: true, audio: async () => audio }, request: async input => {
    if (new URL(String(input)).hostname === 'i0.hdslb.com') postThumbnailRequests++;
    return Response.json({ code: 0, data: { bvid: videoId, title: '周杰伦-晴天', pic: 'https://i0.hdslb.com/bfs/archive/post.png',
      state: 0, rights: { download: 1 }, pages: [{ page: 1, cid: 31, part: '周杰伦-晴天', duration: 8 }] } });
  } });
  const app = await createServer({ musicSources: trackedSources, bilibiliVideos: video, localLibraryRoot: root,
    localLyricSearch: async () => [] });
  t.after(() => app.close());
  const search = await app.inject(`/api/song-covers?${new URLSearchParams({ provider: 'bilibili-video', id: `${videoId}-1`, title: '晴天', artist: '周杰伦', album: '单曲投稿' })}`);
  assert.equal(search.statusCode, 200, search.body);
  assert.equal(search.json().covers[0].releaseId, releaseId);
  assert.equal(search.json().covers[0].imageUrl, `/api/song-covers/${releaseId}/image`);

  const preview = await app.inject(`/api/song-covers/${releaseId}/image`);
  assert.equal(preview.statusCode, 200, preview.body);
  assert.equal(preview.headers['content-type'], 'image/png');
  assert.deepEqual(preview.rawPayload, png);
  assert.equal(selectedCoverDownloads, 1);

  const headers = { host: '127.0.0.1:9120', origin: 'http://127.0.0.1:9120' };
  const save = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${videoId}-1/save`, headers,
    payload: { coverReleaseId: releaseId, lyricSource: 'recording' } });
  assert.equal(save.statusCode, 200, save.body);
  const savedAudio = await readFile(join(root, save.json().audio));
  const savedMetadata = await parseBuffer(savedAudio, { mimeType: 'audio/mpeg' });
  assert.deepEqual(savedMetadata.common.picture?.[0].data, new Uint8Array(png));
  const repeatSave = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${videoId}-1/save`, headers,
    payload: { coverReleaseId: releaseId, lyricSource: 'recording' } });
  assert.equal(repeatSave.statusCode, 200, repeatSave.body);
  assert.equal(selectedCoverDownloads, 2, 'an existing source-tagged file is recognized without fetching its cover again');

  const exported = await app.inject({ method: 'POST', url: `/api/songs/bilibili-video/${videoId}-1/mp3`, headers,
    payload: { coverReleaseId: releaseId } });
  assert.equal(exported.statusCode, 200, exported.body);
  const exportedMetadata = await parseBuffer(exported.rawPayload, { mimeType: 'audio/mpeg' });
  assert.deepEqual(exportedMetadata.common.picture?.[0].data, new Uint8Array(png));
  assert.equal(selectedCoverDownloads, 3);
  assert.equal(postThumbnailRequests, 0);
});
