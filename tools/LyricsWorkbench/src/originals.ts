import { extname, isAbsolute, relative, sep } from 'node:path';
import { realpath } from 'node:fs/promises';
import { LocalMusicLibrary } from './local-library';
import { fileSignature } from './lrc-sidecar';
import { sha256, SongError, type SongCatalog, type SongRecord } from './songs';
import { originalByteLimit, type SongSummary } from './song-types';

// Only a separately configured, curated source directory is eligible for export.
// Titles and album folders must come from the release tags, never the path.
export class OriginalCatalog implements SongCatalog {
  private readonly library: LocalMusicLibrary;
  constructor(root: string, private readonly destination?: string) {
    this.library = new LocalMusicLibrary(root, async () => [], true);
  }

  status() { return { configured: true, bundlesEnabled: true }; }

  private async checkRoots() {
    if (!this.destination) return;
    const [source, destination] = await Promise.all([realpath(this.library.root), realpath(this.destination)]);
    const nested = (a: string, b: string) => {
      const path = relative(a, b);
      return !path.startsWith('..' + sep) && !isAbsolute(path) && path !== '..';
    };
    if (nested(source, destination) || nested(destination, source)) throw new SongError('授权原档目录与入库目录必须相互独立。', 409);
  }

  async search(query: string, signal: AbortSignal) {
    await this.checkRoots();
    const { tracks } = await this.library.search([query]);
    const rows: SongSummary[] = [];
    for (let index = 0; index < tracks.length; index += 8) {
      signal.throwIfAborted();
      const group = await Promise.all(tracks.slice(index, index + 8).map(({ id }) => this.record(id, signal)));
      for (const record of group) {
        if (!record) continue;
        const { lyrics, licenseUrl, sourceUrl, previewUrl, ...summary } = record.track;
        rows.push(summary);
      }
    }
    return rows;
  }

  private async record(id: string, signal: AbortSignal): Promise<SongRecord | undefined> {
    const found = await this.library.lookup(id, signal, true, 'recording');
    if (!found?.track.duration) return;
    const { track, result } = found;
    const { title, artist, albums, file, codec, embeddedLyrics } = track;
    const album = albums[0];
    const lyrics = result.status === 'timed' ? { kind: 'timed' as const, text: result.candidate.synced }
      : result.status === 'plain' ? { kind: 'plain' as const, text: result.candidate.plain } : null;
    const audioFormat = extname(file).toLowerCase() === '.flac' ? 'flac' : 'm4a';
    const availability = lyrics?.kind === 'timed' ? 'ready' : 'missing-lyrics';
    return { downloadUrl: null, track: { provider: 'originals', id, title, artist, album, duration: found.track.duration,
      releaseId: sha256(JSON.stringify([artist, album])), audioFormat, codec, availability, acceptsTiming: true,
      previewUrl: `/api/originals/${id}/audio`, sourceUrl: '', licenseUrl: null,
      lyrics, lyricsKind: lyrics?.kind, embeddedLyrics } };
  }

  async detail(id: string, signal: AbortSignal) {
    await this.checkRoots();
    const record = await this.record(id, signal);
    if (!record) throw new SongError('原档已变化，请重新搜索。', 409);
    return record;
  }

  async preview(id: string) {
    await this.checkRoots();
    return this.library.audio(id);
  }

  async audio({ track }: SongRecord, signal: AbortSignal) {
    const item = await this.preview(track.id);
    if (!item) throw new SongError('原档已变化，请重新搜索。', 409);
    const { file, size } = item;
    try {
      if (size > originalByteLimit) throw new SongError('原档超过 128 MB，无法打包。', 413);
      const signature = async () => fileSignature(await file.stat({ bigint: true }));
      const before = await signature();
      const audio = Buffer.alloc(size);
      let offset = 0;
      while (offset < size) {
        signal.throwIfAborted();
        const { bytesRead } = await file.read(audio, offset, size - offset, offset);
        if (!bytesRead) break;
        offset += bytesRead;
      }
      if (offset !== size || before !== await signature()) throw new SongError('原档读取过程中发生变化，请重新搜索。', 409);
      return audio;
    } finally { await file.close(); }
  }
}
