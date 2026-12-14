import { useId, useRef, useState, type FormEvent, type KeyboardEvent } from 'react';
import type { SongSummary } from '../src/song-types';
import { manualVideoArtist, manualVideoTitle, type VideoMetadataOverride } from '../src/video-lyrics';
import { WorkbenchDialog } from './dialog';
import { songKey } from './song-downloads';

type Names = { title: string; artist: string };

function preventComposingSubmit(event: KeyboardEvent<HTMLInputElement>) {
  if (event.key === 'Enter' && event.nativeEvent.isComposing) event.preventDefault();
}

export function WorkbenchArtistDialog({ tracks, mode, onConfirm, onDismiss }: {
  tracks: readonly SongSummary[]; mode: 'save' | 'export';
  onConfirm: (metadata: ReadonlyMap<string, VideoMetadataOverride>) => void; onDismiss: () => void;
}) {
  const id = useId();
  const firstInput = useRef<HTMLInputElement>(null);
  const [names, setNames] = useState(() => new Map<string, Names>(tracks.map(track => [songKey(track), {
    title: track.videoTitleUncertain ? '' : track.title, artist: track.artist.trim(),
  }])));
  const valid = tracks.every(track => {
    const { title, artist } = names.get(songKey(track))!;
    return (title === track.title && !track.videoTitleUncertain || manualVideoTitle(title)) && (track.artist.trim() || manualVideoArtist(artist));
  });
  function update(key: string, field: keyof Names, value: string) {
    setNames(before => new Map(before).set(key, { ...before.get(key)!, [field]: value }));
  }
  function confirm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!valid) return;
    onConfirm(new Map(tracks.map(track => {
      const key = songKey(track), { title, artist } = names.get(key)!;
      // An untouched upload headline must not override the source's resolved song title.
      return [key, { ...(!track.artist.trim() ? { manualArtist: manualVideoArtist(artist) } : {}),
        ...(title === track.title && !track.videoTitleUncertain ? {} : { manualTitle: manualVideoTitle(title) }) }];
    })));
  }
  return <WorkbenchDialog title="确认歌名与歌手" icon="audio" initialFocus={firstInput} onDismiss={onDismiss}
    description={`共 ${tracks.length} 首。${tracks.length > 4 ? '可向下滚动查看其余歌曲。' : ''}请核对歌名与歌手，补全空白项。修改仅用于本次${mode === 'save' ? '保存' : '下载'}。`}>
    <form className="wb-artist-form" onSubmit={confirm}>
      <div className="wb-artist-fields">
        {tracks.map((track, index) => {
          const key = songKey(track), { title, artist } = names.get(key)!;
          const credited = !!track.artist.trim();
          const titleId = `${id}-title-${index}`, artistId = `${id}-artist-${index}`;
          return <fieldset className="wb-artist-row" key={key}>
            <legend title={track.title}>{track.title}</legend>
            <div className="wb-artist-row-fields">
              <div className="wb-artist-field">
                <label htmlFor={titleId}>歌名</label>
                <input ref={index === 0 ? firstInput : undefined} id={titleId} name={`title-${index}`} type="text" value={title} maxLength={120} required
                  autoComplete="off" placeholder="请输入实际歌名" aria-invalid={title !== track.title && !manualVideoTitle(title)}
                  onKeyDown={preventComposingSubmit} onChange={event => update(key, 'title', event.currentTarget.value)} />
              </div>
              <div className="wb-artist-field">
                <label htmlFor={artistId}>歌手名称</label>
                <input id={artistId} name={`artist-${index}`} type="text" value={artist} maxLength={120} required={!credited} readOnly={credited}
                  title={credited ? '保留已识别的演唱者' : undefined} autoComplete="off" placeholder="请输入实际演唱者" aria-invalid={!credited && !!artist && !manualVideoArtist(artist)}
                  onKeyDown={preventComposingSubmit} onChange={event => update(key, 'artist', event.currentTarget.value)} />
              </div>
            </div>
          </fieldset>;
        })}
      </div>
      <footer className="dialog-actions">
        <button type="button" className="button ghost" onClick={onDismiss}>取消</button>
        <button type="submit" className="button primary" disabled={!valid}>{mode === 'save' ? '继续保存' : '继续下载'}</button>
      </footer>
    </form>
  </WorkbenchDialog>;
}
