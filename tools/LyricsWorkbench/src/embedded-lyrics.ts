import type { IAudioMetadata } from 'music-metadata';
import { createHash } from 'node:crypto';
import { maxLyricsBytes } from './lrc-sidecar';
import { lyricNameKey } from './video-lyrics';
import { lyricLines, lrcMetadata } from './lrc';
import { hasInvalidLyricCandidate, hasLyricCoverage, validatedLyricKind } from './lyric-quality';
import type { LyricCandidate, Track } from './types';

type Tags = IAudioMetadata['native'];
const lyricTag = /^(?:©lyr|(?:----:com\.apple\.iTunes:|TXXX:)?(?:lyrics|syncedlyrics|unsyncedlyrics|synchronizedlyrics)|USLT|ULT|SYLT)$/iu;
const fields = (native: Tags) => Object.values(native).flat().filter(tag => lyricTag.test(tag.id));
export const hasEmbeddedLyrics = (native: Tags) => fields(native).length > 0;

export function matchesRecordingTags(text: string, track: Partial<Pick<Track, 'artist' | 'title' | 'albums'>>) {
  const expected: Record<string, string[]> = {
    ar: track.artist === undefined ? [] : [track.artist],
    ti: track.title === undefined ? [] : [track.title],
    al: track.albums ?? [],
  };
  for (const line of lyricLines(text)) {
    const [, field, value] = lrcMetadata.exec(line.trim()) ?? [];
    if (!value?.trim()) continue;
    const names = expected[field.toLowerCase()];
    if (Array.isArray(names) && names.length && !names.some(name => lyricNameKey(name) === lyricNameKey(value))) return false;
  }
  return true;
}

function rawText(value: unknown) {
  if (typeof value === 'string') return value;
  if (!value || typeof value !== 'object') return;
  const tag = value as { text?: unknown; timeStampFormat?: number; contentType?: number; syncText?: { timestamp?: number; text?: string }[] };
  if (!tag.syncText?.length) return typeof tag.text === 'string' ? tag.text : undefined;
  // ID3 frame numbers and word fragments cannot safely be interpreted as millisecond line cues.
  if (tag.timeStampFormat !== 2 || tag.contentType !== 1) return;
  const lines = [];
  for (const { timestamp: ms, text } of tag.syncText) {
    if (ms === undefined || !Number.isSafeInteger(ms) || ms < 0 || typeof text !== 'string' || /[\r\n]/u.test(text.trim())) return;
    const pad = (n: number, length = 2) => String(n).padStart(length, '0');
    lines.push(`[${pad(Math.floor(ms / 60000))}:${pad(Math.floor(ms / 1000) % 60)}.${pad(ms % 1000, 3)}]${text.trim()}`);
  }
  return lines.join('\n');
}

export function embeddedLyrics(native: Tags, track: Track): LyricCandidate | undefined {
  const found = { timed: '', plain: '' };
  for (const { value } of fields(native)) {
    const text = rawText(value);
    if (!text?.trim() || Buffer.byteLength(text) > maxLyricsBytes) return;
    const kind = validatedLyricKind(text, track.duration, 0);
    if (!kind || found[kind] && found[kind] !== text || !matchesRecordingTags(text, track) ||
      kind === 'timed' && (!track.duration || !hasLyricCoverage(text, track.duration))) return;
    found[kind] = text;
  }
  if (!found.timed && !found.plain) return;
  const id = createHash('sha256').update(JSON.stringify(found)).digest().readUIntBE(0, 6) + 1;
  const candidate = { id, title: track.title, artist: track.artist, album: track.albums[0] ?? '', duration: track.duration,
    instrumental: false, synced: found.timed, plain: found.plain };
  if (!hasInvalidLyricCandidate(candidate)) return candidate;
}
