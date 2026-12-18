/**
 * @id netease
 * @name 网易云音乐
 * @version 2026.12.18.6
 * @description 网易云音乐在线源 · 纯 JavaScript 插件（统一协议 v1），Windows / Android 共用同一份脚本
 * @author ciaotanjiajun
 * @capabilities search,track,stream,lyric,playlist,recommend,podcast,auth,comment,artist,album,chart,user
 * @updateUrl https://github.com/ciaotanjiajun/music/releases/latest/download/netease.js
 */

// ---------------------------------------------------------------------------
// 基础工具：UTF-8 / Base64 / MD5 / AES-CBC / RSA（纯 JS，无任何宿主扩展依赖）
// ---------------------------------------------------------------------------

function utf8Bytes(str) {
  const out = [];
  for (let i = 0; i < str.length; i++) {
    let c = str.charCodeAt(i);
    if (c < 0x80) out.push(c);
    else if (c < 0x800) {
      out.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
    } else if (c >= 0xd800 && c <= 0xdbff && i + 1 < str.length) {
      const c2 = str.charCodeAt(++i);
      const cp = 0x10000 + ((c - 0xd800) << 10) + (c2 - 0xdc00);
      out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
        0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
    } else {
      out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
    }
  }
  return out;
}

const B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function b64encode(bytes) {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const b0 = bytes[i], b1 = bytes[i + 1], b2 = bytes[i + 2];
    out += B64_CHARS[b0 >> 2];
    out += B64_CHARS[((b0 & 3) << 4) | ((b1 || 0) >> 4)];
    out += i + 1 < bytes.length ? B64_CHARS[((b1 & 15) << 2) | ((b2 || 0) >> 6)] : '=';
    out += i + 2 < bytes.length ? B64_CHARS[b2 & 63] : '=';
  }
  return out;
}

function md5hex(str) {
  const msg = utf8Bytes(str);
  const len = msg.length;
  const total = (((len + 8) >> 6) + 1) << 6;
  const buf = new Array(total).fill(0);
  for (let i = 0; i < len; i++) buf[i] = msg[i];
  buf[len] = 0x80;
  const bitLen = len * 8;
  buf[total - 8] = bitLen & 0xff;
  buf[total - 7] = (bitLen >>> 8) & 0xff;
  buf[total - 6] = (bitLen >>> 16) & 0xff;
  buf[total - 5] = (bitLen >>> 24) & 0xff;

  const S = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ];
  const K = [];
  for (let i = 0; i < 64; i++) {
    K[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 0x100000000) >>> 0;
  }
  const add = (a, b) => (a + b) >>> 0;
  const rol = (x, c) => ((x << c) | (x >>> (32 - c))) >>> 0;
  let a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  for (let off = 0; off < total; off += 64) {
    const M = [];
    for (let j = 0; j < 16; j++) {
      M[j] = (buf[off + j * 4] | (buf[off + j * 4 + 1] << 8) |
        (buf[off + j * 4 + 2] << 16) | (buf[off + j * 4 + 3] << 24)) >>> 0;
    }
    let A = a0, B = b0, C = c0, D = d0;
    for (let i = 0; i < 64; i++) {
      let F, g;
      if (i < 16) { F = (B & C) | (~B & D); g = i; }
      else if (i < 32) { F = (D & B) | (~D & C); g = (5 * i + 1) % 16; }
      else if (i < 48) { F = B ^ C ^ D; g = (3 * i + 5) % 16; }
      else { F = C ^ (B | ~D); g = (7 * i) % 16; }
      F = add(add(add(F, A), K[i]), M[g]);
      A = D; D = C; C = B; B = add(B, rol(F, S[i]));
    }
    a0 = add(a0, A); b0 = add(b0, B); c0 = add(c0, C); d0 = add(d0, D);
  }
  const hx = (n) => {
    let s = '';
    for (let i = 0; i < 4; i++) {
      s += ((n >>> (i * 8)) & 0xff).toString(16).padStart(2, '0');
    }
    return s;
  };
  return hx(a0) + hx(b0) + hx(c0) + hx(d0);
}

// ---- AES-128-CBC-PKCS7 ----
function gfMul(a, b) {
  let p = 0;
  for (let i = 0; i < 8; i++) {
    if (b & 1) p ^= a;
    const hi = a & 0x80;
    a = (a << 1) & 0xff;
    if (hi) a ^= 0x1b;
    b >>= 1;
  }
  return p;
}
function gfPow(a, e) {
  let r = 1;
  while (e > 0) {
    if (e & 1) r = gfMul(r, a);
    a = gfMul(a, a);
    e >>= 1;
  }
  return r;
}
function rotl8(x, s) { return ((x << s) | (x >> (8 - s))) & 0xff; }
const AES_SBOX = (() => {
  const s = new Array(256);
  for (let i = 0; i < 256; i++) {
    const inv = i === 0 ? 0 : gfPow(i, 254);
    s[i] = inv ^ rotl8(inv, 1) ^ rotl8(inv, 2) ^ rotl8(inv, 3) ^ rotl8(inv, 4) ^ 0x63;
  }
  return s;
})();

function aesExpandKey(key) {
  const w = [];
  for (let i = 0; i < 4; i++) w.push([key[i * 4], key[i * 4 + 1], key[i * 4 + 2], key[i * 4 + 3]]);
  const RCON = [0x01];
  for (let i = 1; i < 10; i++) RCON[i] = gfMul(RCON[i - 1], 2);
  for (let i = 4; i < 44; i++) {
    let temp = w[i - 1].slice();
    if (i % 4 === 0) {
      temp = [AES_SBOX[temp[1]] ^ RCON[i / 4 - 1], AES_SBOX[temp[2]], AES_SBOX[temp[3]], AES_SBOX[temp[0]]];
    }
    const prev = w[i - 4];
    w.push([prev[0] ^ temp[0], prev[1] ^ temp[1], prev[2] ^ temp[2], prev[3] ^ temp[3]]);
  }
  return w;
}
function aesEncryptBlock(block, w) {
  const s = block.slice();
  const addKey = (round) => {
    for (let c = 0; c < 4; c++) {
      for (let r = 0; r < 4; r++) s[r + 4 * c] ^= w[round * 4 + c][r];
    }
  };
  const subShift = () => {
    const t = s.slice();
    for (let r = 0; r < 4; r++) {
      for (let c = 0; c < 4; c++) {
        s[r + 4 * c] = AES_SBOX[t[r + 4 * ((c + r) % 4)]];
      }
    }
  };
  const mixColumns = () => {
    for (let c = 0; c < 4; c++) {
      const i = 4 * c;
      const a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
      s[i] = gfMul(a0, 2) ^ gfMul(a1, 3) ^ a2 ^ a3;
      s[i + 1] = a0 ^ gfMul(a1, 2) ^ gfMul(a2, 3) ^ a3;
      s[i + 2] = a0 ^ a1 ^ gfMul(a2, 2) ^ gfMul(a3, 3);
      s[i + 3] = gfMul(a0, 3) ^ a1 ^ a2 ^ gfMul(a3, 2);
    }
  };
  addKey(0);
  for (let round = 1; round <= 10; round++) {
    subShift();
    if (round !== 10) mixColumns();
    addKey(round);
  }
  return s;
}
function aesCbcEncrypt(plainStr, keyStr, ivStr) {
  const data = utf8Bytes(plainStr);
  const pad = 16 - (data.length % 16 || 16);
  const padded = data.slice();
  for (let i = 0; i < pad; i++) padded.push(pad);
  // PKCS7：整块时补一整块 16 字节
  if (data.length % 16 === 0) {
    for (let i = 0; i < 16; i++) padded.push(16);
  }
  const key = utf8Bytes(keyStr);
  const iv = utf8Bytes(ivStr);
  const w = aesExpandKey(key);
  let prev = iv.slice();
  const out = [];
  for (let off = 0; off < padded.length; off += 16) {
    const block = [];
    for (let i = 0; i < 16; i++) block[i] = padded[off + i] ^ prev[i];
    prev = aesEncryptBlock(block, w);
    for (let i = 0; i < 16; i++) out.push(prev[i]);
  }
  return b64encode(out);
}

// ---- 网易云 weapi 加密 ----
const W_NONCE = '0CoJUm6Qyw8W8jud';
const W_IV = '0102030405060708';
const W_PUBLIC_KEY = '010001';
const W_MODULUS = '00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725'
  + '152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312e'
  + 'cbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8'
  + '13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';
const W_CHARS = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
function randomKey16() {
  let s = '';
  for (let i = 0; i < 16; i++) s += W_CHARS[Math.floor(Math.random() * W_CHARS.length)];
  return s;
}
function rsaEncrypt(secret) {
  const bytes = utf8Bytes(secret).reverse();
  let hex = '';
  for (const b of bytes) hex += b.toString(16).padStart(2, '0');
  const m = BigInt('0x' + hex);
  const e = BigInt('0x' + W_PUBLIC_KEY);
  const n = BigInt('0x' + W_MODULUS);
  let result = 1n;
  let base = m % n;
  let exp = e;
  while (exp > 0n) {
    if (exp & 1n) result = (result * base) % n;
    base = (base * base) % n;
    exp >>= 1n;
  }
  return result.toString(16).padStart(256, '0');
}
function weapiEncrypt(payload) {
  const text = JSON.stringify(payload || {});
  const secret = randomKey16();
  const params = aesCbcEncrypt(aesCbcEncrypt(text, W_NONCE, W_IV), secret, W_IV);
  const encSecKey = rsaEncrypt(secret);
  return { params, encSecKey };
}

// ---------------------------------------------------------------------------
// 宿主接口：musicHost.request / state / saveState / log
// ---------------------------------------------------------------------------

class NcmError extends Error {
  constructor(code, message, payload) {
    super(message);
    this.name = 'NcmError';
    this.code = code;
    this.payload = payload;
  }
}

function hostLog(msg) {
  try { musicHost.log('[ncm] ' + msg); } catch (_) {}
}

async function httpRequest(opts) {
  try {
    return await musicHost.request(opts);
  } catch (e) {
    throw new Error('网络请求失败：' + (e && e.message ? e.message : e));
  }
}

// ---------------------------------------------------------------------------
// DTO：把网易云字段翻译成协议 v1 领域模型
// ---------------------------------------------------------------------------

function asMap(v) { return v && typeof v === 'object' && !Array.isArray(v) ? v : {}; }
function asList(v) { return Array.isArray(v) ? v : []; }
function toInt(v, d) {
  if (typeof v === 'number' && isFinite(v)) return Math.trunc(v);
  if (typeof v === 'string' && v !== '' && isFinite(Number(v))) return Math.trunc(Number(v));
  return d === undefined ? 0 : d;
}
function toStr(v, d) {
  if (v === null || v === undefined) return d === undefined ? '' : d;
  const s = String(v).trim();
  return s === '' ? (d === undefined ? '' : d) : s;
}

function dtoTrack(raw, fallbackCover) {
  const m = asMap(raw);
  fallbackCover = fallbackCover || '';
  const arRaw = m.ar !== undefined ? m.ar : m.artists;
  const artists = [];
  if (Array.isArray(arRaw)) {
    for (const a of arRaw) {
      if (a && typeof a === 'object') {
        const name = toStr(a.name);
        if (name) artists.push({ id: toInt(a.id), name });
      } else {
        const name = toStr(a);
        if (name) artists.push({ id: 0, name });
      }
    }
  }
  const al = asMap(m.al !== undefined ? m.al : m.album);
  const cover = toStr(al.picUrl, toStr(m.coverUrl, toStr(m.picUrl, fallbackCover)));
  return {
    id: toInt(m.id),
    name: toStr(m.name),
    artists,
    albumId: toInt(al.id, toInt(m.albumId)),
    albumName: toStr(al.name, toStr(m.album)),
    coverUrl: cover,
    durationMs: toInt(m.dt, toInt(m.duration, toInt(m.durationMs))),
  };
}
function dtoTracks(raw, fallbackCover) {
  const out = [];
  for (const e of asList(raw)) {
    if (e && typeof e === 'object') out.push(dtoTrack(e, fallbackCover));
  }
  return out;
}
function dtoPlaylist(raw) {
  const m = asMap(raw);
  const creator = asMap(m.creator);
  return {
    id: toInt(m.id),
    name: toStr(m.name),
    coverUrl: toStr(m.coverUrl, toStr(m.coverImgUrl, toStr(m.picUrl))),
    trackCount: toInt(m.trackCount),
    creatorName: toStr(m.creatorName, toStr(creator.nickname)),
    subscribed: m.subscribed === true,
  };
}
function dtoPlaylists(raw) {
  const out = [];
  for (const e of asList(raw)) {
    if (e && typeof e === 'object') out.push(dtoPlaylist(e));
  }
  return out;
}
function dtoArtist(raw) {
  const m = asMap(raw);
  return {
    id: toInt(m.id),
    name: toStr(m.name),
    avatarUrl: toStr(m.avatarUrl, toStr(m.img1v1Url, toStr(m.picUrl, toStr(m.coverUrl)))),
    briefDesc: toStr(m.briefDesc, toStr(m.description)),
    albumCount: toInt(m.albumCount, toInt(m.albumSize)),
    mvCount: toInt(m.mvCount, toInt(m.mvSize)),
  };
}
function dtoAlbum(raw) {
  const m = asMap(raw);
  const artistMap = asMap(m.artist);
  let artistName = toStr(m.artistName, toStr(artistMap.name));
  if (!artistName && Array.isArray(m.artists) && m.artists.length) {
    artistName = toStr(asMap(m.artists[0]).name);
  }
  return {
    id: toInt(m.id),
    name: toStr(m.name),
    coverUrl: toStr(m.coverUrl, toStr(m.picUrl, toStr(m.coverImgUrl))),
    artistName,
    publishTimeMs: toInt(m.publishTimeMs, toInt(m.publishTime)),
  };
}
function dtoUserInfo(raw, recentSongs) {
  const m = asMap(raw);
  const profile = m.profile && typeof m.profile === 'object' ? asMap(m.profile) : m;
  const recentRaw = recentSongs !== undefined ? recentSongs
    : (m.recentSongs !== undefined ? m.recentSongs : m.listenedSongs);
  return {
    userId: toInt(profile.userId),
    nickname: toStr(profile.nickname),
    avatarUrl: toStr(profile.avatarUrl),
    signature: toStr(profile.signature),
    follows: toInt(profile.follows),
    followeds: toInt(profile.followeds),
    eventCount: toInt(profile.eventCount),
    listenSongs: toInt(profile.listenSongs),
    birthdayMs: toInt(profile.birthdayMs, toInt(profile.birthday)),
    province: toInt(profile.province),
    city: toInt(profile.city),
    recentSongs: Array.isArray(recentRaw) ? dtoTracks(recentRaw) : [],
  };
}
function dtoUserLevel(raw) {
  const root = asMap(raw);
  const d = root.data && typeof root.data === 'object' ? asMap(root.data) : root;
  const progress = typeof d.progress === 'number' ? d.progress : 0;
  return {
    level: toInt(d.level),
    progress,
    listenSongs: toInt(d.listenSongs, toInt(d.nowPlayCount)),
    nextPlayCount: toInt(d.nextPlayCount),
  };
}
function dtoComment(raw) {
  const m = asMap(raw);
  const user = asMap(m.user);
  return {
    userId: toInt(user.userId),
    nickname: toStr(user.nickname, '匿名用户'),
    avatarUrl: toStr(user.avatarUrl),
    content: toStr(m.content),
    ipLocation: toStr(m.ipLocation),
    likedCount: toInt(m.likedCount),
    timeMs: toInt(m.timeMs, toInt(m.time)),
  };
}
function dtoAccount(profile) {
  if (!profile || !profile.userId) {
    return { loggedIn: false, userId: 0, nickname: '', avatarUrl: '', vip: false };
  }
  return {
    loggedIn: true,
    userId: toInt(profile.userId),
    nickname: toStr(profile.nickname),
    avatarUrl: toStr(profile.avatarUrl),
    vip: toInt(profile.vipType) > 0,
  };
}
function dtoPodcastEpisodeFromRecommend(item) {
  const m = asMap(item);
  const program = asMap(m.program);
  const radio = asMap(program.radio !== undefined ? program.radio : m.radio);
  const mainSong = asMap(program.mainSong);
  const showId = toInt(radio.id, 0);
  const showName = toStr(radio.name);
  const cover = toStr(program.coverUrl,
    toStr(m.picUrl, toStr(mainSong.picUrl, toStr(mainSong.coverUrl))));
  const id = toInt(mainSong.id,
    toInt(program.mainSongId, toInt(program.id)));
  return {
    showId,
    showName,
    song: {
      id,
      name: toStr(program.name, toStr(m.name)),
      artists: [{ id: showId, name: showName || '播客' }],
      albumId: showId,
      albumName: showName,
      coverUrl: cover,
      durationMs: toInt(program.duration, toInt(m.duration)),
    },
  };
}
function dtoPodcastEpisode(item, showId, showName) {
  const p = asMap(item);
  const mainSong = asMap(p.mainSong);
  const cover = toStr(p.coverUrl, toStr(mainSong.picUrl, toStr(mainSong.coverUrl)));
  const id = toInt(mainSong.id, toInt(p.mainSongId, toInt(p.id)));
  return {
    showId,
    showName,
    song: {
      id,
      name: toStr(p.name),
      artists: [{ id: showId, name: showName || '播客' }],
      albumId: showId,
      albumName: showName,
      coverUrl: cover,
      durationMs: toInt(p.duration),
    },
  };
}
function dtoPodcastShow(raw) {
  const m = asMap(raw);
  return {
    id: toInt(m.id),
    name: toStr(m.name),
    coverUrl: toStr(m.coverUrl, toStr(m.picUrl, toStr(m.coverImgUrl))),
    description: toStr(m.description, toStr(m.desc, toStr(m.rcmdText))),
  };
}

// ---------------------------------------------------------------------------
// 网易云客户端（cookie / weapi / 登录 / 内容）
// ---------------------------------------------------------------------------

const NCM_HOST = 'https://music.163.com';
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
  + '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';
const COOKIE_KEY = 'ncm_cookies';
const COOKIE_ATTRS = new Set([
  'max-age', 'expires', 'path', 'domain', 'secure', 'httponly',
  'samesite', 'priority', 'version',
]);

let cookies = {};

function loadCookies() {
  cookies = {};
  const state = musicHost.state && typeof musicHost.state === 'object' ? musicHost.state : {};
  let raw = state[COOKIE_KEY];
  if (typeof raw === 'string' && raw) {
    try { raw = JSON.parse(raw); } catch (_) { raw = null; }
  }
  if (raw && typeof raw === 'object') {
    for (const k of Object.keys(raw)) {
      if (raw[k] !== undefined && raw[k] !== null && String(raw[k]) !== '') {
        cookies[k] = String(raw[k]);
      }
    }
  }
}
function saveCookies() {
  const state = musicHost.state && typeof musicHost.state === 'object'
    ? Object.assign({}, musicHost.state) : {};
  state[COOKIE_KEY] = JSON.stringify(cookies);
  musicHost.state = state;
  musicHost.saveState(state);
}
function clearCookies() {
  cookies = {};
  const state = musicHost.state && typeof musicHost.state === 'object'
    ? Object.assign({}, musicHost.state) : {};
  delete state[COOKIE_KEY];
  musicHost.state = state;
  musicHost.saveState(state);
}
function csrfToken() { return cookies['__csrf'] || ''; }
function hasLoginCookie() { return Object.prototype.hasOwnProperty.call(cookies, 'MUSIC_U'); }
function cookieHeader() {
  return Object.keys(cookies).map((k) => k + '=' + cookies[k]).join('; ');
}
function mergeCookieString(raw) {
  if (!raw || typeof raw !== 'string') return;
  for (const part of raw.split(';')) {
    const eq = part.indexOf('=');
    if (eq <= 0) continue;
    const name = part.slice(0, eq).trim();
    const value = part.slice(eq + 1).trim();
    if (!name || !value || value === 'deleted') continue;
    if (COOKIE_ATTRS.has(name.toLowerCase())) continue;
    cookies[name] = value;
  }
  saveCookies();
}
function captureCookies(setCookie) {
  if (!setCookie) return;
  const parts = String(setCookie).split(/,(?=\s*[A-Za-z_][A-Za-z0-9_]*=)/);
  let changed = false;
  for (const part of parts) {
    const first = part.trim().split(';')[0].trim();
    const eq = first.indexOf('=');
    if (eq <= 0) continue;
    const name = first.slice(0, eq);
    const value = first.slice(eq + 1);
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name) || !value || value === 'deleted') continue;
    if (cookies[name] !== value) {
      cookies[name] = value;
      changed = true;
    }
  }
  if (changed) saveCookies();
}
function loginWithCookie(raw) {
  const text = (raw || '').trim();
  if (!text) return;
  if (text.indexOf('=') < 0) {
    cookies['MUSIC_U'] = text;
    saveCookies();
  } else {
    mergeCookieString(text);
  }
}

async function weapi(path, payload) {
  const body = weapiEncrypt(payload || {});
  const url = NCM_HOST + '/weapi/' + path + '?csrf_token=' + encodeURIComponent(csrfToken());
  const resp = await httpRequest({
    url,
    method: 'POST',
    headers: {
      'User-Agent': UA,
      'Referer': NCM_HOST + '/',
      'Origin': NCM_HOST,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookieHeader(),
    },
    body: 'params=' + encodeURIComponent(body.params)
      + '&encSecKey=' + encodeURIComponent(body.encSecKey),
  });
  const respHeaders = asMap(resp.headers);
  captureCookies(respHeaders['set-cookie']);
  let json;
  try {
    json = JSON.parse(resp.body);
  } catch (e) {
    throw new NcmError(-1, '响应不是合法 JSON（HTTP ' + toInt(resp.status) + '）');
  }
  const code = toInt(json.code, -1);
  if (json.cookie && typeof json.cookie === 'string' && json.cookie) {
    mergeCookieString(json.cookie);
  }
  hostLog(path + ' code=' + code + ' msg=' + (json.msg || json.message || '-'));
  const allowed = [200, 800, 801, 802, 803];
  if (allowed.indexOf(code) < 0) {
    throw new NcmError(code,
      String(json.msg || json.message || ('接口请求失败(code=' + code + ')')), json);
  }
  return json;
}

const ncm = {
  async qrKey() {
    const json = await weapi('login/qrcode/unikey', { type: '3', noCheckToken: 'true' });
    const key = toStr(json.unikey);
    if (!key) throw new NcmError(-1, '获取二维码失败');
    return key;
  },
  qrUrl(key) { return NCM_HOST + '/login?codekey=' + key; },
  qrCheck(key) {
    return weapi('login/qrcode/client/login', { key, type: '3', noCheckToken: 'true' });
  },
  phoneLogin(phone, password) {
    const pwd = md5hex(password || '');
    return weapi('login/cellphone', {
      phone, password: pwd, rememberLogin: 'true', countrycode: '86',
    });
  },
  smsCaptchaSent(phone) {
    return weapi('sms/captcha/sent', { ctcode: '86', cellphone: phone });
  },
  phoneLoginCaptcha(phone, captcha) {
    return weapi('login/cellphone', {
      phone, captcha, rememberLogin: 'true', countrycode: '86',
    });
  },
  async account() {
    const json = await weapi('nuser/account/get');
    return json.profile && typeof json.profile === 'object' ? json.profile : null;
  },
  async logout() {
    try { await weapi('logout'); } catch (_) {}
    clearCookies();
  },
  async userPlaylists(uid, limit, offset) {
    const json = await weapi('user/playlist', {
      uid: String(uid), limit: String(limit), offset: String(offset), includeVideo: 'true',
    });
    return asList(json.playlist);
  },
  async playlistDetail(id) {
    const json = await weapi('v6/playlist/detail', { id: String(id), n: '100000', s: '8' });
    if (!json.playlist || typeof json.playlist !== 'object') {
      throw new NcmError(-1, '获取歌单详情失败');
    }
    return json.playlist;
  },
  async dailySongs() {
    const json = await weapi('v3/discovery/recommend/songs');
    const data = asMap(json.data);
    if (Array.isArray(data.dailySongs)) return data.dailySongs;
    return asList(json.recommend);
  },
  async personalFm() {
    const json = await weapi('v1/radio/get');
    return asList(json.data);
  },
  async recommendPlaylists() {
    const json = await weapi('v1/discovery/recommend/resource');
    return asList(json.recommend);
  },
  async hotPlaylists(limit, offset) {
    const json = await weapi('playlist/list', {
      cat: '全部', order: 'hot', limit: String(limit), offset: String(offset), total: 'true',
    });
    return asList(json.playlists);
  },
  async songUrls(ids, br) {
    const json = await weapi('song/enhance/player/url', {
      ids: JSON.stringify(ids), br: String(br),
    });
    const result = {};
    for (const item of asList(json.data)) {
      if (!item || typeof item !== 'object') continue;
      const id = toInt(item.id, -1);
      const url = item.url;
      if (id >= 0 && typeof url === 'string' && url) result[String(id)] = url;
    }
    return result;
  },
  async songComments(id, limit, offset) {
    return weapi('v1/resource/comments/R_SO_4_' + id, {
      rid: String(id), type: '0', limit: String(limit), offset: String(offset), beforeTime: '0',
    });
  },
  async lyric(id) {
    const json = await weapi('song/lyric', {
      id: String(id), lv: '-1', kv: '-1', tv: '-1',
    });
    const pick = (key) => {
      const node = json[key];
      return node && typeof node === 'object' ? String(node.lyric || '') : '';
    };
    return { lrc: pick('lrc'), tlyric: pick('tlyric') };
  },
  async search(keyword, type, limit, offset) {
    const payload = {
      s: keyword, type: String(type), limit: String(limit), offset: String(offset), total: 'true',
    };
    try {
      const json = await weapi('search/get', payload);
      if (toInt(json.code, -1) === 200) return json;
    } catch (_) {}
    return weapi('cloudsearch/pc/search', payload);
  },
  async userDetail(uid) { return weapi('user/detail/' + uid); },
  async userLevel() { return weapi('user/level'); },
  async userFollows(uid, limit, offset) {
    const json = await weapi('user/getfollows/' + uid, {
      limit: String(limit), offset: String(offset),
    });
    return asList(json.follow);
  },
  async artistSublist(limit, offset) {
    const json = await weapi('artist/sublist', {
      limit: String(limit), offset: String(offset),
    });
    return asList(json.data);
  },
  async albumSublist(limit, offset) {
    const json = await weapi('album/sublist', {
      limit: String(limit), offset: String(offset),
    });
    return asList(json.data);
  },
  async likedSongIds(uid) {
    const json = await weapi('song/like/get', { uid: String(uid) });
    return Array.isArray(json.ids) ? json.ids.map((e) => toInt(e)) : [];
  },
  async likeSong(id, like) {
    await weapi('song/like', { trackId: id, id, like: !!like });
  },
  async songsDetail(ids) {
    if (!ids.length) return [];
    const c = ids.map((id) => '{"id":' + id + '}').join(',');
    const json = await weapi('song/detail', {
      ids: '[' + ids.join(',') + ']',
      c: '[' + c + ']',
    });
    return asList(json.songs);
  },
  async playlistTracks(pid, trackIds, add) {
    if (!trackIds.length) return;
    await weapi('playlist/manipulate/tracks', {
      op: add ? 'add' : 'del', pid,
      trackIds: '[' + trackIds.join(',') + ']', ime: 'true',
    });
  },
  async playlistCreate(name) {
    const json = await weapi('playlist/create', { name, privacy: '0' });
    return toInt(json.id);
  },
  async playlistSubscribe(id, t) {
    await weapi('playlist/' + id + '/subscribe', { t });
  },
  async weapiFirstOk(paths, payload) {
    let last = null;
    for (const path of paths) {
      try {
        return await weapi(path, payload);
      } catch (e) {
        last = e;
        if (!(e instanceof NcmError) || (e.code !== 404 && e.code !== 400)) throw e;
      }
    }
    throw last || new NcmError(-1, '全部路径不可用');
  },
  async playlistUpdate(id, name, description) {
    if (name !== undefined && name !== null) {
      await this.weapiFirstOk([
        'playlist/update/name', 'playlist/name/update',
      ], { id: String(id), name });
    }
    if (description !== undefined && description !== null) {
      await weapi('playlist/desc/update', { id: String(id), desc: description });
    }
  },
  async playlistDelete(id) {
    await weapi('playlist/remove', { ids: '[' + id + ']' });
  },
  async artistDetail(id) { return weapi('v1/artist/' + id); },
  async artistSongs(id, offset, limit) {
    return weapi('v1/artist/songs', {
      id: String(id), private_cloud: 'true', work_type: '1',
      order: 'hot', offset: String(offset), limit: String(limit),
    });
  },
  async albumDetail(id) { return weapi('v1/album/' + id); },
  async toplists() {
    const json = await weapi('toplist');
    return asList(json.list);
  },
  async fmTrash(id) {
    await weapi('radio/trash/add', { songId: id, alg: 'RT', time: '25' });
  },
  async playlistReorder(pid, orderedIds) {
    if (!orderedIds.length) return;
    await weapi('playlist/manipulate/tracks', {
      op: 'update', pid,
      trackIds: '[' + orderedIds.join(',') + ']', ime: 'true',
    });
  },
  async djProgramRecommend(limit) {
    const json = await weapi('personalized/djprogram', { limit: String(limit) });
    return asList(json.result);
  },
  async djPrograms(radioId, limit, offset, asc) {
    const json = await weapi('dj/program/' + radioId, {
      limit: String(limit), offset: String(offset), asc: String(asc),
    });
    return asList(json.programs);
  },
};

// ---------------------------------------------------------------------------
// 协议 v1 分发
// ---------------------------------------------------------------------------

function page(items, total, offset, limit) {
  return {
    items,
    total,
    hasMore: total > 0 ? offset + items.length < total : items.length >= limit,
  };
}

const CAPABILITIES = [
  'search', 'track', 'stream', 'lyric', 'playlist', 'recommend', 'podcast',
  'auth', 'comment', 'artist', 'album', 'chart', 'user',
];

async function dispatch(method, p) {
  p = asMap(p);
  const i = (k, d) => p[k] !== undefined && p[k] !== null ? toInt(p[k], d || 0) : (d || 0);
  const s = (k, d) => p[k] !== undefined && p[k] !== null ? String(p[k]) : (d || '');
  const b = (k, d) => typeof p[k] === 'boolean' ? p[k] : (d === undefined ? false : d);
  const ints = (k) => Array.isArray(p[k]) ? p[k].map((e) => toInt(e)) : [];

  switch (method) {
    case 'handshake':
      return {
        protocol: 1,
        plugin: { id: 'netease', name: '网易云音乐', version: '2026.12.18.6' },
        capabilities: CAPABILITIES,
      };
    case 'shutdown':
      return { ok: true };

    // 账号
    case 'auth.state':
      return { hasSession: hasLoginCookie(), loggedIn: hasLoginCookie() };
    case 'auth.account':
      return dtoAccount(await ncm.account());
    case 'auth.qr.create': {
      const key = await ncm.qrKey();
      return { key, url: ncm.qrUrl(key) };
    }
    case 'auth.qr.poll': {
      const res = await ncm.qrCheck(s('key'));
      const code = toInt(res.code, -1);
      if (code === 800) return { status: 'expired' };
      if (code === 801) return { status: 'waiting' };
      if (code === 802) {
        return { status: 'scanned', message: String(res.message || res.msg || '') };
      }
      if (code === 803) {
        return { status: 'authorized', account: dtoAccount(await ncm.account()) };
      }
      return {
        status: 'failed',
        message: String(res.message || res.msg || ('二维码状态异常(' + code + ')')),
      };
    }
    case 'auth.login.cookie':
      loginWithCookie(s('raw'));
      return { ok: hasLoginCookie() };
    case 'auth.login.phone':
      await ncm.phoneLogin(s('phone'), s('password'));
      return { ok: hasLoginCookie() };
    case 'auth.sms.send':
      await ncm.smsCaptchaSent(s('phone'));
      return { ok: true };
    case 'auth.login.sms':
      await ncm.phoneLoginCaptcha(s('phone'), s('captcha'));
      return { ok: hasLoginCookie() };
    case 'auth.logout':
      await ncm.logout();
      return { ok: true };

    // 曲目
    case 'search.tracks': {
      const raw = await ncm.search(s('q'), 1, i('limit', 30), i('offset'));
      const r = raw.result && typeof raw.result === 'object' ? asMap(raw.result) : raw;
      let items = dtoTracks(r.songs);
      // search/get 的歌曲项不带专辑封面，按 id 补一次详情，避免列表封面空白。
      const missing = items.filter((t) => !t.coverUrl && t.id > 0)
        .map((t) => t.id).slice(0, 50);
      if (missing.length) {
        try {
          const details = dtoTracks(await ncm.songsDetail(missing));
          const byId = {};
          for (const d of details) byId[String(d.id)] = d;
          items = items.map((t) => {
            const d = byId[String(t.id)];
            if (!d) return t;
            return Object.assign({}, t, {
              coverUrl: t.coverUrl || d.coverUrl,
              albumId: t.albumId || d.albumId,
              albumName: t.albumName || d.albumName,
              durationMs: t.durationMs || d.durationMs,
              artists: (t.artists && t.artists.length) ? t.artists : d.artists,
            });
          });
        } catch (_) {}
      }
      return page(items, toInt(r.songCount), i('offset'), i('limit', 30));
    }
    case 'track.detail':
      return dtoTracks(await ncm.songsDetail(ints('ids')));
    case 'stream.resolve': {
      const urls = await ncm.songUrls(ints('ids'), i('br', 320000));
      const out = {};
      for (const id of Object.keys(urls)) {
        // 网易云 CDN 同时支持 https；优先 https，避免 Android 9+ 明文流量策略拦截播放。
        const url = String(urls[id]).replace(/^http:\/\//i, 'https://');
        out[id] = {
          url,
          headers: { 'User-Agent': UA, 'Referer': NCM_HOST + '/' },
        };
      }
      return out;
    }
    case 'lyric.get': {
      const r = await ncm.lyric(i('id'));
      return { lrc: r.lrc || '', translated: r.tlyric || '' };
    }
    case 'fm.trash':
      await ncm.fmTrash(i('id'));
      return { ok: true };

    // 推荐
    case 'recommend.daily':
      return dtoTracks(await ncm.dailySongs());
    case 'recommend.fm':
      return dtoTracks(await ncm.personalFm());
    case 'recommend.playlists':
      return dtoPlaylists(await ncm.recommendPlaylists());
    case 'playlist.hot':
      return dtoPlaylists(await ncm.hotPlaylists(i('limit', 30), i('offset')));

    // 歌单
    case 'playlist.user':
      return dtoPlaylists(await ncm.userPlaylists(i('uid'), i('limit', 100), i('offset')));
    case 'playlist.get': {
      const raw = await ncm.playlistDetail(i('id'));
      const info = dtoPlaylist(raw);
      return {
        info,
        tracks: dtoTracks(raw.tracks, info.coverUrl || ''),
      };
    }
    case 'search.playlists': {
      const raw = await ncm.search(s('q'), 1000, i('limit', 30), i('offset'));
      const r = raw.result && typeof raw.result === 'object' ? asMap(raw.result) : raw;
      const items = dtoPlaylists(r.playlists);
      return page(items, toInt(r.playlistCount), i('offset'), i('limit', 30));
    }
    case 'playlist.likedIds':
      return ncm.likedSongIds(i('uid'));
    case 'like.set':
      await ncm.likeSong(i('id'), b('like', true));
      return { ok: true };
    case 'playlist.tracks':
      await ncm.playlistTracks(i('pid'), ints('ids'), b('add', true));
      return { ok: true };
    case 'playlist.create':
      return ncm.playlistCreate(s('name'));
    case 'playlist.subscribe':
      await ncm.playlistSubscribe(i('id'), i('t'));
      return { ok: true };
    case 'playlist.update':
      await ncm.playlistUpdate(i('id'),
        p.name !== undefined ? String(p.name) : null,
        p.description !== undefined ? String(p.description) : null);
      return { ok: true };
    case 'playlist.delete':
      await ncm.playlistDelete(i('id'));
      return { ok: true };
    case 'playlist.reorder':
      await ncm.playlistReorder(i('pid'), ints('ids'));
      return { ok: true };

    // 内容发现
    case 'charts.list': {
      const list = await ncm.toplists();
      return list.filter((e) => e && typeof e === 'object').map((e) => ({
        playlist: dtoPlaylist(e),
        updateFrequency: toStr(e.updateFrequency),
      }));
    }
    case 'artist.detail': {
      const raw = await ncm.artistDetail(i('id'));
      return { artist: dtoArtist(raw.artist), hotSongs: dtoTracks(raw.hotSongs) };
    }
    case 'artist.songs': {
      const raw = await ncm.artistSongs(i('id'), i('offset'), i('limit', 100));
      const items = dtoTracks(raw.songs);
      const r = page(items, toInt(raw.total, items.length), i('offset'), i('limit', 100));
      r.hasMore = raw.more === true;
      return r;
    }
    case 'album.detail': {
      const raw = await ncm.albumDetail(i('id'));
      const info = dtoAlbum(raw.album);
      return { album: info, tracks: dtoTracks(raw.songs, info.coverUrl || '') };
    }
    case 'comments.get': {
      const raw = await ncm.songComments(i('id'), i('limit', 20), i('offset'));
      const mapComments = (list) => asList(list)
        .filter((e) => e && typeof e === 'object').map((e) => dtoComment(e));
      return {
        hot: mapComments(raw.hotComments),
        items: mapComments(raw.comments),
        total: toInt(raw.total),
      };
    }

    // 播客
    case 'podcast.recommend': {
      const list = await ncm.djProgramRecommend(i('limit', 20));
      return list.filter((e) => e && typeof e === 'object').map(dtoPodcastEpisodeFromRecommend);
    }
    case 'podcast.episodes': {
      const showId = i('showId');
      const showName = s('showName');
      const list = await ncm.djPrograms(showId, i('limit', 50), i('offset'), b('asc', true));
      return list.filter((e) => e && typeof e === 'object')
        .map((e) => dtoPodcastEpisode(e, showId, showName));
    }
    case 'search.podcastShows': {
      const raw = await ncm.search(s('q'), 1009, i('limit', 30), i('offset'));
      const r = raw.result && typeof raw.result === 'object' ? asMap(raw.result) : raw;
      const list = asList(r.djRadios !== undefined ? r.djRadios : (r.djprograms !== undefined ? r.djprograms : []));
      const items = list.filter((e) => e && typeof e === 'object').map(dtoPodcastShow);
      const total = toInt(r.djRadiosCount !== undefined ? r.djRadiosCount : r.djProgramCount, items.length);
      return page(items, total, i('offset'), i('limit', 30));
    }

    // 用户 / 社交
    case 'user.detail': {
      const raw = await ncm.userDetail(i('uid'));
      return dtoUserInfo(raw, Array.isArray(raw.listenedSongs) ? raw.listenedSongs : []);
    }
    case 'user.level':
      return dtoUserLevel(await ncm.userLevel());
    case 'user.follows': {
      const list = await ncm.userFollows(i('uid'), i('limit', 30), i('offset'));
      return list.filter((e) => e && typeof e === 'object').map((e) => dtoUserInfo(e));
    }
    case 'user.subscribedArtists': {
      const list = await ncm.artistSublist(i('limit', 30), i('offset'));
      return list.filter((e) => e && typeof e === 'object').map((e) => dtoArtist(e));
    }
    case 'user.subscribedAlbums': {
      const list = await ncm.albumSublist(i('limit', 30), i('offset'));
      return list.filter((e) => e && typeof e === 'object').map((e) => dtoAlbum(e));
    }
  }
  const err = new Error('method not found: ' + method);
  err.code = -32601;
  throw err;
}

loadCookies();

module.exports = { dispatch };