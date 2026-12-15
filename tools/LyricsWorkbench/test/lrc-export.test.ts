import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import JSZip from 'jszip';
import { parseLrc, activeIndex } from '../src/lrc';
import { createArchive, exportEntries, lrcFilename } from '../src/export';
import type { CollectionItem } from '../src/types';

const sample = await readFile(new URL('../../../tests/Fixtures/Lyrics/timeline.lrc', import.meta.url), 'utf8');

test('shared timeline applies offset, sorts lines, and respects clear markers', () => {
  const { cues } = parseLrc(sample);
  assert.deepEqual(cues.map(({ ms }) => ms), [875, 2750, 5250, 7750]);
  assert.deepEqual(cues.map(({ lines }) => lines), [['第一句'], ['合成段落', '第二行'], [], ['合成段落']]);
  assert.equal(activeIndex(cues, 0.874), -1);
  assert.equal(activeIndex(cues, 0.875), 0);
  assert.equal(activeIndex(cues, 2.75), 1);
  assert.equal(activeIndex(cues, 5.25), -1);
  assert.equal(activeIndex(cues, 7.75), 3);
  assert.equal(activeIndex(cues, Infinity), -1);
  assert.equal(parseLrc('\ufeff[ti:title]\r\n正文\r\n下一行\r\n').plain, '正文\n下一行');
});

test('exports only confirmed items, avoids collisions and includes a manifest', async () => {
  const track = { id: 'a', title: '../晴天', artist: '测试', albums: [], duration: 10 };
  const candidate = { id: 1, title: '晴天', artist: '测试', album: '', duration: 10,
    instrumental: false, synced: sample, plain: '' };
  const items: CollectionItem[] = [
    { track, result: { status: 'timed', candidate } },
    { track: { ...track, id: 'b' }, result: { status: 'plain', candidate: { ...candidate, synced: '', plain: '纯文本' } } },
    { track: { ...track, id: 'c' }, result: { status: 'review', candidates: [candidate] } },
  ];
  const data = exportEntries(items);
  assert.equal(data.files.length, 1);
  assert.equal(new Set(data.files.map(file => file.name)).size, 1);
  assert.ok(data.files.every(file => !/[\\/]/.test(file.name) && !file.name.startsWith('.')));
  assert.equal(data.manifest.tracks[1].status, 'review');
  assert.equal(data.manifest.tracks[1].file, null);
  assert.match(data.manifest.tracks[1].error ?? '', /没有有效时码/);
  assert.equal(data.manifest.tracks[2].file, null);
  assert.equal(lrcFilename('01 曲.Live.flac', true), '01 曲.Live.lrc');
  assert.equal(lrcFilename('01  曲.Live.flac', true), '01  曲.Live.lrc');
  assert.equal(lrcFilename('CON.flac', true), '_CON.lrc');
  assert.equal(lrcFilename('Note: Part?.flac', true), 'Note Part.lrc');
  const zip = await JSZip.loadAsync(await createArchive(data));
  assert.equal(await zip.file(data.files[0].name)?.async('string'), sample);
  assert.equal(JSON.parse((await zip.file('manifest.json')?.async('string'))!).tracks.length, 3);
});

test('lyrics export changes only the body, and original mode leaves the text intact', async () => {
  const track = { id: 'test-script', title: '測試曲', artist: '測試歌手', albums: [], duration: 10 };
  const synced = '\ufeff[ti:測試曲]\r\n[offset:+125]\r\n[00:01.00][00:03.500] 聽歌、我鍾意你 <00:01.25>頭髮\r\n[00:04.000]\r\n[00:05]Hello!';
  const simplified = synced.replace('聽歌、我鍾意你', '听歌、我钟意你').replace('頭髮', '头发');
  const candidate = { ...track, id: 2, album: '', instrumental: false, synced, plain: '' };
  const items: CollectionItem[] = [{ track, result: { status: 'timed', candidate } },
    { track: { ...track, id: 'plain-script', title: '獨立歌詞' }, result: { status: 'plain', candidate: { ...candidate, synced: '', plain: '繁體中文\nKeep English' } } }];
  const data = exportEntries(items);
  assert.equal(data.files[0].name, '測試曲.lrc');
  assert.equal(data.files[0].text, simplified);
  assert.equal(data.files.length, 1);
  assert.equal(data.manifest.tracks[1].status, 'review');
  assert.deepEqual(parseLrc(data.files[0].text).cues.map(cue => [cue.ms, !!cue.lines.length]),
    parseLrc(synced).cues.map(cue => [cue.ms, !!cue.lines.length]));
  const zip = await JSZip.loadAsync(await createArchive(data));
  assert.equal(await zip.file('測試曲.lrc')?.async('string'), simplified);
  assert.equal(exportEntries(items, undefined, 'original').files[0].text, synced);
  assert.equal(candidate.synced, synced);
});

test('export checks the recording duration and converts residual glyphs without altering tags or foreign text', () => {
  const track = { id: 'checked', title: '測試曲', artist: '測試歌手', albums: [], duration: 6 };
  const synced = '\ufeff[by:妳的署名]\r\n[offset:-100]\r\n[00:01]我望著妳站在簷下，氣勢磅礡\r\n[00:03]著作權顯著，慰藉俱消，生旦净末丑\r\n[00:04]私は風の中で歌う';
  const candidate = { ...track, id: 1, album: '', instrumental: false, synced, plain: '' };
  const item: CollectionItem = { track, result: { status: 'timed', candidate } };
  const expected = synced.replace('望著妳站在簷下，氣勢磅礡', '望着你站在檐下，气势磅礴').replace('著作權顯著', '著作权显著');
  assert.equal(exportEntries([item]).files[0].text, expected);
  assert.equal(exportEntries([item], undefined, 'original').files[0].text, synced);
  const invalid = exportEntries([{ ...item, track: { ...track, duration: 4 } }]);
  assert.equal(invalid.files.length, 0);
  assert.equal(invalid.manifest.tracks[0].status, 'review');
});

test('manifest reports unresolved simplified variants for review, without rewriting names or Cantonese', () => {
  const track = { id: 'glyphs', title: '測試曲', artist: '測試歌手', albums: [], duration: 6 };
  const synced = '[ar:顧嘉煇]\n[00:01]我瞓咗，唔好嘈\n[00:03]作曲：顧嘉煇';
  const candidate = { ...track, id: 1, album: '', instrumental: false, synced, plain: '' };
  const item: CollectionItem = { track, result: { status: 'timed', candidate } };
  const output = exportEntries([item]);
  assert.equal(output.files[0].text, '[ar:顧嘉煇]\n[00:01]我瞓咗，唔好嘈\n[00:03]作曲：顾嘉煇');
  assert.deepEqual(output.manifest.tracks[0].residualGlyphs, ['煇']);
});

test('simplified lyrics convert contextual aspect markers found in Chinese recordings', () => {
  const track = { id: 'aspect', title: '測試曲', artist: '測試歌手', albums: [], duration: 8 };
  const synced = '[ti:撐著]\r\n[00:01]還在撐著，仍被困著\r\n[00:05]揮著手，這部著作非常顯著';
  const candidate = { id: 1, title: track.title, artist: track.artist, album: '', duration: 8, instrumental: false, synced, plain: '' };
  const output = exportEntries([{ track, result: { status: 'timed', candidate } }]);
  assert.equal(output.files[0].text, '[ti:撐著]\r\n[00:01]还在撑着，仍被困着\r\n[00:05]挥着手，这部著作非常显著');
  assert.equal(output.manifest.tracks[0].residualGlyphs, undefined);
});
