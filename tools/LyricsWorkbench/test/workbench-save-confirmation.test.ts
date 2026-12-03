import assert from 'node:assert/strict';
import test from 'node:test';
import { uncreditedVideoSavePayload, videoArtistRequests } from '../app/workbench-save-confirmation';
import type { WorkspaceRow } from '../src/workbench';

const videoRow = (id: string, title: string, artist = ''): Extract<WorkspaceRow, { kind: 'song' }> => ({
  kind: 'song', key: `bilibili-video:${id}`,
  track: { provider: 'bilibili-video', id, title, artist, album: '', duration: 200, availability: 'audio-only' },
  versions: [],
});

test('uncredited saves use the search artist without a consent flag or dialog', () => {
  const row = videoRow('BV1xN411x76o-1', 'Believer');
  assert.deepEqual(uncreditedVideoSavePayload(row, '梦龙乐队'), { saveArtistHint: 'Imagine Dragons' });
  assert.deepEqual(uncreditedVideoSavePayload(row, 'Imagine Dragons'), { saveArtistHint: 'Imagine Dragons' });
});

test('Eason searches carry the artist directory for every uncredited selected song', () => {
  for (const title of ['爱情转移', '富士山下', '红玫瑰']) {
    assert.deepEqual(uncreditedVideoSavePayload(videoRow('BV1xN411x76o-1', title), '陈奕迅'), { saveArtistHint: '陈奕迅' });
  }
  assert.deepEqual(uncreditedVideoSavePayload(videoRow('BV1xN411x76o-1', '爱情转移'), '陳奕迅'), { saveArtistHint: '陈奕迅' });
});

test('search hints never override source credits or apply to other providers', () => {
  assert.deepEqual(uncreditedVideoSavePayload(videoRow('BV1xN411x76o-1', 'Believer', 'Another Artist'), '梦龙乐队'), {});
  const row: WorkspaceRow = { kind: 'song', key: 'jamendo:1', track: {
    provider: 'jamendo', id: '1', title: 'Believer', artist: '', album: '', duration: 200, availability: 'ready',
  }, versions: [] };
  assert.deepEqual(uncreditedVideoSavePayload(row, '梦龙乐队'), {});
});

test('empty, unknown or song-specific queries do not become artist folders', () => {
  const row = videoRow('BV1xN411x76o-1', 'Believer');
  for (const query of [undefined, '', '任意歌手', '梦龙乐队 Believer', '../陈奕迅']) {
    assert.deepEqual(uncreditedVideoSavePayload(row, query), {});
  }
});


test('unrecognized video artists open review for the whole video selection, deduplicated by recording', () => {
  const missing = videoRow('BV1FPjy6TEiE-1', 'Love Story').track;
  const credited = videoRow('BV1FPjy6TEiE-2', 'Blank Space', 'Taylor Swift').track;
  assert.deepEqual(videoArtistRequests([missing, credited, missing], 'Taylor Swift'), [missing, credited]);
  assert.deepEqual(videoArtistRequests([credited], 'Taylor Swift'), []);
  assert.deepEqual(videoArtistRequests([missing], '梦龙乐队'), []);
  assert.deepEqual(videoArtistRequests([{ ...missing, provider: 'jamendo' }], 'Taylor Swift'), []);
});

test('manual artist confirmation is separate from automatic search hints and cannot replace credits', () => {
  const row = videoRow('BV1FPjy6TEiE-1', 'Love Story');
  assert.deepEqual(uncreditedVideoSavePayload(row, 'Taylor Swift', { manualArtist: '  Taylor Swift  ' }), { manualArtist: 'Taylor Swift' });
  assert.deepEqual(uncreditedVideoSavePayload(videoRow('BV1FPjy6TEiE-1', 'Love Story', 'Known Artist'), '', { manualArtist: 'Taylor Swift' }), {});
});


test('the manual-artist dialog has accessible per-song inputs and preserves the intended action', async () => {
  const { createElement } = await import('react');
  const { renderToStaticMarkup } = await import('react-dom/server');
  const { WorkbenchArtistDialog } = await import('../app/workbench-artist-dialog');
  for (const [mode, label] of [['save', '继续保存'], ['export', '继续下载']] as const) {
    const html = renderToStaticMarkup(createElement(WorkbenchArtistDialog, {
      tracks: [videoRow('BV1FPjy6TEiE-1', 'Love Story').track, videoRow('BV1FPjy6TEiE-2', 'Blank Space').track],
      query: 'Taylor Swift', mode, onConfirm: () => {}, onDismiss: () => {},
    }));
    assert.match(html, /<dialog[^>]*aria-labelledby=/);
    assert.match(html, /确认歌名与歌手/);
    assert.equal((html.match(/name="artist-/g) ?? []).length, 2);
    assert.equal((html.match(/name="title-/g) ?? []).length, 2);
    assert.match(html, /value="Love Story"/);
    assert.match(html, /value="Blank Space"/);
    assert.match(html, /<label[^>]*for="[^"]*title-0">歌名<\/label>/);
    assert.match(html, /value="Taylor Swift"/);
    assert.match(html, /maxLength="120"/i);
    assert.ok(html.includes(label));
    assert.match(html, /取消/);
  }
});

test('the artist dialog uses a border-only input focus cue and readable primary buttons', async () => {
  const { readFile } = await import('node:fs/promises');
  const css = await readFile(new URL('../app/workbench.css', import.meta.url), 'utf8');
  assert.match(css, /\.wb-artist-fields::-webkit-scrollbar\s*\{\s*width:4px;\s*height:4px;/);
  assert.match(css, /\.wb-artist-form \.button\.primary:not\(:disabled\)\s*\{[^}]*background:var\(--wb-primary\)/);
  const focus = css.match(/\.wb-artist-field input:focus\s*\{([^}]*)\}/)?.[1] ?? '';
  assert.match(focus, /outline:\s*none/);
  assert.match(focus, /box-shadow:\s*none/);
  assert.match(focus, /border-color:\s*var\(--accent\)/);
  const forcedColors = css.match(/@media\s*\(forced-colors:\s*active\)\s*\{\s*(\.wb-artist-field input\s*\{[^}]*\}[^}]*\})/)?.[1] ?? '';
  assert.match(forcedColors, /input\s*\{[^}]*forced-color-adjust:\s*none[^}]*border-color:\s*GrayText/);
  assert.match(forcedColors, /input:focus\s*\{[^}]*border-color:\s*Highlight/);
});


test('review includes all six song fields and protects already-credited artists', async () => {
  const { createElement } = await import('react');
  const { renderToStaticMarkup } = await import('react-dom/server');
  const { WorkbenchArtistDialog } = await import('../app/workbench-artist-dialog');
  const titles = ['贝加尔湖畔', '风吹麦浪', '假如爱有天意', '传奇', '异乡人', '当你老了'];
  const tracks = titles.map((title, i) => videoRow(`BV1FPjy6TEiE-${i + 1}`, title, i < 4 ? '李健' : '').track);
  const html = renderToStaticMarkup(createElement(WorkbenchArtistDialog, {
    tracks, query: '异乡人', mode: 'save', onConfirm: () => {}, onDismiss: () => {},
  }));
  assert.match(html, /共 6 首/);
  assert.equal((html.match(/name="title-/g) ?? []).length, 6);
  assert.equal((html.match(/name="artist-/g) ?? []).length, 6);
  const artists = html.match(/<input[^>]*name="artist-[^>]*>/g) ?? [];
  assert.ok(artists.slice(0, 4).every(input => /readonly/i.test(input) && input.includes('value="李健"')));
  assert.ok(artists.slice(4).every(input => !/readonly/i.test(input)));
  assert.match(html, /value="当你老了"/);
});
