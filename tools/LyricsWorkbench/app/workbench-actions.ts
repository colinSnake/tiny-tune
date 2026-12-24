import { useEffect, useRef, useState } from 'react';
import { createArchive, exportEntries, lrcFilename, lyricText } from '../src/export';
import type { LyricScript } from '../src/lyric-script';
import { chooseLyrics, planLocalWrite, type LyricApproval, type WorkspaceRow } from '../src/workbench';
import type { CollectionItem } from '../src/types';
import type { LocalLyricChoice, LocalSaveResult, LocalTrack } from '../src/local-library-types';
import type { VideoMetadataOverride } from '../src/video-lyrics';
import type { SongSummary } from '../src/song-types';
import type { SongLocalSaveResult } from '../src/song-local-save';
import { canDownload, fetchSongFile, glyphNotice, prepareSongBatch, songBatchTimeout, songKey, trackPath } from './song-downloads';
import { failure } from './song-requests';
import { detailCacheKey, fetchDetail, jsonRequest, type WorkbenchDetail, type WorkbenchState } from './workbench-state';
import { videoMetadataPayload, videoArtistRequests } from './workbench-save-confirmation';
import { download } from './ui';
import type { SavedFileLocation } from './workbench-save-locations';
import { useToast, type ToastMessage } from './toast';

type PendingArtistAction = { rows: WorkspaceRow[]; mode: 'save' | 'export'; tracks: SongSummary[]; explicit?: { key: string; approval: LyricApproval } };

const saveReason: Record<LocalSaveResult['status'], string> = { saved: '已保存', exists: '已有歌词', changed: '音频或歌词文件已变化，请重新搜索',
  review: '歌词候选过期或未通过核对，请重新查词', ambiguous: '存在同名音频，未写入', unsynced: '没有可用时码，未保存歌词',
  'different-lyrics': '时码版本的文字与本地歌词不同，已保留原文件', error: '写入失败' };
export function useWorkbenchActions(state: WorkbenchState, choices: ReadonlyMap<string, number>, lyricScript: LyricScript,
  coverChoices: ReadonlyMap<string, string> = new Map()) {
  const notify = useToast();
  const [job, setJob] = useState<{ busy: true; mode: 'save' | 'export'; message: string } | { busy: false; files?: SavedFileLocation[] }>();
  function finish(message: ToastMessage, files?: SavedFileLocation[]) {
    setJob({ busy: false, files });
    notify(message);
  }
  const [audioFiles, setAudioFiles] = useState<ReadonlyMap<string, Blob>>(new Map());
  const [downloadedKeys, setDownloadedKeys] = useState<ReadonlySet<string>>(new Set());
  const task = useRef<AbortController | undefined>(undefined);
  const [artistRequest, setArtistRequest] = useState<PendingArtistAction>();
  const pendingArtist = useRef<PendingArtistAction | undefined>(undefined);
  function selectedSong(row: Extract<WorkspaceRow, { kind: 'song' }>): SongSummary {
    return state.versions.get(row.key) ?? (state.detail?.key === row.key ? state.detail.song : undefined) ?? row.track;
  }
  function run(rows: WorkspaceRow[], mode: 'save' | 'export', explicit?: { key: string; approval: LyricApproval }) {
    if (!rows.length || task.current || pendingArtist.current) return;
    const tracks = rows.slice(0, 50).flatMap(row => row.kind === 'song' && canDownload(row.track) ? [selectedSong(row)] : []);
    const review = videoArtistRequests(tracks);
    if (review.length) {
      const request = { rows: rows.slice(), mode, tracks: review, explicit };
      pendingArtist.current = request; setArtistRequest(request);
      // No network task has started. Keeping the opener enabled also lets the modal restore keyboard focus.
      setJob(undefined);
      return;
    }
    return perform(rows, mode, explicit);
  }
  function confirmArtists(metadata: ReadonlyMap<string, VideoMetadataOverride>) {
    const request = pendingArtist.current;
    if (!request) return;
    pendingArtist.current = undefined; setArtistRequest(undefined);
    const combined = new Map(state.videoEdits);
    for (const [key, edits] of metadata) combined.set(key, { ...combined.get(key), ...edits });
    void perform(request.rows, request.mode, request.explicit, combined);
  }
  function cancelArtists() {
    const request = pendingArtist.current;
    if (!request) return;
    pendingArtist.current = undefined; setArtistRequest(undefined);
    finish({ kind: 'info', message: `已取消${request.mode === 'save' ? '保存' : '下载'}。` });
  }
  useEffect(() => () => task.current?.abort(), []);
  function remember(entries: readonly { item: { provider: string; id: string }; audio: Blob }[]) {
    setDownloadedKeys(before => new Set([...before, ...entries.map(entry => `${entry.item.provider}:${entry.item.id}`)]));
    setAudioFiles(before => {
      const next = new Map(before);
      for (const entry of entries) { const key = `${entry.item.provider}:${entry.item.id}`; next.delete(key); next.set(key, entry.audio); }
      let bytes = [...next.values()].reduce((n, blob) => n + blob.size, 0);
      for (const [key, blob] of next) { if (bytes <= 160 * 1024 * 1024) break; next.delete(key); bytes -= blob.size; }
      return next;
    });
  }
  async function resolve(row: WorkspaceRow, signal: AbortSignal): Promise<WorkbenchDetail> {
    if (state.detail?.key === row.key && !state.detail.findingTiming && !['running', 'pending', 'error'].includes(state.detail.result.status)) return state.detail;
    const version = state.versions.get(row.key);
    const cacheKey = detailCacheKey(row, version, state.lyricSource);
    const cached = state.cache.current.get(cacheKey);
    if (cached && cached.result.status !== 'error') return cached;
    const data = await fetchDetail(row, signal, version, undefined, false, state.lyricSource, state.videoEdits.get(row.key));
    signal.throwIfAborted();
    if (data.result.status !== 'error') state.cache.current.set(cacheKey, data);
    return data;
  }
  async function saveStandaloneLyric(candidateId: number, title: string) {
    if (!Number.isSafeInteger(candidateId) || candidateId <= 0 || task.current || pendingArtist.current) return;
    const controller = new AbortController(); task.current = controller;
    const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(60_000)]);
    setJob({ busy: true, mode: 'save', message: `正在保存 LRCLIB 歌词 · ${title}` });
    try {
      const result = await jsonRequest<SongLocalSaveResult>(`/api/songs/lrclib/${candidateId}/save`, signal, { lyricScript });
      const files = result.lyrics ? [{ title, lyrics: result.lyrics }] : undefined;
      if (result.status === 'lyrics-saved') {
        finish({ kind: 'success', message: `已保存《${title}》的 LRCLIB 带时码独立歌词。` }, files);
      } else if (result.status === 'exists') {
        finish({ kind: 'info', message: `《${title}》的独立歌词已存在，未覆盖原文件。` }, files);
      } else {
        finish({ kind: 'warning', message: `《${title}》的歌词与现有文件冲突，未写入。` });
      }
    } catch (error) {
      if (!controller.signal.aborted) finish({ kind: 'error', message: failure(error).message });
    } finally { if (task.current === controller) task.current = undefined; }
  }
  async function perform(rows: WorkspaceRow[], mode: 'save' | 'export', explicit?: { key: string; approval: LyricApproval }, metadata: ReadonlyMap<string, VideoMetadataOverride> = state.videoEdits) {
    if (!rows.length || task.current) return;
    const controller = new AbortController(); task.current = controller;
    const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(songBatchTimeout(rows.length))]);
    const targets = rows.slice(0, 50);
    let done = 0, pairedLyrics = 0, addedLyrics = 0, standaloneLyrics = 0, existingSongs = 0, existingLyrics = 0;
    const skipped: string[] = [], lyricWarnings: string[] = [];
    let plainLyrics = 0, existingPlainLyrics = 0, audioOnly = 0, missingLyrics = 0;
    const files: SavedFileLocation[] = [];
    const warnProtectedLyrics = (title: string) => lyricWarnings.push(`${title}：已有歌词未通过校验，原文件已保留`);
    function recordSave(row: WorkspaceRow, result: SongLocalSaveResult, title = row.track.title) {
      switch (result.status) {
        case 'saved': done++; if (result.lyrics && !result.lyricsKind) pairedLyrics++; break;
        case 'lyrics-added': addedLyrics++; break;
        case 'lyrics-saved': standaloneLyrics++; break;
        case 'exists': if (result.audio) existingSongs++; else existingLyrics++; break;
        case 'conflict': skipped.push(`${title}：存在重复来源或同名文件冲突，未改动`); break;
      }
      if (result.lyricsKind === 'plain' && result.lyrics) {
        if (result.status === 'exists') existingPlainLyrics++;
        else plainLyrics++;
      } else if (result.lyricsKind === 'protected') warnProtectedLyrics(title);
      if (result.residualGlyphs?.length) lyricWarnings.push(`${title}：字形待核对（${result.residualGlyphs.slice(0, 8).join('、')}）`);
      if (result.status === 'saved' && result.audio && !result.lyrics) audioOnly++;
      if (result.lyricsIssue === 'missing') missingLyrics++;
      else if (result.lyricsIssue) {
        const reason = result.lyricsIssue === 'unsynced' ? '未核对到这版音频的同步时码，可在本地曲库核对后补齐'
          : '歌词来源暂不可用，可稍后重试';
        lyricWarnings.push(`${title}：音频已在曲库，歌词未保存（${reason}）`);
      }
      if (result.status !== 'conflict') {
        if (result.audio || result.lyrics) files.push({ title, audio: result.audio, lyrics: result.lyrics });
        if (result.audio) setDownloadedKeys(before => new Set(before).add(row.key));
      }
    }
    const texts: CollectionItem[] = [];
    const locals = new Map<string, LocalTrack>();
    const localChoices: LocalLyricChoice[] = [];
    const approval = targets.length === 1 && explicit?.key === targets[0].key && explicit.approval.mode === 'original' &&
      state.detail?.key === explicit.key && state.detail.timingKey && choices.get(explicit.key) === explicit.approval.candidateId
      ? { timingKey: state.detail.timingKey, confirmedTimingId: explicit.approval.candidateId } : undefined;
    const downloadable = (track: SongSummary) => canDownload(track) || !!approval && track.acceptsTiming;
    const songs = targets.flatMap(row => row.kind === 'song' && downloadable(row.track) ? [
      selectedSong(row),
    ] : []);
    setJob({ busy: true, mode, message: mode === 'save' ? '正在保存到本地曲库…' : '正在准备导出…' });
    try {
      if (mode === 'export' && targets.length === 1 && songs.length === 1) {
        const song = songs[0], edits = metadata.get(songKey(song));
        const file = await fetchSongFile(song, signal, undefined, lyricScript, edits, song.acceptsTiming ? approval : undefined,
          coverChoices.get(songKey(song)));
        signal.throwIfAborted(); download(file.name, file.file); remember([{ item: song, audio: file.audio }]);
        finish({ kind: glyphNotice(file.bundle?.lyricInfo.residualGlyphs) ? 'warning' : 'success', message: `已发起「${edits?.manualTitle ?? song.title}」的${!file.bundle ? ' MP3 下载。' : file.bundle.lyricInfo.kind === 'plain' ? '音频与纯文本歌词下载（无时码）。' : '音频与配套歌词下载。'}${glyphNotice(file.bundle?.lyricInfo.residualGlyphs)}` }); return;
      }
      for (const [index, row] of targets.entries()) {
        signal.throwIfAborted();
        setJob({ busy: true, mode, message: `${mode === 'save' ? '保存' : '准备导出'} ${index + 1}/${targets.length} · ${row.track.title}` });
        if (row.kind === 'song' && (downloadable(row.track) || mode === 'save' && row.track.provider === 'lrclib')) {
          if (mode === 'save') {
            try {
              const track = selectedSong(row);
              const edits = metadata.get(songKey(track));
              const result = await jsonRequest<SongLocalSaveResult>(`${trackPath(track)}/save`, signal,
                { lyricScript, ...approval, ...(track.provider === 'bilibili-video' ? { lyricSource: state.lyricSource === 'recording' ? 'recording' : 'lrclib' } : {}),
                  ...videoMetadataPayload(track, edits),
                  ...(coverChoices.get(songKey(track)) ? { coverReleaseId: coverChoices.get(songKey(track)) } : {}),
                  ...(track.provider === 'lrclib' && track.id !== row.track.id ? { alternate: true } : {}) });
              recordSave(row, result, edits?.manualTitle ?? track.title);
            } catch (error) { signal.throwIfAborted(); skipped.push(`${row.track.title}：${failure(error).message}`); }
          }
          continue;
        }
        if (row.kind === 'song' && row.track.acceptsTiming) {
          skipped.push(`${row.track.title}：请单首试听并确认同版时码`); continue;
        }
        if (mode === 'save' && row.kind === 'song') { skipped.push(`${row.track.title}：该来源未开放音频下载，也没有可单独保存的歌词`); continue; }
        try {
          const detail = await resolve(row, signal);
          if (mode === 'save' && detail.local) {
            if (detail.local.hasLyrics && detail.local.lyricsKind !== 'plain') {
              existingLyrics++;
              if (detail.local.lyricsKind === 'protected') warnProtectedLyrics(row.track.title);
              continue;
            }
            if (detail.local.lyricsKind === 'plain' && detail.timing?.status !== 'review') {
              skipped.push(`${row.track.title}：已有纯文本，请打开这一首单独查找时码`); continue;
            }
            const plan = planLocalWrite(detail.local, detail.timing ?? detail.result, choices.get(row.key), targets.length === 1 && explicit?.key === row.key ? explicit.approval : undefined);
            if (plan.status === 'ready') localChoices.push(plan.choice);
            else {
              const reason = plan.status === 'upgrade-approval' ? '已有纯文本，请打开这一首单独补时码'
                : plan.status === 'version-approval' ? '请先在右侧选择匹配的歌词版本'
                : '没有核对到可用时码，歌词未保存';
              skipped.push(`${row.track.title}：${reason}`);
            }
            continue;
          }
          if (mode === 'save' && row.kind === 'catalog') {
            if (state.lyricSource === 'recording') { skipped.push(`${row.track.title}：请先选择 LRCLIB 查找歌词`); continue; }
            const candidateId = choices.get(row.key);
            if (detail.result.status === 'review' && candidateId === undefined) {
              skipped.push(`${row.track.title}：请先选择歌词版本，再保存`); continue;
            }
            const chosen = chooseLyrics(detail.result, candidateId, detail.track);
            if (!chosen || chosen.result.status !== 'timed' || lyricText(chosen.result) === null) {
              skipped.push(`${row.track.title}：歌词没有有效时码，无法保存为可联动歌词`); continue;
            }
            recordSave(row, await jsonRequest<SongLocalSaveResult>('/api/local-library/lyrics-only', signal, { track: row.track, candidateId, lyricScript }));
            continue;
          }
          const candidateId = choices.get(row.key);
          if (detail.result.status === 'review' && candidateId === undefined) {
            skipped.push(`${row.track.title}：歌词版本待核对，请先选择版本`); continue;
          }
          const chosen = chooseLyrics(candidateId !== undefined && detail.timing?.status === 'review' ? detail.timing : detail.result, candidateId, detail.track);
          if (!chosen || lyricText(chosen.result) === null) { skipped.push(`${row.track.title}：暂无可导出的歌词，或需要选择版本`); continue; }
          texts.push({ track: detail.track, result: chosen.result });
          if (detail.local) locals.set(detail.local.id, detail.local);
        } catch (error) { signal.throwIfAborted(); skipped.push(`${row.track.title}：${failure(error).message}`); }
      }
      if (localChoices.length) {
        const response = await jsonRequest<{ results: LocalSaveResult[] }>('/api/local-library/save', signal, { tracks: localChoices, lyricScript });
        const saved = new Set<string>();
        for (const result of response.results) {
          const row = targets.find(row => row.kind === 'local' && row.track.id === result.id);
          const title = row?.track.title ?? '歌曲';
          if (result.status === 'saved') { addedLyrics++; saved.add(result.id); }
          else if (result.status === 'exists') {
            existingLyrics++;
            if (result.lyricsKind === 'protected') warnProtectedLyrics(title);
          }
          else { skipped.push(`${title}：${saveReason[result.status]}`); continue; }
          if (result.residualGlyphs?.length) lyricWarnings.push(`${title}：字形待核对（${result.residualGlyphs.slice(0, 8).join('、')}）`);
          if (result.file) files.push({ title, ...(row?.kind === 'local' ? { audio: row.track.file } : {}), lyrics: result.file });
        }
        state.markLocalSaved(saved);
      }
      if (mode === 'export') {
        const data = exportEntries(texts, locals, lyricScript);
        for (const item of data.manifest.tracks) {
          if (!item.file && item.error) skipped.push(`${item.title}：${item.error}`);
          else if (item.residualGlyphs) lyricWarnings.push(`${item.title}：${glyphNotice(item.residualGlyphs)}`);
        }
        if (targets.length === 1 && data.files.length === 1 && !songs.length) {
          download(data.files[0].name.split('/').at(-1) ?? lrcFilename(targets[0].track.title), new Blob([data.files[0].text], { type: 'text/plain;charset=utf-8' }));
          done = 1;
        } else {
          const songBatch = songs.length ? await prepareSongBatch(songs, signal,
            progress => setJob({ busy: true, mode, message: `下载 ${progress.current}/${progress.total} · ${progress.title ?? ''}` }), undefined, undefined, lyricScript, metadata,
            coverChoices) : undefined;
          if (songBatch) {
            if (songBatch.residualGlyphs.length) lyricWarnings.push(glyphNotice(songBatch.residualGlyphs));
            for (const track of songBatch.remaining) skipped.push(`${track.title}：${songBatch.error?.message ?? '未能下载'}`);
          }
          signal.throwIfAborted();
          if (songBatch?.archive) {
            const { default: JSZip } = await import('jszip');
            const zip = await JSZip.loadAsync(songBatch.archive);
            for (const file of data.files) {
              let name = file.name, n = 2;
              while (zip.file(name)) name = `${file.name.slice(0, -4)} [歌词 ${n++}].lrc`;
              zip.file(name, file.text);
            }
            if (data.files.length) zip.file('lyrics-manifest.json', JSON.stringify(data.manifest, null, 2));
            const archive = await zip.generateAsync({ type: 'blob', compression: 'DEFLATE' });
            signal.throwIfAborted(); download('听页-歌曲与歌词.zip', archive);
            remember(songBatch.completed); done += songBatch.completed.length;
          } else if (data.files.length) {
            const archive = await createArchive(data); signal.throwIfAborted(); download('听页-歌词.zip', new Blob([archive]));
          }
          done += data.files.length;
        }
      }
      const attachment = [pairedLyrics && `${pairedLyrics} 份同步歌词`, audioOnly && `${audioOnly} 首仅音频`].filter(Boolean).join('，');
      const summary = mode === 'save' ? [done && `已保存 ${done} 首歌曲${attachment ? `（${attachment}）` : ''}`, addedLyrics && `已保存 ${addedLyrics} 首歌词`,
        standaloneLyrics && `已保存 ${standaloneLyrics} 份独立歌词（无音频）`, existingSongs && `${existingSongs} 首已在曲库`, existingLyrics && `${existingLyrics} 份歌词已存在`].filter(Boolean) : [];
      if (missingLyrics) lyricWarnings.unshift(state.lyricSource === 'recording'
        ? `${missingLyrics} 首没有随曲歌词，可选择 LRCLIB 查找`
        : `${missingLyrics} 首在 LRCLIB 未找到匹配歌词，音频不受影响`);
      if (plainLyrics) lyricWarnings.push(`${plainLyrics} 份歌词已保存为纯文本（无时码，不进行逐句同步）`);
      if (existingPlainLyrics) lyricWarnings.push(`${existingPlainLyrics} 份已有歌词是纯文本（无时码，可在本地曲库查找时码）`);
      const limit = rows.length > 50 ? '每次最多处理 50 首，请继续处理剩余歌曲。' : '';
      if (mode === 'save') {
        const notes = skipped.length ? `未处理 ${skipped.length} 首：${skipped.slice(0, 3).join('；')}${skipped.length > 3 ? '…' : '。'}` : '';
        const warnings = lyricWarnings.length ? `${lyricWarnings.slice(0, 3).join('；')}${lyricWarnings.length > 3 ? ` 等 ${lyricWarnings.length} 首。` : '。'}` : '';
        finish({ kind: !summary.length ? 'error' : skipped.length || lyricWarnings.length || limit ? 'warning' : 'success',
          message: `${summary.length ? `${summary.join(' · ')}。` : ''}${warnings}${notes}${limit}` || '没有可保存的内容。' }, files);
      } else finish({ kind: !done ? 'error' : skipped.length || lyricWarnings.length || limit ? 'warning' : 'success',
        message: `导出 ${done} 首${skipped.length ? `，跳过 ${skipped.length} 首。${skipped.slice(0, 3).join('；')}` : done ? '，下载已发起。' : '，没有可下载的内容。'}${lyricWarnings.length ? ` ${lyricWarnings.slice(0, 3).join('；')}` : ''}${limit}` });
    } catch (error) {
      if (!controller.signal.aborted) finish({ kind: 'error', message: `${done + addedLyrics + standaloneLyrics ? `已写入 ${done + addedLyrics + standaloneLyrics} 项。` : ''}${signal.aborted ? '处理超时，请检查已保存文件后重试。' : failure(error).message}` }, files);
    } finally { if (task.current === controller) task.current = undefined; }
  }
  return { job, audioFiles, downloadedKeys, run, saveStandaloneLyric, artistRequest, confirmArtists, cancelArtists, clearJob: () => { if (!task.current) setJob(undefined); } };
}
