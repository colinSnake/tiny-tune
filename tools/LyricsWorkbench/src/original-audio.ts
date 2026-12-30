import { spawn } from 'node:child_process';
import { mkdtemp, open, rm, writeFile, type FileHandle } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseFile } from 'music-metadata';
import { originalByteLimit, type SongDetail } from './song-types';
import { SongError } from './songs';

// Pass only the already verified, seekable M4A descriptor to FFmpeg. A seekable
// FLAC output has a duration and supports the player's normal Range requests.
export async function compatiblePreview(source: FileHandle, duration: number, signal: AbortSignal) {
  const temp = await mkdtemp(join(tmpdir(), 'tinytune-preview-'));
  try {
    const path = join(temp, 'preview.flac');
    const child = spawn('ffmpeg', ['-nostdin', '-v', 'error', '-xerror', '-protocol_whitelist', 'fd',
      '-f', 'mov', '-fd', '3', '-i', 'fd:', '-map', '0:a:0', '-map_metadata', '-1', '-c:a', 'flac',
      '-compression_level', '1', '-fs', String(originalByteLimit), path],
    { stdio: ['ignore', 'ignore', 'ignore', source.fd], timeout: 45_000, signal });
    await new Promise<void>((resolve, reject) => {
      child.once('error', reject);
      child.once('close', code => code === 0 ? resolve() : reject(new Error('Preview failed')));
    });
    const { format } = await parseFile(path, { duration: true, skipCovers: true });
    if (!format.duration || Math.abs(format.duration - duration) > 0.1) throw new Error('Incomplete preview');
    signal.throwIfAborted();
    const file = await open(path, 'r');
    return { file, size: (await file.stat()).size, mime: 'audio/flac' };
  } finally {
    // On the local server the response stream owns the open descriptor.
    await rm(temp, { recursive: true, force: true });
  }
}

// Count samples and demuxed packet bytes separately. Tags and cover art must not
// inflate a low-bitrate AAC recording. Neither output is used as the saved file.
export async function decode(path: string, demuxer: string, signal: AbortSignal) {
  const child = spawn('ffmpeg', ['-nostdin', '-v', 'error', '-xerror', '-err_detect', 'explode',
    '-protocol_whitelist', 'file', '-f', demuxer, '-i', path,
    '-map', '0:a:0', '-c:a', 'pcm_s16le', '-f', 's16le', 'pipe:1',
    '-map', '0:a:0', '-c:a', 'copy', '-f', 'data', 'pipe:3'],
    { stdio: ['ignore', 'pipe', 'ignore', 'pipe'], signal, timeout: 45_000 });
  let samples = 0, packets = 0;
  child.stdout!.on('data', chunk => { samples += chunk.length; });
  child.stdio[3]!.on('data', chunk => { packets += chunk.length; });
  await new Promise<void>((resolve, reject) => {
    child.once('error', error => reject((error as NodeJS.ErrnoException).code === 'ENOENT'
      ? new SongError('请先安装 ffmpeg，才能完整校验音频。', 503) : error));
    child.once('close', code => code === 0 && samples && packets ? resolve() : reject(new SongError('整轨解码失败，未保存。', 409)));
  });
  return { samples, packets };
}

export async function inspectOriginal(audio: Buffer, track: SongDetail, signal: AbortSignal) {
  signal.throwIfAborted();
  const flac = track.audioFormat === 'flac';
  const invalid = () => new SongError('原档格式、录音信息或整轨时长不符，未保存。', 409);
  if (!audio.length || audio.length > originalByteLimit ||
    (flac ? audio.toString('ascii', 0, 4) !== 'fLaC' : track.audioFormat !== 'm4a' || audio.toString('ascii', 4, 8) !== 'ftyp')) throw invalid();
  const temp = await mkdtemp(join(tmpdir(), 'tinytune-audio-'));
  try {
    const path = join(temp, flac ? 'track.flac' : 'track.m4a');
    await writeFile(path, audio, { signal, flag: 'wx', mode: 0o600 });
    const { format, common } = await parseFile(path, { duration: true, skipCovers: true }).catch(() => { throw invalid(); });
    const { duration, codec, sampleRate, numberOfChannels: channels } = format;
    if (format.hasVideo || !duration || !Number.isFinite(duration) || duration <= 0 || !sampleRate || !channels ||
      (flac ? codec !== 'FLAC' : codec !== 'ALAC' && codec !== 'MPEG-4/AAC') ||
      Math.abs(duration - track.duration) > Math.min(3, Math.max(1, track.duration * 0.005)) ||
      [common.title, common.artist, common.album].some((tag, i) => tag && tag.trim() !== [track.title, track.artist, track.album][i])) throw invalid();
    const { samples, packets } = await decode(path, flac ? 'flac' : 'mov', signal);
    const decodedDuration = samples / (2 * sampleRate * channels);
    if (Math.abs(decodedDuration - duration) > (codec === 'MPEG-4/AAC' ? 0.1 : 0.001)) throw invalid();
    const kbps = packets * 8 / duration / 1000;
    if (codec === 'MPEG-4/AAC' && kbps < 128) throw new SongError('AAC 实测平均码率低于 128 kbps，未保存。', 409);
    signal.throwIfAborted();
    return { duration, codec, kbps: Math.floor(kbps), sampleRate, channels };
  } finally { await rm(temp, { recursive: true, force: true }); }
}
