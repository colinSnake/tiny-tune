import { LoaderCircle } from 'lucide-react';
import { useRef, useState, type FormEvent } from 'react';
import { chooseLyrics, selectionSaveNotice, type WorkspaceRow } from '../src/workbench';
import { songProviderLabels, type SongSummary } from '../src/song-types';
import type { LyricCandidate } from '../src/types';
import { formatTime, parseLrc } from '../src/lrc';
import { useWorkbenchActions } from './workbench-actions';
import { WorkbenchPlayer, WorkbenchPlayerWaiting } from './workbench-player';
import { WorkbenchSongRow } from './workbench-row';
import { WorkbenchArtistDialog } from './workbench-artist-dialog';
import { WorkbenchSaveLocations } from './workbench-save-locations';
import { WorkbenchThemeToggle } from './workbench-theme';
import { useWorkbench, type LyricSource, type SongSearchSource } from './workbench-state';
import { Icon, Status } from './ui';
import { canDownload, songKey } from './song-downloads';
import { lyricText } from '../src/export';
import { defaultLyricScript, type LyricScript } from '../src/lyric-script';
import { validatedLyricKind } from '../src/lyric-quality';

function versionLabel(candidate: LyricCandidate, duration: number | null) {
  const first = parseLrc(candidate.synced).cues.find(cue => cue.lines.length > 0);
  const time = first ? duration !== null && candidate.duration !== null && Math.abs(duration - candidate.duration) <= 2
    ? `首句 ${formatTime(first.ms / 1000, true)}` : '时长待核' : '纯文本';
  return [time, formatTime(candidate.duration), candidate.album || candidate.title, candidate.artist, '#' + candidate.id].join(' · ');
}

function timingDifferenceLabel(seconds: number | null) {
  if (seconds === null) return '录音时长未知';
  if (Math.abs(seconds) <= 2) return '时长接近，时间轴未通过校验';
  return `比录音${seconds > 0 ? '长' : '短'} ${formatTime(Math.abs(seconds))}`;
}

export default function Workbench() {
  const state = useWorkbench();
  const composing = useRef(false);
  const [checked, setChecked] = useState<Set<string>>(new Set());
  const [choices, setChoices] = useState<Map<string, number>>(new Map());
  const [coverChoices, setCoverChoices] = useState<ReadonlyMap<string, string>>(new Map());
  const [lyricScript, setLyricScript] = useState<LyricScript>(defaultLyricScript);
  const actions = useWorkbenchActions(state, choices, lyricScript, coverChoices);
  const [correcting, setCorrecting] = useState(false);
  const [playingKey, setPlayingKey] = useState('');
  const [previewRequest, setPreviewRequest] = useState<{ key: string; id: number }>();
  const previewSequence = useRef(0);
  const detail = state.detail?.key === state.selected?.key ? state.detail : undefined;
  const candidateId = detail ? choices.get(detail.key) : undefined;
  const lyricReview = detail?.timing?.status === 'review' ? detail.timing : detail?.result;
  const chosen = detail ? chooseLyrics(candidateId !== undefined && detail.timing?.status === 'review' ? detail.timing : detail.result, candidateId, detail.track) : undefined;
  const lyricVersions = lyricReview?.status === 'review' ? lyricReview.candidates : [];
  const videoLyricReview = detail?.song?.provider === 'bilibili-video' && lyricReview?.status === 'review';
  const hasTimingReview = !!detail?.timingKey && lyricReview?.status === 'review';
  const requiresLyricChoice = lyricReview?.status === 'review';
  const lrclibRow = state.selected?.kind === 'song' && state.selected.versions.length > 1 ? state.selected : undefined;
  const busy = !!actions.job?.busy;
  const saving = actions.job?.busy && actions.job.mode === 'save';
  const chosenRows = state.rows.filter(row => checked.has(row.key));
  const activeRows = chosenRows.length ? chosenRows : state.selected ? [state.selected] : [];
  const saveNotice = state.localEnabled ? selectionSaveNotice(activeRows) : undefined;
  const singleLocal = activeRows.length === 1 && activeRows[0].kind === 'local' && activeRows[0].key === state.selected?.key;
  const activeLocal = singleLocal ? detail?.local : undefined;
  const upgradesPlain = activeLocal?.lyricsKind === 'plain';
  const timedChoice = chosen?.result.status === 'timed';
  const approveTiming = hasTimingReview && timedChoice && candidateId !== undefined && activeRows.length === 1 &&
    activeRows[0].key === detail?.key && detail.song && (canDownload(detail.song) || detail.song.acceptsTiming);
  const needsTiming = activeRows.length === 1 && activeRows[0].key === detail?.key && detail.song?.acceptsTiming &&
    (!timedChoice || requiresLyricChoice && !approveTiming || detail.song.lyrics?.kind !== 'timed' && !approveTiming);
  const lyricCandidate = chosen?.candidate;
  const candidateHasTiming = !!lyricCandidate && validatedLyricKind(lyricCandidate.synced, lyricCandidate.duration, 0) === 'timed';
  const selectedPlainLyric = state.selected?.kind === 'song' && state.selected.track.provider === 'lrclib' && detail?.key === state.selected.key && chosen?.result.status === 'plain';
  const canSaveStandaloneLyric = state.localEnabled && state.lyricSource !== 'recording' && detail?.song?.provider === 'bilibili-video' &&
    lyricCandidate && lyricCandidate.id > 0 && candidateHasTiming && (!videoLyricReview || candidateId !== undefined) && chosen && lyricText(chosen.result) !== null;

  function select(row: WorkspaceRow) { if (row.key !== state.selected?.key) { setPlayingKey(''); setPreviewRequest(undefined); } state.select(row); actions.clearJob(); }
  function preview(row: WorkspaceRow) { select(row); setPreviewRequest({ key: row.key, id: ++previewSequence.current }); }
  function toggle(row: WorkspaceRow) { setChecked(before => { const next = new Set(before); if (next.has(row.key)) next.delete(row.key); else next.add(row.key); return next; }); }
  function chooseCandidate(id: number) { if (detail) setChoices(before => new Map(before).set(detail.key, id)); }
  function clearLyricChoice() {
    if (!detail) return;
    const key = detail.key;
    setChoices(before => {
      if (!before.has(key)) return before;
      const next = new Map(before);
      next.delete(key);
      return next;
    });
  }
  function retryLyrics() {
    clearLyricChoice();
    state.retryDetail();
  }
  function changeLyricSource(source: LyricSource) {
    setChoices(new Map());
    state.changeLyricSource(source);
  }
  const lyricSourceControl = <select className="wb-source-select" aria-label="歌词来源" value={state.lyricSource}
    onChange={event => changeLyricSource(event.currentTarget.value as LyricSource)}>
    <option value="auto" title="优先使用随曲时码，缺少时向 LRCLIB 查询歌名和歌手">自动 · 优先时码</option>
    <option value="recording">本地 / 随曲歌词</option>
    <option value="lrclib">LRCLIB</option>
  </select>;
  function chooseVersion(version: SongSummary) { state.chooseVersion(version); }
  function submit(event: FormEvent<HTMLFormElement>) { event.preventDefault(); if (composing.current || !state.query.trim()) return; state.search(); setChecked(new Set()); setChoices(new Map()); setCoverChoices(new Map()); setPlayingKey(''); setPreviewRequest(undefined); }
  function chooseCover(releaseId: string) {
    if (!detail?.song) return;
    const key = songKey(detail.song);
    setCoverChoices(previous => {
      const next = new Map(previous);
      if (releaseId) next.set(key, releaseId);
      else next.delete(key);
      return next;
    });
  }
  function runAction(mode: 'save' | 'export') {
    if (!activeRows.length) return;
    const approval = activeRows.length === 1 && chosen && detail?.key === activeRows[0].key && (!requiresLyricChoice || candidateId !== undefined)
      ? { key: activeRows[0].key, approval: { candidateId: chosen.candidate.id, mode: chosen.mode } } : undefined;
    void actions.run(activeRows, mode, approval);
  }
  return <main className="shell wb-shell">
    <header className="site-header"><div className="header-inner"><a className="brand" href="/" aria-label="听页"><span className="brand-icon"><img className="brand-mark" src="/tingye-logo.svg" alt="" /></span><span className="brand-wordmark">听页 <small>歌曲与歌词工作台</small></span></a>
      <form className="search-form song-search wb-search" role="search" aria-label="搜索歌曲或歌手" onSubmit={submit}>
        <select className="wb-source-select" aria-label="歌曲来源" value={state.songSource}
          onChange={event => state.setSongSource(event.currentTarget.value as SongSearchSource)}>
          <option value="all">全部来源</option>
          {state.localEnabled && <option value="local">本地曲库</option>}
          {state.providers.map(source => <option key={source} value={source}>{songProviderLabels[source]}</option>)}
          <option value="musicbrainz">MusicBrainz</option>
        </select>
        <label className="search-input"><Icon name="search" /><input type="search" aria-label="歌手、歌名" placeholder="歌名或歌手，例如：伍佰 挪威的森林" value={state.query} maxLength={120} required
          onChange={event => state.setQuery(event.target.value)} onCompositionStart={() => { composing.current = true; }}
          onCompositionEnd={() => { composing.current = false; }} onKeyDown={event => { if (event.key === 'Enter' && (event.nativeEvent.isComposing || composing.current)) event.preventDefault(); }} /></label>
        <button type="submit" className="button primary" disabled={state.searching && state.submitted === state.query.trim() && state.submittedSongSource === state.songSource}><Icon name="search" size={16} />搜索</button>
      </form>
      <div className="wb-header-actions"><span className="wb-root" title={state.root || '尚未配置本地音乐目录'}><Icon name="folder" size={15} /><span>{state.localEnabled ? '保存位置 · ' + (state.root.split(/[\\/]/u).filter(Boolean).at(-1) ?? state.root) : '本地曲库未配置'}</span></span>
        <WorkbenchThemeToggle />
      </div>
    </div></header>

    <section className="wb-actions-toolbar" aria-label="统一下载与保存">
      <div className="wb-actions-context"><div><span>{chosenRows.length ? `已选 ${chosenRows.length} 首歌曲` : state.submitted ? '搜索结果' : '歌曲与歌词工作台'}</span><h1 className="wb-page-title" title={state.submitted || undefined}>{state.submitted || '歌曲与歌词'}</h1></div></div>
      <div className="wb-actions-buttons">
        <label className="wb-lyric-script" title="应用于歌词预览、保存与下载">歌词字形<select aria-label="歌词字形" disabled={busy} value={lyricScript}
          onChange={event => setLyricScript(event.currentTarget.value === 'original' ? 'original' : defaultLyricScript)}>
          <option value="simplified">简体中文</option><option value="original">保留原文</option>
        </select></label>
        <button type="button" className="button ghost" disabled={busy || !activeRows.length || needsTiming || (!chosenRows.length && !!detail && !(detail.song && canDownload(detail.song)) && (!chosen || lyricText(chosen.result) === null))} onClick={() => runAction('export')}><Icon name="download" size={16} />{approveTiming && detail?.song?.acceptsTiming ? '确认同版并下载' : '一键下载'}</button>
        <button type="button" className="button primary wb-save-button" aria-busy={saving || undefined} aria-describedby={saveNotice ? 'wb-save-notice' : undefined}
          disabled={busy || !activeRows.length || !state.localEnabled || needsTiming || selectedPlainLyric || (singleLocal && (!activeLocal || !timedChoice || requiresLyricChoice && candidateId === undefined || activeLocal.hasLyrics && !upgradesPlain))}
          onClick={() => runAction('save')}>
          {saving ? <LoaderCircle className="wb-save-spinner" size={16} aria-hidden="true" /> : <Icon name="folder" size={16} />}
          {saving ? '正在保存' : approveTiming ? '确认同版并保存' : upgradesPlain ? '补齐歌词时码' : '保存到本机目录'}</button></div>
      {saveNotice && <p className="wb-save-notice" id="wb-save-notice">{saveNotice}</p>}
      {actions.job?.busy && <p className="wb-action-status" role="status"><span className="search-spinner" /> {actions.job.message}</p>}
      {actions.job?.busy === false && actions.job.files && <WorkbenchSaveLocations root={state.root} files={actions.job.files} />}
    </section>

    <section className="wb-layout" aria-label="歌曲与歌词工作区">
      <section className="panel wb-list" aria-labelledby="wb-list-title">
        <div className="panel-top"><div><h2 id="wb-list-title">歌曲与版本</h2><p aria-live="polite">{state.submitted ? `${state.rows.length} 首结果${state.artist ? ` · ${state.artist.name}` : ''}` : '搜索歌手或歌名开始'}</p></div>
          {state.searching && <span className="search-spinner" aria-label="正在搜索" />}</div>
        <div className="wb-list-content" id="wb-results" tabIndex={0} aria-label="歌曲搜索结果">
        {state.artists.length > 0 && <div className="wb-artists" aria-label="选择歌手">{state.artists.map(artist => <button type="button" key={artist.id} className="button ghost" onClick={() => state.chooseArtist(artist)}>{artist.name}</button>)}</div>}
          {state.rows.map(row => <WorkbenchSongRow key={row.key} row={row} selected={state.selected?.key === row.key} checked={checked.has(row.key)} busy={busy} playing={playingKey === row.key} downloadedKeys={actions.downloadedKeys}
            onSelect={() => select(row)} onToggle={() => toggle(row)} onPreview={() => preview(row)} onDownload={() => { select(row); void actions.run([row], 'export'); }} />)}
          {!state.rows.length && state.submitted && !state.searching && <div className="wb-empty">没有找到歌曲或本地文件。</div>}
          {state.next !== null && <button type="button" className="button ghost wb-more" disabled={state.catalogBusy} onClick={state.loadMore}>{state.catalogBusy ? '载入中…' : '载入更多歌曲'}</button>}
        </div>
        <div className="wb-list-actions">{chosenRows.length ? <><span>已选 {chosenRows.length} 首</span><button className="text-button" type="button" disabled={busy} onClick={() => setChecked(new Set())}>取消选择</button></> : <small>勾选歌曲后可批量操作（每次最多 50 首）</small>}</div>
      </section>
      <section className="wb-detail" aria-label="试听与歌词">
        <div className="wb-detail-content">
          {!detail ? <WorkbenchPlayerWaiting searching={state.searching || !!state.selected} submitted={!!state.submitted} lyricSourceControl={lyricSourceControl} />
            : <WorkbenchPlayer key={detail.key} detail={detail} autoPlay={state.autoPlay} playRequest={previewRequest?.key === detail.key ? previewRequest.id : undefined}
              onPlaybackChange={playing => setPlayingKey(previous => playing ? detail.key : previous === detail.key ? '' : previous)}
              coverChoice={detail.song ? coverChoices.get(songKey(detail.song)) : undefined} onCoverChoice={chooseCover}
              result={chosen?.result ?? detail.result} lyricScript={lyricScript} audioFile={actions.audioFiles.get(detail.song ? `${detail.song.provider}:${detail.song.id}` : '')}
              lyricSourceControl={lyricSourceControl} lyricSource={state.lyricSource} lyricStatus={hasTimingReview && candidateId === undefined ? <span className="status status-review">时码待核对</span> : detail.result.status !== 'error' && <Status result={chosen?.result ?? detail.result} />} onRetry={detail.result.status !== 'running' && !detail.findingTiming ? retryLyrics : undefined}
              lyricActions={canSaveStandaloneLyric && <button className="text-button" type="button" disabled={busy}
                title="按 LRCLIB 的歌名和歌手保存带时码歌词到独立歌词目录；录音版本仍需核对"
                onClick={() => void actions.saveStandaloneLyric(lyricCandidate.id, lyricCandidate.title)}>另存独立歌词</button>}
              retryLabel={state.lyricSource !== 'recording' && detail.local?.lyricsKind === 'plain' ? '查找歌词时码' : undefined}
              lyricOptions={<>
                {detail.song?.provider === 'bilibili-video' && state.lyricSource !== 'recording' && detail.result.status !== 'running' &&
                  <button type="button" className="text-button wb-correct" disabled={busy} onClick={() => setCorrecting(true)}>校正歌名和歌手</button>}
                {lrclibRow && <label className="wb-version">歌词版本<select aria-label="歌词版本" value={state.version?.id ?? lrclibRow.versions[0].id} onChange={event => { const choice = lrclibRow.versions.find(item => item.id === event.target.value); if (choice) chooseVersion(choice); }}>{lrclibRow.versions.map(version => <option key={version.id} value={version.id}>{version.lyricsKind === 'timed' ? '时码' : '纯文本'} · {version.album || version.title} · {version.artist} · {formatTime(version.duration)}</option>)}</select></label>}
                {lyricVersions.length > 0 && <label className="wb-version">匹配歌词<select aria-label="匹配歌词" value={(requiresLyricChoice ? candidateId : chosen?.candidate.id) ?? ''} onChange={event => chooseCandidate(Number(event.target.value))}>{(!chosen || requiresLyricChoice && candidateId === undefined) && <option value={''} disabled>{hasTimingReview ? '选择时码版本' : '选择歌词版本'}</option>}{lyricVersions.map((candidate: LyricCandidate) => <option key={candidate.id} value={candidate.id}>{versionLabel(candidate, detail.track.duration)}</option>)}</select></label>}
                {(videoLyricReview || hasTimingReview) && candidateId === undefined && <p className="wb-hint" role="status">{hasTimingReview ? '已找到时码。选择版本核对歌词与录音，确认后可单首配套保存。' : '当前预览首个版本，可切换查看其他歌词。'}</p>}
                {hasTimingReview && timedChoice && <p className="wb-hint" role="status">{approveTiming ? '请先核对开头、中段和结尾。确认同版后才会写入配套歌词。' : '时间轴仅供核对，批量保存和 MP3 下载不附带此歌词。'}</p>}
                {chosen?.mode === 'plain' && detail.timingNote && <p className="wb-hint" role="status">{detail.timingNote}</p>}
                {(!hasTimingReview || candidateId !== undefined) && chosen?.mode === 'plain' && !detail.timingNote && detail.song?.provider === 'bilibili-video' && state.lyricSource !== 'recording' && <p className="wb-hint" role="status">
                  {candidateHasTiming ? '尚未核对这段录音，歌词可单独保存。' : '此版本没有有效时码，不能保存为可联动歌词。'}</p>}
                {detail.timingAlternatives?.length ? <ul className="wb-timing-candidates" aria-label="未配套的时码候选">
                  {detail.timingAlternatives.map(candidate => <li key={candidate.id}>
                    {[candidate.title, candidate.album].filter(Boolean).join(' · ')} · {formatTime(candidate.duration)} · {timingDifferenceLabel(candidate.durationDifferenceSeconds)}
                  </li>)}
                </ul> : null}
                {detail.song?.provider === 'lrclib' && chosen?.result.status === 'plain' && <p className="wb-hint" role="status">此歌词没有时码，不能保存为可联动歌词。</p>}
                {chosen?.mode === 'plain' && detail.song?.provider !== 'bilibili-video' && <p className="wb-hint" role="status">未核对到这版音频的可用时码，仅供阅读。</p>}
                {requiresLyricChoice && !videoLyricReview && !hasTimingReview && !upgradesPlain && candidateId === undefined && <p className="wb-lyric-note">请选择与录音相符的歌词版本后再保存。</p>}
                {(detail.local?.embeddedLyrics || detail.song?.embeddedLyrics) && state.lyricSource !== 'lrclib' && <p className="wb-lyric-note">音频内含歌词，保存时保留原始音频。</p>}
                {needsTiming && !hasTimingReview && detail.result.status !== 'running' && <p className="wb-lyric-note">尚无可配套的同版时码，可试听原曲或切换歌词来源。</p>}
                {detail.local?.lyricsKind === 'timed' && detail.result.status === 'timed' && detail.result.candidate.id === -1 && <p className="wb-lyric-note">正在使用本地同步歌词。</p>}
                {detail.local?.lyricsKind === 'plain' && !timedChoice && <p className="wb-lyric-note" role="status">{detail.findingTiming ? '正在查找时码，仍显示本地歌词。'
                  : detail.timing?.status === 'missing' ? '未找到这版录音可用的时码，已保留本地歌词。'
                  : detail.timing?.status === 'review' ? '请核对同版歌词，确认后再补齐时码。' : '这份歌词没有时码，播放时不会自动跟唱。'}</p>}
                {detail.local?.lyricsKind === 'protected' && <p className="wb-lyric-note">已有歌词无法安全读取或配对，原文件未改动。</p>}
              </>} />}
        </div>
      </section>
    </section>

    {correcting && detail?.song && <WorkbenchArtistDialog tracks={[detail.song]} mode="lookup" onDismiss={() => setCorrecting(false)}
      onConfirm={metadata => { setCorrecting(false); clearLyricChoice(); setCoverChoices(previous => { const next = new Map(previous); next.delete(songKey(detail.song!)); return next; }); state.correctVideo(metadata.get(detail.key) ?? {}); }} />}
    {actions.artistRequest && <WorkbenchArtistDialog tracks={actions.artistRequest.tracks}
      mode={actions.artistRequest.mode} onConfirm={actions.confirmArtists} onDismiss={actions.cancelArtists} />}

    <footer className="site-footer wb-footer"><span>听页 · 歌曲与歌词工作台</span><span>只下载来源明确开放的音频。有匹配歌词时可一起保存。</span></footer>
  </main>;
}
