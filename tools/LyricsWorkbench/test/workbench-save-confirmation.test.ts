import assert from 'node:assert/strict';
import test from 'node:test';
import { confirmedVideoMetadata, videoMetadataPayload, videoArtistRequests } from '../app/workbench-save-confirmation';
import type { WorkspaceRow } from '../src/workbench';

const videoRow = (id: string, title: string, artist = ''): Extract<WorkspaceRow, { kind: 'song' }> => ({
  kind: 'song', key: `bilibili-video:${id}`,
  track: { provider: 'bilibili-video', id, title, artist, album: '', duration: 200, availability: 'audio-only' },
  versions: [],
});

test('confirmed artist edits override parsed credits while unchanged credits stay untouched', () => {
  const track = { ...videoRow('BV1FPjy6TEiE-1', 'Love Story', 'Taylor Swift').track, videoSearchContext: 'fixture' };
  assert.deepEqual(confirmedVideoMetadata(track, track.title, track.artist), {});
  assert.deepEqual(confirmedVideoMetadata(track, track.title, 'Another Artist'), { manualArtist: 'Another Artist' });
  assert.deepEqual(videoMetadataPayload(track), { videoSearchContext: 'fixture' });
  assert.deepEqual(videoMetadataPayload(track, { manualArtist: 'Another Artist' }),
    { videoSearchContext: 'fixture', manualArtist: 'Another Artist' });
  assert.deepEqual(videoMetadataPayload({ ...track, provider: 'jamendo' }), {});
  assert.deepEqual(videoMetadataPayload({ ...track, artist: '' }, { manualArtist: ' Taylor Swift ' }),
    { videoSearchContext: 'fixture', manualArtist: 'Taylor Swift' });
});

test('unresolved video titles or artists open review, deduplicated by recording', () => {
  const missing = videoRow('BV1FPjy6TEiE-1', 'Love Story').track;
  const credited = videoRow('BV1FPjy6TEiE-2', 'Blank Space', 'Taylor Swift').track;
  assert.deepEqual(videoArtistRequests([missing, credited, missing]), [missing, credited]);
  assert.deepEqual(videoArtistRequests([credited]), []);
  assert.deepEqual(videoArtistRequests([{ ...credited, videoTitleUncertain: true }]), [{ ...credited, videoTitleUncertain: true }]);
  assert.deepEqual(videoArtistRequests([{ ...missing, provider: 'jamendo' }]), []);
});

test('the manual-artist dialog has accessible per-song inputs and preserves the intended action', async () => {
  const { createElement } = await import('react');
  const { renderToStaticMarkup } = await import('react-dom/server');
  const { WorkbenchArtistDialog } = await import('../app/workbench-artist-dialog');
  for (const [mode, label] of [['save', '继续保存'], ['export', '继续下载']] as const) {
    const html = renderToStaticMarkup(createElement(WorkbenchArtistDialog, {
      tracks: [videoRow('BV1FPjy6TEiE-1', 'Love Story').track,
        { ...videoRow('BV1FPjy6TEiE-2', 'Blank Space - Taylor Swift').track, videoTitleUncertain: true }],
      mode, onConfirm: () => {}, onDismiss: () => {},
    }));
    assert.match(html, /<dialog[^>]*aria-labelledby=/);
    assert.match(html, /确认歌名与歌手/);
    assert.equal((html.match(/name="artist-/g) ?? []).length, 2);
    assert.equal((html.match(/name="title-/g) ?? []).length, 2);
    assert.match(html, /value="Love Story"/);
    assert.match(html, /name="title-1"[^>]*value=""/);
    assert.match(html, /<label[^>]*for="[^"]*title-0">歌名<\/label>/);
    assert.match(html, /name="artist-0"[^>]*value=""/);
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


test('review includes all six song fields and keeps every artist name editable', async () => {
  const { createElement } = await import('react');
  const { renderToStaticMarkup } = await import('react-dom/server');
  const { WorkbenchArtistDialog } = await import('../app/workbench-artist-dialog');
  const titles = ['贝加尔湖畔', '风吹麦浪', '假如爱有天意', '传奇', '异乡人', '当你老了'];
  const tracks = titles.map((title, i) => videoRow(`BV1FPjy6TEiE-${i + 1}`, title, i < 4 ? '李健' : '').track);
  const html = renderToStaticMarkup(createElement(WorkbenchArtistDialog, {
    tracks, mode: 'save', onConfirm: () => {}, onDismiss: () => {},
  }));
  assert.match(html, /共 6 首/);
  assert.match(html, /修正识别错误或补全空白项/);
  assert.equal((html.match(/name="title-/g) ?? []).length, 6);
  assert.equal((html.match(/name="artist-/g) ?? []).length, 6);
  const artists = html.match(/<input[^>]*name="artist-[^>]*>/g) ?? [];
  assert.ok(artists.slice(0, 4).every(input => !/readonly/i.test(input) && input.includes('value="李健"')));
  assert.ok(artists.slice(4).every(input => !/readonly/i.test(input)));
  assert.match(html, /value="当你老了"/);
});
