import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { copyFile, mkdir, mkdtemp, readFile, rename, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test, { type TestContext } from 'node:test';
import { verifyLibrary } from '../src/verify-library';

const ffmpeg = { skip: spawnSync('ffmpeg', ['-version']).status !== 0 && 'ffmpeg unavailable' };
const words = '\uFEFF[ar:测试]\r\n[offset:100]\r\n[00:00.20]你听著\r\n[00:01.50]下一句\r\n';
async function fixture(t: TestContext) {
  const folder = await mkdtemp(join(tmpdir(), 'tinytune-check-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const root = join(folder, 'stage');
  await mkdir(root);
  const audio = join(root, 'test.flac'), lrc = join(root, 'test.lrc');
  return { folder, root, audio, lrc };
}
function tone(path: string, ...options: string[]) {
  execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=2',
    '-metadata', 'title=test', '-metadata', 'artist=测试', ...options, path]);
}

test('staging rejects missing, misnamed, ambiguous and linked pairs before decoding', async t => {
  const { root, audio, lrc } = await fixture(t);
  await assert.rejects(verifyLibrary(root, root), /必须独立/);
  await writeFile(audio, '');
  await assert.rejects(verifyLibrary(root), /配对/);
  await writeFile(lrc, words);
  await writeFile(join(root, 'test.mp3'), '');
  await assert.rejects(verifyLibrary(root), /冲突/);
  await rm(join(root, 'test.mp3'));
  await rename(lrc, join(root, 'Test.lrc'));
  await assert.rejects(verifyLibrary(root), /配对/);
  await symlink(root, join(root, 'loop'));
  await assert.rejects(verifyLibrary(root), /非普通文件/);
});

test('staging validates the actual recording and never rewrites it', ffmpeg, async t => {
  const { root, audio, lrc } = await fixture(t);
  tone(audio);
  const original = await readFile(audio);
  await writeFile(lrc, words);
  const [item] = await verifyLibrary(root);
  assert.equal(item.decoded, 2);
  assert.equal(item.duration, 2);
  assert.equal(item.codec, 'FLAC');
  assert.equal(item.audioHash.length, 64);
  for (const bad of ['纯文本', '[00:03]超时', '[00:01]<b>广告</b>', '[ar:他人]\n[00:01]错误版本', Buffer.from([255])]) {
    await writeFile(lrc, bad);
    await assert.rejects(verifyLibrary(root));
    assert.deepEqual(await readFile(lrc), Buffer.from(bad));
  }
  assert.deepEqual(await readFile(audio), original);
  await writeFile(lrc, words);
  await copyFile(audio, join(root, 'copy.flac'));
  await copyFile(lrc, join(root, 'copy.lrc'));
  await assert.rejects(verifyLibrary(root), /重复/);
});

test('staging rejects low bitrate and truncated audio', ffmpeg, async t => {
  const { root, audio, lrc } = await fixture(t);
  const mp3 = join(root, 'test.mp3');
  tone(mp3, '-b:a', '64k');
  await writeFile(lrc, words);
  await assert.rejects(verifyLibrary(root), /128 kbps/);
  await rm(mp3);
  tone(audio);
  await writeFile(audio, (await readFile(audio)).subarray(0, 9000));
  await assert.rejects(verifyLibrary(root));
});

test('script comparison protects original audio, metadata, offset, cues, foreign text and line breaks', ffmpeg, async t => {
  const { folder, root, audio, lrc } = await fixture(t);
  const original = join(folder, 'original');
  await mkdir(original);
  tone(audio);
  await copyFile(audio, join(original, 'test.flac'));
  const source = words + '[00:01.75]ちょっと東京\r\n';
  await writeFile(join(original, 'test.lrc'), source);
  await writeFile(lrc, source.replace('著', '着'));
  const [item] = await verifyLibrary(root, original);
  assert.equal(item.changed, true);
  assert.deepEqual(item.review, []);
  for (const bad of [source.replace('100', '101'), source.replace('.20', '.21'), source.replace('\r\n', '\n'),
    source.replace('ar:', 'by:'), source.replace('東京', '东京')]) {
    await writeFile(lrc, bad);
    await assert.rejects(verifyLibrary(root, original), /结构或时码/);
  }
  await writeFile(lrc, source);
  assert.ok((await verifyLibrary(root, original))[0].review?.includes('著'));
  await writeFile(join(original, 'test.flac'), 'changed');
  await assert.rejects(verifyLibrary(root, original), /原音频/);
});

test('staging checks each available recording tag independently and flags missing metadata', ffmpeg, async t => {
  const { root, audio, lrc } = await fixture(t);
  const fields = [['title', 'ti'], ['artist', 'ar'], ['album', 'al']] as const;
  for (const [field, label] of fields) {
    execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'sine=duration=2',
      '-metadata', field + '=Sample', audio]);
    const bytes = await readFile(audio);
    const text = '[00:00.20]First\n[00:01.25]Last\n';
    await writeFile(lrc, '[' + label + ':Other]\n' + text);
    await assert.rejects(verifyLibrary(root), /歌词与音频标签冲突/);
    await writeFile(lrc, '[ti:Sample]\n[ar:Sample]\n[al:Sample]\n' + text);
    const [report] = await verifyLibrary(root);
    assert.deepEqual(report.missingTags, fields.map(([k]) => k).filter(k => k !== field));
    assert.deepEqual(await readFile(audio), bytes);
  }
  execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'sine=duration=2', audio]);
  assert.deepEqual((await verifyLibrary(root))[0].missingTags, ['title', 'artist', 'album']);
});
