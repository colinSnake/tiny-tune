import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { lstat, open, readdir, realpath } from 'node:fs/promises';
import { extname, join, sep } from 'node:path';
import { parseFile } from 'music-metadata';
import { matchesRecordingTags } from './embedded-lyrics';
import { fileSignature, readSidecar } from './lrc-sidecar';
import { hasLyricCoverage } from './lyric-quality';
import { lyricStructure, residualLyricGlyphs } from './lyric-script';
import { decode } from './original-audio';
import { sha256 } from './songs';

const demuxers = new Map([['.flac', 'flac'], ['.wav', 'wav'], ['.m4a', 'mov'], ['.mp3', 'mp3'], ['.aac', 'aac']]);
type Pair = { audio: string; lyric: string };

async function inventory(root: string) {
  const pairs = new Map<string, Pair>();
  const files = new Map<string, string>();
  const directories = new Map<string, string>();
  async function walk(relative: string) {
    const dir = join(root, relative);
    const info = await lstat(dir, { bigint: true });
    if (!info.isDirectory()) throw Error('不接受链接目录 ' + relative);
    directories.set(dir, fileSignature(info));
    for (const item of await readdir(dir, { withFileTypes: true })) {
      const path = join(relative, item.name);
      if (item.isDirectory()) { await walk(path); continue; }
      if (!item.isFile()) throw Error('非普通文件 ' + path);
      const ext = extname(path).toLowerCase();
      if (!demuxers.has(ext) && ext !== '.lrc') continue;
      files.set(path, await signature(join(root, path)));
      const stem = path.slice(0, -ext.length);
      const key = stem.normalize('NFC').toLowerCase();
      const entry = pairs.get(key) ?? { audio: '', lyric: '' };
      const part = ext === '.lrc' ? 'lyric' : 'audio';
      if (entry[part]) throw Error('同名文件冲突 ' + path);
      entry[part] = path;
      pairs.set(key, entry);
    }
  }
  await walk('');
  if (!pairs.size) throw Error('没有可验证的音频和歌词');
  for (const { audio, lyric } of pairs.values()) {
    if (!audio || !lyric || audio.slice(0, -extname(audio).length) !== lyric.slice(0, -4))
      throw Error('音频与 LRC 未严格配对 ' + (audio || lyric));
  }
  // Re-check the entire batch, including pairs finished before the last decode.
  async function unchanged() {
    for (const [dir, identity] of directories) {
      if (identity !== fileSignature(await lstat(dir, { bigint: true }))) throw Error('校验期间目录变化');
    }
    for (const [file, identity] of files) {
      if (identity !== await signature(join(root, file))) throw Error('校验期间文件变化 ' + file);
    }
  }
  return { pairs, unchanged };
}

async function digest(path: string) {
  const hash = createHash('sha256');
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    for await (const chunk of file.createReadStream({ autoClose: false })) hash.update(chunk);
  } finally {
    await file.close();
  }
  return hash.digest('hex');
}

async function signature(path: string) {
  const stat = await lstat(path, { bigint: true });
  if (!stat.isFile()) throw Error('文件类型发生变化');
  return fileSignature(stat);
}

async function inspect(root: string, pair: Pair, original?: string) {
  const path = join(root, pair.audio), lyric = join(root, pair.lyric);
  const { format, common } = await parseFile(path, { duration: true, skipCovers: true });
  const { codec, duration, sampleRate, numberOfChannels: channels } = format;
  if (!codec || !duration || !Number.isFinite(duration) || duration <= 0 || !channels || !sampleRate || format.hasVideo)
    throw Error('音频信息不完整');
  const { samples, packets } = await decode(path, demuxers.get(extname(path).toLowerCase())!, AbortSignal.timeout(45_000));
  const decoded = samples / (2 * channels * sampleRate);
  if (Math.abs(duration - decoded) > 0.1) throw Error('解析时长与整轨解码不符');
  const kbps = packets * 8 / duration / 1000;
  if (format.lossless !== true && kbps < 128) throw Error('实测平均码率低于 128 kbps');
  const lrc = await readSidecar(lyric, duration);
  if (lrc?.kind !== 'timed' || !hasLyricCoverage(lrc.text, duration)) throw Error('同步歌词质量或覆盖不足');
  const title = common.title?.trim() || undefined, artist = common.artist?.trim() || undefined;
  const album = common.album?.trim() || undefined;
  if (!matchesRecordingTags(lrc.text, { title, artist, albums: album ? [album] : [] })) throw Error('歌词与音频标签冲突');
  const missingTags = (['title', 'artist', 'album'] as const).filter(key => !common[key]?.trim());
  const audioHash = await digest(path);
  let comparison;
  if (original) {
    const source = join(original, pair.audio);
    const old = await readSidecar(join(original, pair.lyric), duration);
    if (audioHash !== await digest(source)) throw Error('原音频发生变化');
    if (old?.kind !== 'timed' || lyricStructure(old.text) !== lyricStructure(lrc.text)
      || old.parsed.cues.map(c => c.ms).join() !== lrc.parsed.cues.map(c => c.ms).join())
      throw Error('转换改变了歌词结构或时码');
    comparison = { originalLyricHash: sha256(old.text), changed: old.text !== lrc.text, review: residualLyricGlyphs(lrc.text) };
  }
  return { ...pair, duration, decoded, codec, kbps, title, artist, album, missingTags,
    audioHash, lyricHash: sha256(lrc.text), ...comparison };
}

export async function verifyLibrary(root: string, original?: string) {
  if (original) {
    const stage = await realpath(root) + sep, source = await realpath(original) + sep;
    if (stage.startsWith(source) || source.startsWith(stage)) throw Error('原目录与暂存目录必须独立');
  }
  const stage = await inventory(root);
  const baseline = original ? await inventory(original) : undefined;
  if (baseline && baseline.pairs.size !== stage.pairs.size) throw Error('转换前后文件数量变化');
  const hashes = new Set<string>();
  const report = [];
  for (const [key, pair] of stage.pairs) {
    try {
      if (baseline && (baseline.pairs.get(key)?.audio !== pair.audio || baseline.pairs.get(key)?.lyric !== pair.lyric))
        throw Error('转换改变了文件名');
      const result = await inspect(root, pair, original);
      if (hashes.has(result.audioHash)) throw Error('音频字节重复');
      hashes.add(result.audioHash);
      report.push(result);
    } catch (error) {
      throw Error(pair.audio + ' ' + (error as Error).message);
    }
  }
  await baseline?.unchanged();
  await stage.unchanged();
  return report;
}
