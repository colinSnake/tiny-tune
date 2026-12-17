import { Converter } from 'opencc-js/t2cn';
import { parseLrc } from './lrc';
import { normalize, plainCandidate, timingFits } from './match';
import type { Artist, LyricCandidate, LyricResult, Track } from './types';
import { recordingVariant, type SongSummary } from './song-types';

// Credits supplied by video uploaders are lookup hints, not verified release metadata.
const gem = /^(?:g\.?\s*e\.?\s*m\.?\s*(?:[邓鄧]紫棋)?|[邓鄧]紫棋)$/iu;
const separator = /\s*[-–—－|｜]\s*/gu;
const variant = /\b(?:live|cover|mix|remix|edit|version|acoustic|instrumental|karaoke|demo|remaster(?:ed)?)\b|slowed|sped[ -]?up|medley|mashup|concert|unplugged|现场|現場|翻唱|伴奏|版本|纯音乐|純音樂/iu;
const jay = /^(?:周[杰傑][伦倫]|jay\s+chou|chou,\s*jay)$/iu;
const zhangJie = /^[张張]杰$/u;
const eason = /^(?:[陈陳]奕迅|eason\s+chan)$/iu;
const liRonghao = /^(?:李[荣榮]浩|rong\s*hao\s+li|li(?:,\s*|\s+)rong\s*hao)$/iu;
const namedPerformer = /^(?:周[杰傑][伦倫]|伍佰|李克勤|[邓鄧]紫棋|张杰|張杰|王力宏|[陈陳]奕迅|eason\s+chan)$/iu;
const knownPerformer = (value: string) => namedPerformer.test(value) || liRonghao.test(value);
const credit = (value: string) => jay.test(value.normalize('NFKC').trim()) ? '周杰伦'
  : gem.test(value.normalize('NFKC').trim()) ? '邓紫棋' : zhangJie.test(value.normalize('NFKC').trim()) ? '张杰'
    : eason.test(value.normalize('NFKC').trim()) ? '陈奕迅' : liRonghao.test(value.normalize('NFKC').trim()) ? '李荣浩' : value.trim();
const isGem = (value: string) => credit(value) === '邓紫棋';

/** Resolve exact performer aliases for lyric lookup and local folders, never source metadata. */
export function videoLyricArtistHint(query: string): string | undefined {
  const value = query.normalize('NFKC').trim();
  if (/[\/\\\p{Cc}]/u.test(value)) return;
  if (knownPerformer(value) || gem.test(value) || jay.test(value)) return credit(value);
  const normalized = normalize(value).replace(/[^\p{L}\p{N}]/gu, '');
  return ['梦龙乐队', '梦龙', 'imaginedragons'].includes(normalized) ? 'Imagine Dragons' : undefined;
}

/** User-confirmed names are not restricted to the automatic alias allowlist. */
export function manualVideoArtist(value: unknown): string | undefined {
  if (typeof value !== 'string') return;
  const artist = value.trim();
  const normalized = value.normalize('NFKC');
  if (!artist || artist.length > 120 || /^[. ]+$/u.test(normalized.trim()) || /[<>:"/\\|?*\p{Cc}\p{Cf}]/u.test(normalized)) return;
  return videoLyricArtistHint(artist) ?? artist;
}

export type VideoMetadataOverride = { manualArtist?: string; manualTitle?: string };

/** Keep the user's title spelling; portable filenames are derived separately. */
export function manualVideoTitle(value: unknown): string | undefined {
  if (typeof value !== 'string') return;
  const title = value.trim();
  const normalized = value.normalize('NFKC');
  if (!title || title.length > 120 || /[\/\\\p{Cc}\p{Cf}]/u.test(normalized) || !/[^. <>:"|?*\s]/u.test(normalized)) return;
  return title;
}

const collectionLabel = /^(?:(?:的|經典|经典|熱門|热门|精選|精选|國語|国语|粵語|粤语|全|歌曲|單曲|单曲|金曲|華語|华语|音樂|音乐|無損|无损|高清|超清|怀旧|懷舊|合[集輯])\s*)+$/u;
// Editorial collection titles are not a recording credit (e.g. “盘点李健”).
const editorialPrefix = /^(?:[盘盤][点點]|回[顾顧]|[细細][数數]|重[温溫])/u;
const isPerformer = (value: string) => !!value.trim() && !variant.test(value) && !collectionLabel.test(value.trim()) &&
  !editorialPrefix.test(value.trim()) && !/等人|群星|播放量|最高|[0-9]|精[选選]/u.test(value);

/** Only strip a grouped credit when it begins with an independently known performer. */
export function stripVideoCoCredits(title: string, artist: string): string {
  if (!artist) return title;
  const isGroup = (value: string) => {
    const [lead, ...others] = value.split(/\s*[/／]\s*/u);
    return credit(lead) === artist && others.length > 0 && others.every(name => /^\p{Script=Han}{2,8}$/u.test(name) && !variant.test(name));
  };
  const cuts = [...title.matchAll(separator)];
  if (!cuts.length) return title;
  const first = cuts[0], last = cuts.at(-1)!;
  const before = title.slice(0, last.index).trim(), after = title.slice(first.index + first[0].length).trim();
  if (before && isGroup(title.slice(last.index + last[0].length).trim())) return before;
  if (after && isGroup(title.slice(0, first.index).trim())) return after;
  return title;
}

type Identity = { title: string; artist: string };
type SearchTrack = Pick<SongSummary, 'title' | 'artist' | 'aliases'>;
export type VideoSearchEvidence = { artist?: { name: string; aliases: string[] }; tracks: SearchTrack[] };

const sameArtist = (left: string, right: string) => normalize(credit(left)) === normalize(credit(right));
const unwrapTitle = (value: string) => value.replace(/^《([^《》]+)》$/u, '$1').trim();

export function videoSearchEvidence(query: string, artists: readonly Artist[], tracks: readonly SearchTrack[]): VideoSearchEvidence {
  const term = normalize(query);
  const exactArtists = artists.filter(artist => [artist.name, ...artist.aliases].some(name => normalize(name) === term));
  const exactSong = tracks.some(track => [track.title, ...(track.aliases?.titles ?? [])].some(title => normalize(title) === term));
  const exactCredits = tracks.filter(track => [track.artist, ...(track.aliases?.artists ?? [])].some(name => normalize(name) === term));
  const catalogArtist = exactArtists.length === 1 ? exactArtists[0] : undefined;
  const names = catalogArtist ? [catalogArtist.name, ...catalogArtist.aliases] : [query];
  const conflict = exactCredits.some(track => !names.some(name => sameArtist(track.artist, name)) &&
    !track.aliases?.artists?.some(alias => names.some(name => sameArtist(alias, name))));
  const name = catalogArtist?.name ?? exactCredits[0]?.artist;
  const artist = !exactSong && exactArtists.length <= 1 && !conflict && name
    ? { name, aliases: [...names, ...exactCredits.flatMap(track => [track.artist, ...(track.aliases?.artists ?? [])])] } : undefined;
  return { artist, tracks: tracks.filter(track => track.title.trim() && track.artist.trim()) };
}

export function videoSongIdentity(raw: string, collection?: string, evidence?: VideoSearchEvidence): Identity & { videoTitleUncertain?: boolean } {
  const title = (collection ? raw.replace(/^\s*\d{1,4}\s*[.．、)）]\s*(?=\S)/u, '')
    .replace(/\s+【[^】]{1,30}歌曲合[集輯]】(?:带滚动歌词|帶滾動歌詞)[（(]分\s*p[）)]$/iu, '') : raw).trim();
  const namedCollection = collection?.match(/(?:^|[【\[])\s*([\p{Script=Han}A-Za-z·. ]{2,24}?)\s*(?:\d{1,4}\s*首\s*)?(?:歌曲)?合[集輯]\s*[】\]]/u)?.[1];
  const parent = namedCollection ?? collection?.match(/(?:^|[】\]])\s*([^【】\[\]《》|｜:：]{1,30}?)\s*(?:的)?(?:经典|經典|热门|熱門|全)?(?:歌曲|金曲|单曲|單曲)\s*(?:\d+\s*首|精[选選]|合[集輯]|大全|全集)/u)?.[1];
  const bracketNames = [...(collection ?? '').matchAll(/【([^】]+)】/gu)].map(match => match[1].trim());
  const bracketCredits = bracketNames.filter(value => /^\p{Script=Han}{2,8}$/u.test(value) && isPerformer(value));
  const knownBrackets = bracketCredits.filter(knownPerformer);
  const bareCredit = collection?.replace(/^(?:【[^】]+】) */, '').match(/^(周[杰傑][伦倫]|伍佰|李克勤|[邓鄧]紫棋) *(?:无损|無損|动态歌词|動態歌詞|歌曲|音乐|音樂)/u)?.[1];
  const performer = [parent, knownBrackets.length === 1 ? knownBrackets[0] : bareCredit].find(value => value && isPerformer(value));
  const collectionArtist = performer ? credit(performer) : '';
  const part = title.replace(/\s*[-–—－]+\s*$/u, '');
  const cuts = [...part.matchAll(separator)];
  const pairs: Identity[] = [];
  if (cuts.length) {
    const first = cuts[0], last = cuts.at(-1)!;
    const lead = part.slice(0, first.index).trim();
    const tail = part.slice(last.index + last[0].length).trim();
    pairs.push(
      { title: part.slice(first.index + first[0].length).trim(), artist: collection ? lead.replace(/^\d{1,4}\s+/u, '') : lead },
      { title: part.slice(0, last.index).trim(), artist: tail },
    );
  }
  const quotedBefore = /^([^《》]+?)\s*《([^《》]+)》$/u.exec(part);
  const quotedAfter = /^《([^《》]+)》\s*(\S.*)$/u.exec(part);
  if (!cuts.length && quotedBefore) pairs.push({ title: quotedBefore[2], artist: quotedBefore[1].trim() });
  if (!cuts.length && quotedAfter) pairs.push({ title: quotedAfter[1], artist: quotedAfter[2] });
  const validPairs = pairs.filter(pair => pair.title && pair.artist);
  const labeled = validPairs.flatMap(pair => {
    const artist = /^(?:演唱|歌手|主唱)\s*[:：]\s*(.+)$/u.exec(pair.artist)?.[1];
    return artist && manualVideoArtist(artist) ? [{ title: unwrapTitle(pair.title), artist: credit(artist) }] : [];
  });
  const direct = validPairs.filter(pair => videoLyricArtistHint(pair.artist) &&
    isPerformer(pair.artist)).map(pair => ({ ...pair, title: unwrapTitle(pair.title) }));
  const corroborated = validPairs.filter(pair =>
    [collectionArtist, ...bracketCredits].some(name => name && sameArtist(pair.artist, name)));
  for (const matches of [labeled, corroborated]) {
    if (matches.length === 1) return { title: matches[0].title, artist: credit(matches[0].artist) };
    if (matches.length > 1) break;
  }
  const post = /《[^《》]+》|(?:演唱|歌手|主唱)\s*[:：]/u.test(title) ? videoPostLyricIdentity(title, collectionArtist) : undefined;
  if (post) return post;
  const withoutCoCredits = stripVideoCoCredits(title, collectionArtist);
  if (withoutCoCredits !== title) return { title: withoutCoCredits, artist: collectionArtist };

  // Independent exact song/artist matches can orient either edge of a post title.
  const matched = new Map<string, Identity>();
  const searchArtist = evidence?.artist;
  const candidates = validPairs.length ? validPairs : [{ title, artist: collectionArtist }];
  for (const track of evidence?.tracks ?? []) {
    const titles = [track.title, ...(track.aliases?.titles ?? [])].map(normalize);
    const artists = [track.artist, ...(track.aliases?.artists ?? [])];
    const matchesSearchArtist = searchArtist?.aliases.some(alias => artists.some(name => sameArtist(name, alias)));
    for (const pair of candidates) {
      const candidateTitle = unwrapTitle(pair.title);
      if (!titles.includes(normalize(candidateTitle))) continue;
      if (pair.artist ? !artists.some(name => sameArtist(pair.artist, name)) : !matchesSearchArtist) continue;
      const artist = matchesSearchArtist && searchArtist ? searchArtist.name : credit(track.artist);
      matched.set(JSON.stringify([normalize(candidateTitle), normalize(artist)]), { title: candidateTitle, artist });
    }
  }
  if (matched.size === 1) return matched.values().next().value!;
  if (matched.size === 0 && searchArtist && !collectionArtist) {
    const matches = validPairs.filter(pair => searchArtist.aliases.some(name => sameArtist(pair.artist, name)));
    if (matches.length === 1) return { title: unwrapTitle(matches[0].title), artist: searchArtist.name };
  }
  if (matched.size === 0 && direct.length === 1) return { ...direct[0], artist: credit(direct[0].artist) };
  if (!validPairs.length && !cuts.length) return { title: unwrapTitle(title), artist: collectionArtist };
  if (collectionArtist && validPairs.some(pair => decoration(pair.artist) || /^(?:无损|無損|高清|超清)(?:[/／](?:无损|無損|高清|超清))*$/u.test(pair.artist))) {
    return { title, artist: collectionArtist };
  }
  return { title, artist: '', videoTitleUncertain: true };
}

const qualityTag = /^(?:(?:[248]k|1080p|60(?:fps|帧)|hi[- ]?res|无损|無損|高清|超清|mv)[\s/+·]*)+$/iu;
const decoration = (value: string) => qualityTag.test(value.replace(/^(?:【(.+)】|\[(.+)\])$/u, '$1$2')) || /^(?:百万级)?录音棚试听$/u.test(value);

/** Read a lookup hint without renaming the source recording. Unlabeled credits are limited to known names. */
export function videoPostLyricIdentity(raw: string, existingArtist = ''): Pick<Track, 'title' | 'artist'> | undefined {
  let [main, ...suffix] = raw.trim().split(/\s*[|｜丨]\s*/u);
  if (!suffix.every(decoration) || variant.test(main)) return;
  for (let prefix = /^(?:【([^】]+)】|\[([^\]]+)\])\s*/u.exec(main); prefix && decoration(prefix[1] ?? prefix[2]);
    prefix = /^(?:【([^】]+)】|\[([^\]]+)\])\s*/u.exec(main)) main = main.slice(prefix[0].length);
  const after = /^《([^《》]+)》\s*[-–—－]*\s*(.+)$/u.exec(main);
  const before = /^([^《》]+?)\s*《([^《》]+)》$/u.exec(main);
  const separated = /^([^《》]+?)\s*[-–—－]+\s*([^《》]+)$/u.exec(main);
  const pair = after ? [after[1], after[2]] : before ? [before[2], before[1]] : separated?.slice(1);
  if (!pair) return;
  const [title, performer] = pair.map(value => value.trim());
  const labeled = /^(?:演唱|歌手|主唱)\s*[:：]\s*(.+)$/u.exec(performer)?.[1];
  const artist = credit(labeled ?? performer);
  if (existingArtist && normalize(credit(existingArtist)) !== normalize(artist)) return;
  if (title && (artist === '周杰伦' || isGem(artist) || labeled && manualVideoArtist(artist))) return { title, artist };
}

// Script variants only qualify for review. Automatic matches still use the exact metadata.
let simplified: ReturnType<typeof Converter> | undefined;
export function lyricNameKey(value: string) {
  const name = normalize(value);
  return /\p{Script=Han}/u.test(name) && !/[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u.test(name)
    ? (simplified ??= Converter({ from: 't', to: 'cn' }))(name) : name;
}

function sameTitle(title: string, candidate: string) {
  if (lyricNameKey(title) === lyricNameKey(candidate)) return true;
  // A translated suffix is common in LRCLIB (e.g. “句号 - Full Stop”).
  // Do not treat a live/remix/version label as a translation.
  const bilingual = /^([\p{Script=Han}\d]+)\s+[-–—－]\s+([a-z][a-z\s'’!?,.]{0,60})$/iu.exec(candidate);
  return !!bilingual && !variant.test(bilingual[2]) && lyricNameKey(title) === lyricNameKey(bilingual[1]);
}

export function videoLyricQuery(track: Pick<Track, 'title' | 'artist'>) {
  return `${track.title} ${isGem(track.artist) ? 'G.E.M.' : credit(track.artist)}`;
}

export function matchesLyricIdentity(track: Track, candidate: LyricCandidate) {
  if (!track.artist.trim() || !sameTitle(track.title, candidate.title) ||
      lyricNameKey(credit(candidate.artist)) !== lyricNameKey(credit(track.artist))) return false;
  const edition = recordingVariant(candidate.album);
  return !edition || recordingVariant(track.title) === edition || track.albums.some(album => recordingVariant(album) === edition);
}

export function matchVideoLyrics(track: Track, candidates: LyricCandidate[]): LyricResult {
  const matching = new Map<string, LyricCandidate>();
  const distance = (candidate: LyricCandidate) => track.duration !== null && candidate.duration !== null
    ? Math.abs(track.duration - candidate.duration) : Infinity;
  for (const candidate of candidates.filter(c => !c.instrumental && matchesLyricIdentity(track, c)).sort((a, b) => distance(a) - distance(b))) {
    const plain = plainCandidate(candidate);
    const words = parseLrc(plain.plain).plain;
    if (words && !matching.has(words)) matching.set(words, plain);
  }
  const [first, ...rest] = matching.values();
  if (!first) return { status: 'missing' };
  // A close duration can sort the choices, not determine which conflicting words were sung.
  if (!rest.length) return { status: 'plain', candidate: first };
  return { status: 'review', candidates: [first, ...rest].slice(0, 12) };
}

export function timedCandidates(track: Track, candidates: LyricCandidate[]) {
  const timed = candidates.filter(c => c.id > 0 && matchesLyricIdentity(track, c) && timingFits(track, c))
    .sort((a, b) => Math.abs(track.duration! - a.duration!) - Math.abs(track.duration! - b.duration!));
  const timelines = new Map<string, LyricCandidate>();
  for (const c of timed) {
    const key = JSON.stringify(parseLrc(c.synced).cues);
    if (!timelines.has(key)) timelines.set(key, c);
  }
  return [...timelines.values()].slice(0, 12);
}
