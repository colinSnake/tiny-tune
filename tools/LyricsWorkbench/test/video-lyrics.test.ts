import assert from 'node:assert/strict';
import test from 'node:test';
import { videoLyricArtistHint, videoPostLyricIdentity, videoSearchEvidence, videoSongIdentity } from '../src/video-lyrics';

test('an explicitly named Wu Bai collection retains the artist instead of promotional text', () => {
  for (const collection of [
    '【伍佰合集】100首伍佰2025年播放量最高的单曲分P合集（带歌词）',
    '【伍佰合集】100首伍佰2023年播放量最高歌曲合集，迷一样的男人',
  ]) assert.deepEqual(videoSongIdentity('1. 挪威的森林', collection), { title: '挪威的森林', artist: '伍佰' });
});

test('numbered parts are cleaned but mixed-artist collections do not invent a single performer', () => {
  assert.deepEqual(videoSongIdentity('0001. 突然的自我', '【伍佰等人的歌曲合集】带滚动歌词（分P版）'), { title: '突然的自我', artist: '' });
  assert.deepEqual(videoSongIdentity('1. 歌曲', '【伍佰、任贤齐合集】'), { title: '歌曲', artist: '' });
});

test('space-separated part numbers are ignored for corroborated credits, not for song titles', () => {
  assert.deepEqual(videoSongIdentity('03 测试歌手 - 测试歌曲', '【测试歌手】精选歌曲合集'), { title: '测试歌曲', artist: '测试歌手' });
  assert.deepEqual(videoSongIdentity('12 楼 - 王力宏', '【4K】王力宏經典合集'), { title: '12 楼', artist: '王力宏' });
  assert.deepEqual(videoSongIdentity('王力宏 - 12 楼', '【4K】王力宏經典合集'), { title: '12 楼', artist: '王力宏' });
});

test('video lyric lookup reads clear credits without changing the source title', () => {
  for (const title of [
    '《告白气球》周杰伦丨百万级录音棚试听丨【Hi-Res无损】',
    '【4K60帧】《告白气球》——周杰伦',
    '《告白气球》 - 周杰伦',
    '周杰伦《告白气球》',
    '【4K Hi-Res】告白气球-周杰倫',
    '《测试歌曲》 - 演唱：测试歌手',
  ]) {
    const identity = title.includes('测试歌曲') ? { title: '测试歌曲', artist: '测试歌手' } : { title: '告白气球', artist: '周杰伦' };
    assert.deepEqual(videoPostLyricIdentity(title), identity);
  }
});

test('a title without an explicit, unambiguous performer is not used for video lyric lookup', () => {
  for (const title of [
    '《告白气球》百万级录音棚试听',
    '《告白气球》周杰伦丨某某翻唱',
    '《告白气球》周杰伦、另一歌手',
    '《告白气球》周杰伦丨另一歌手演唱',
    '《告白气球》— 原唱：周杰伦',
    '《告白气球》周杰伦 — 伴奏',
    '《告白气球》周杰伦 cover',
  ]) assert.equal(videoPostLyricIdentity(title), undefined, title);
});

test('a lookup hint cannot override a conflicting collection performer or rename a credited recording', () => {
  const raw = '《告白气球》 - 周杰倫';
  assert.deepEqual(videoSongIdentity(raw), { title: '告白气球', artist: '周杰伦' });
  assert.deepEqual(videoPostLyricIdentity(raw, '周杰倫'), { title: '告白气球', artist: '周杰伦' });
  assert.equal(videoPostLyricIdentity(raw, '另一位歌手'), undefined);
});

test('a bracketed artist corroborated by a part credit wins over collection descriptors', () => {
  const collection = '精选【陈势安】经典歌曲合集！分集播放，带歌词，无损音质，推荐收藏！！！';
  assert.deepEqual(videoSongIdentity('天后-陈势安', collection), { title: '天后', artist: '陈势安' });
  assert.deepEqual(videoSongIdentity('2. 心之所往 - 陈势安-', collection), { title: '心之所往', artist: '陈势安' });
  assert.deepEqual(videoSongIdentity('2. 天后 - 另一位歌手', collection), { title: '天后 - 另一位歌手', artist: '', videoTitleUncertain: true });
  assert.deepEqual(videoSongIdentity('1. 天后', '【国语】经典歌曲合集'), { title: '天后', artist: '' });
  assert.deepEqual(videoSongIdentity('天后 - 经典'), { title: '天后 - 经典', artist: '', videoTitleUncertain: true });
});

test('an explicitly named Zhang Jie credit takes precedence over a conflicting collection title', () => {
  assert.deepEqual(videoSongIdentity('张杰 - 铭记', '铭记华语歌曲合集'), { title: '铭记', artist: '张杰' });
  assert.deepEqual(videoSongIdentity('张杰 - 天下', '天下怀旧金曲合集'), { title: '天下', artist: '张杰' });
});

test('Imagine Dragons search aliases resolve only as lyric lookup hints', () => {
  assert.equal(videoLyricArtistHint('梦龙乐队'), 'Imagine Dragons');
  assert.equal(videoLyricArtistHint('Imagine Dragons'), 'Imagine Dragons');
  assert.equal(videoLyricArtistHint(' imagine   dragons '), 'Imagine Dragons');
  assert.equal(videoLyricArtistHint('梦龙乐队 Believer'), undefined);
  assert.equal(videoLyricArtistHint('王力宏'), '王力宏');
});

test('Eason source credits resolve without a search hint or a confirmation', () => {
  for (const title of ['爱情转移', '富士山下', '红玫瑰']) {
    for (const artist of ['陈奕迅', '陳奕迅', 'Eason Chan']) {
      assert.deepEqual(videoSongIdentity(`${artist}-${title}`), { title, artist: '陈奕迅' });
      assert.deepEqual(videoSongIdentity(`${title}-${artist}`), { title, artist: '陈奕迅' });
    }
  }
  assert.equal(videoLyricArtistHint('陈奕迅'), '陈奕迅');
  assert.equal(videoLyricArtistHint('陳奕迅'), '陈奕迅');
  assert.equal(videoLyricArtistHint('Eason Chan'), '陈奕迅');
  assert.equal(videoLyricArtistHint('陈奕迅 爱情转移'), undefined);
  assert.equal(videoLyricArtistHint('../陈奕迅'), undefined);
});

test('a numbered Li Ronghao collection names the performer and cleans the first part title', () => {
  assert.deepEqual(videoSongIdentity('不将就', '【李荣浩50首歌曲合集】带滚动歌词（分P）'), { title: '不将就', artist: '李荣浩' });
  assert.deepEqual(videoSongIdentity('0001. 年少有为 【李荣浩歌曲合集】带滚动歌词（分P）', '【李荣浩等人歌曲合集】带滚动歌词（分P）'),
    { title: '年少有为', artist: '' });
  assert.deepEqual(videoSongIdentity('1. 模特', '【50首经典歌曲合集】'), { title: '模特', artist: '' });
  assert.equal(videoLyricArtistHint('李榮浩'), '李荣浩');
  assert.equal(videoLyricArtistHint('Rong Hao Li'), '李荣浩');
  assert.equal(videoLyricArtistHint('李荣浩 李白'), undefined);
});

test('catalog names and aliases orient both orders without truncating titles or overriding labeled credits', () => {
  const artist = { id: '1', name: '杨千嬅', aliases: ['楊千嬅', 'Miriam Yeung'], area: '', hint: '' };
  const evidence = videoSearchEvidence('Miriam Yeung', [artist], []);
  for (const raw of ['杨千嬅 - 野孩子', '野孩子 - 楊千嬅', 'Miriam Yeung - 野孩子']) {
    assert.deepEqual(videoSongIdentity(raw, undefined, evidence), { title: '野孩子', artist: '杨千嬅' });
  }
  assert.deepEqual(videoSongIdentity('Miriam Yeung - 野孩子 - 回忆', undefined, evidence), { title: '野孩子 - 回忆', artist: '杨千嬅' });
  assert.deepEqual(videoSongIdentity('《Miriam Yeung》 - 演唱：Another Artist', undefined, evidence), { title: 'Miriam Yeung', artist: 'Another Artist' });
});

test('song and conflicting artist queries only resolve exact catalog pairs', () => {
  const raw = '陌生艺人 - 星空';
  const song = { title: '星空', artist: '陌生艺人' };
  const homonym = { id: '2', name: '星空', aliases: [], area: '', hint: '' };
  const evidence = videoSearchEvidence('星空', [homonym], [song]);
  assert.equal(evidence.artist, undefined);
  assert.deepEqual(videoSongIdentity(raw, undefined, evidence), song);
  assert.deepEqual(videoSongIdentity(raw, "五月天经典歌曲合集", evidence), song);
  assert.deepEqual(videoSongIdentity('星空 - 另一首歌', undefined, evidence),
    { title: '星空 - 另一首歌', artist: '', videoTitleUncertain: true });
  assert.deepEqual(videoSongIdentity(raw), { title: raw, artist: '', videoTitleUncertain: true });
});
