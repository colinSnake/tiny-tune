import unittest
from pathlib import Path

SOURCE = (Path(__file__).resolve().parents[2] / 'apps/Shared/CatalogViews.swift').read_text()


class CatalogPlaybackFollowTests(unittest.TestCase):
    def test_only_song_catalog_and_artist_album_details_opt_in(self):
        self.assertEqual(SOURCE.count('CatalogScroll(currentTrackID:'), 3)
        root = SOURCE.split('struct Catalog:', 1)[1].split('struct EmptyLibrary:', 1)[0]
        self.assertIn('guard showsSongs else { return nil }', root)
        self.assertIn('currentTrack(in: app.index.catalogTracks)', root)
        artist, album = SOURCE.split('struct ArtistDetail:', 1)[1].split('struct AlbumDetail:', 1)
        self.assertIn('currentTrackID: app.player.currentTrack(in: songs)', artist)
        self.assertIn('currentTrackID: app.player.currentTrack(in: album.tracks)', album)

    def test_scrolling_follows_a_stable_row_id_not_playback_position(self):
        scroll = SOURCE.split('struct CatalogScroll<', 1)[1].split('private var catalogMargin', 1)[0]
        rows = SOURCE.split('struct SongRows:', 1)[1].split('private struct TrackDisplayEditor:', 1)[0]
        self.assertIn('ScrollViewReader { proxy in', scroll)
        self.assertIn('currentTrackID.map { FollowTarget(trackID: $0, sortOrder: sortOrder) }', scroll)
        self.assertIn('.task(id: target)', scroll)
        self.assertIn('proxy.scrollTo(target.trackID)', scroll)
        self.assertIn('.id(track.id)', rows)

    def test_song_sort_retargets_the_same_playing_track(self):
        root = SOURCE.split('struct Catalog:', 1)[1].split('struct EmptyLibrary:', 1)[0]
        self.assertIn('CatalogScroll(currentTrackID: currentSongID, sortOrder: order.rawValue)', root)

    def test_search_song_playback_can_handoff_to_the_library_song_queue(self):
        search = SOURCE.split('struct SearchCatalog:', 1)[1]
        self.assertIn('''SongRows(app: app, tracks: songs, playCollection: songs, showSources: showSources,
                                     allowsSongsHandoff: true)''', search)
