import type { WorkspaceRow } from '../src/workbench';
import type { SongSummary } from '../src/song-types';
import { manualVideoArtist, manualVideoTitle, videoLyricArtistHint, type VideoMetadataOverride } from '../src/video-lyrics';

export function videoMetadataPayload(track: SongSummary, override?: VideoMetadataOverride): VideoMetadataOverride {
  if (track.provider !== 'bilibili-video') return {};
  const manualArtist = track.artist.trim() ? undefined : manualVideoArtist(override?.manualArtist);
  const manualTitle = manualVideoTitle(override?.manualTitle);
  return { ...(manualArtist ? { manualArtist } : {}), ...(manualTitle ? { manualTitle } : {}) };
}

/** A search hint selects the local folder without changing the source recording credit. */
export function uncreditedVideoSavePayload(row: WorkspaceRow, query = '', override?: VideoMetadataOverride) {
  if (row.kind !== 'song' || row.track.provider !== 'bilibili-video') return {};
  const payload = videoMetadataPayload(row.track, override);
  const saveArtistHint = row.track.artist.trim() || payload.manualArtist ? undefined : videoLyricArtistHint(query);
  return { ...payload, ...(saveArtistHint ? { saveArtistHint } : {}) };
}

/** When a credit needs confirmation, allow title review for the entire selected video batch. */
export function videoArtistRequests(tracks: readonly SongSummary[], query = ''): SongSummary[] {
  if (videoLyricArtistHint(query)) return [];
  const videos = [...new Map(tracks.filter(track => track.provider === 'bilibili-video')
    .map(track => [track.id, track])).values()];
  return videos.some(track => !track.artist.trim()) ? videos : [];
}
