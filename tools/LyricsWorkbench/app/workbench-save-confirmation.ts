import type { SongSummary } from '../src/song-types';
import { manualVideoArtist, manualVideoTitle, type VideoMetadataOverride } from '../src/video-lyrics';

export function videoMetadataPayload(track: SongSummary, override?: VideoMetadataOverride) {
  if (track.provider !== 'bilibili-video') return {};
  const manualArtist = track.artist.trim() ? undefined : manualVideoArtist(override?.manualArtist);
  const manualTitle = manualVideoTitle(override?.manualTitle);
  return {
    ...(track.videoSearchContext ? { videoSearchContext: track.videoSearchContext } : {}),
    ...(manualArtist ? { manualArtist } : {}),
    ...(manualTitle ? { manualTitle } : {}),
  };
}

export function videoArtistRequests(tracks: readonly SongSummary[]): SongSummary[] {
  const videos = [...new Map(tracks.filter(track => track.provider === 'bilibili-video')
    .map(track => [track.id, track])).values()];
  return videos.some(track => track.videoTitleUncertain || !track.artist.trim()) ? videos : [];
}
