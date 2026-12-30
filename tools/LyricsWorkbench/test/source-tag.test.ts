import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { parseFile } from 'music-metadata';
import { mp3Payload, tagSongMp3 } from '../src/song-metadata';

const available = ['ffmpeg', 'ffprobe'].every(tool => spawnSync(tool, ['-version']).status === 0);

test('MP3 keeps source identity readable by both metadata readers without altering audio', { skip: !available }, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'tinytune-tag-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'tag.mp3');
  const audio = execFileSync('ffmpeg', ['-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'anullsrc=d=1',
    '-c:a', 'libmp3lame', '-b:a', '192k', '-f', 'mp3', 'pipe:1']);
  const song = { title: '测试', artist: 'Test', provider: 'bilibili-video' as const, id: 'BV1FPjy6TEiE-1' };
  const tagged = tagSongMp3(audio, song);
  await writeFile(file, tagged);
  const { common, native } = await parseFile(file, { duration: true });
  assert.equal(common.title, song.title);
  assert.equal(common.artist, song.artist);
  assert.deepEqual(mp3Payload(tagged), mp3Payload(audio));
  const source = song.provider + ':' + song.id;
  assert.equal(Object.values(native).flat().find(tag => tag.id === 'TXXX:TINYTUNE_SOURCE')?.value, source);
  const probe = spawnSync('ffprobe', ['-v', 'error', '-show_entries', 'format_tags=TINYTUNE_SOURCE', '-of', 'json', file], { encoding: 'utf8' });
  assert.equal(probe.status, 0);
  assert.equal(probe.stderr, '');
  assert.equal(JSON.parse(probe.stdout).format.tags.TINYTUNE_SOURCE, source);
});
