import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import '../services/profile_store.dart';

import '../models/models.dart';
import '../netease/ncm_api.dart';
import '../services/rust_core.dart';
import '../ui/net_image.dart';

void _log(String m) {
  debugPrint('[player] $m');
}

enum PlayMode { sequence, loopOne, shuffle }

/// 播放队列与播放控制。
class PlayerController extends ChangeNotifier {
  final NcmApi api;
  AudioPlayer _player = AudioPlayer();
  AudioPlayer _preload = AudioPlayer(); // 预载下一首，供无缝接续（gapless）
  final _rand = Random();

  // 稳定的进度/时长流：跨「无缝换手」不更换订阅对象，歌词与进度条
  // 只订阅一次也能在换手后继续工作。
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  StreamSubscription<Duration>? _posFwd;
  StreamSubscription<Duration?>? _durFwd;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<ProcessingState>? _procSub;
  StreamSubscription<Duration>? _fadeSub;

  PlayerController(this.api) {
    RustCore.smtcInit(); // 注册 Windows SMTC 媒体会话（识别为媒体软件）
    _wireActive();
    _restorePlayMode();
  }

  /// 启动时恢复上次的播放顺序（顺序/单曲循环/随机），免得每次打开都重调。
  Future<void> _restorePlayMode() async {
    try {
      final prefs = ProfileStore.instance;
      final i = prefs.getInt('ncm_play_mode');
      if (i != null && i >= 0 && i < PlayMode.values.length) {
        playMode = PlayMode.values[i];
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 切换播放顺序时立即持久化。
  Future<void> _persistPlayMode() async {
    try {
      final prefs = ProfileStore.instance;
      await prefs.setInt('ncm_play_mode', playMode.index);
    } catch (_) {}
  }

  /// 把内部监听与稳定流转发绑定到当前「活动」播放器（无缝换手后需重绑）。
  void _wireActive() {
    _posFwd?.cancel();
    _durFwd?.cancel();
    _playingSub?.cancel();
    _procSub?.cancel();
    _fadeSub?.cancel();
    _posFwd = _player.positionStream.listen((p) => _posCtrl.add(p));
    _durFwd = _player.durationStream.listen((d) => _durCtrl.add(d));
    _playingSub = _player.playingStream.listen((playing) {
      RustCore.smtcStatus(playing); // 上报播放/暂停给媒体会话
      notifyListeners();
    });
    _procSub = _player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed) _onCompleted();
    });
    _fadeSub = _player.positionStream.listen(_handleFade);
  }

  // 智能过渡（淡入淡出）
  Timer? _fadeTimer;
  int _fadeInSongId = -1;
  int _fadeOutSongId = -1;
  int _lastSmtcPosMs = -999999;
  // 交叠淡入淡出（crossfade）：旧曲末段渐弱 + 新曲渐入，二者短暂重叠衔接。
  bool _crossfading = false;
  Timer? _crossfadeTimer;

  /// 把当前曲目元数据上报给 SMTC 媒体会话。
  void _smtcAnnounce(Song song) {
    final cover = _normalizeCover(song.coverUrl);
    RustCore.smtcUpdate(
      song.name,
      song.artists.join(' / '),
      song.album,
      song.durationMs,
      cover,
    );
    _pushCoverThumb(cover); // 异步取封面字节→缩略图（绕防盗链）
  }

  /// 带 Referer 取封面字节，喂给 SMTC 缩略图（CreateFromUri 直连会被 CDN 拒）。
  Future<void> _pushCoverThumb(String cover) async {
    if (cover.isEmpty) return;
    try {
      final resp = await http
          .get(Uri.parse(cover), headers: ncmImgHeaders)
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        RustCore.smtcSetThumb(resp.bodyBytes);
      }
    } catch (_) {}
  }

  /// 归一化封面 URL 为绝对 https 地址（网易云常返回 `//p1.music.126.net/...`）。
  String _normalizeCover(String url) {
    var u = url.trim();
    if (u.isEmpty) return '';
    if (u.startsWith('//')) return 'https:$u';
    if (u.startsWith('http://')) return 'https://${u.substring(7)}';
    return u;
  }

  void _handleFade(Duration pos) {
    final song = current;
    if (song == null) return;
    final total = _player.duration ?? song.duration;
    // 上报进度给媒体会话（约 1 秒一次）。
    if ((pos.inMilliseconds - _lastSmtcPosMs).abs() >= 1000) {
      _lastSmtcPosMs = pos.inMilliseconds;
      RustCore.smtcPosition(pos.inMilliseconds, total.inMilliseconds);
    }
    // 临近结尾预载下一首，供无缝接续（与是否开启智能过渡无关）。
    if (total > Duration.zero) {
      final remainMs = total.inMilliseconds - pos.inMilliseconds;
      if (remainMs > 0 && remainMs <= 7500) _ensurePreloaded();
      // 智能过渡：末段开启交叠淡入淡出（旧曲渐弱 + 新曲渐入）。
      if (api.smartFade && !_crossfading && remainMs > 0 && remainMs <= 5500) {
        _beginCrossfade(remainMs);
      }
    }
    if (!api.smartFade) {
      if (_player.volume != 1.0) _player.setVolume(1.0);
      return;
    }
    // 新歌淡入：非交叠期才做，交叠期由 _beginCrossfade 同步渐入新曲。
    if (!_crossfading && _fadeInSongId != song.id) {
      _fadeInSongId = song.id;
      _ramp(_player.volume, 1.0, 1500);
    }
  }

  /// 交叠淡入淡出：旧曲末段渐弱，同时下一首渐入，二者短暂重叠衔接。
  /// 用「等功率」曲线（cos²+sin²=1）保持全程响度恒定，听感接近官方
  /// 智能过渡 AutoMix / DJ 混音的无缝衔接，避免线性淡化中段的响度凹陷。
  void _beginCrossfade(int remainMs) {
    if (_crossfading || _handoffBusy) return;
    // 曲末会被「播完这首停」拦截：不交叠，否则交叠提前换手会绕过拦截、
    // 变成“说好听完这首停，却又开始放下一首”。
    if (willInterceptTrackEnd?.call() == true) return;
    if (!_preloadReady || _preloadBusy) return;
    final target = _preloadForIndex;
    if (target < 0 || target == index || target >= queue.length) return;
    if (_preloadForId != queue[target].id) return; // 队列已变：作废本次交叠
    final old = _player; // 当前曲（渐弱）
    final next = _preload; // 已预载的下一首（渐入）
    _crossfading = true;
    // 交叠覆盖整段尾部（越长越接近 DJ 无缝接歌），上限 8s。
    final fadeMs = remainMs.clamp(800, 8000);
    const steps = 64;
    var i = 0;
    // 新曲从 0 音量起播，与旧曲交叠。
    next.setVolume(0.0);
    next.play();
    _crossfadeTimer = Timer.periodic(
      Duration(milliseconds: (fadeMs / steps).round()),
      (t) {
        i++;
        final p = (i / steps).clamp(0.0, 1.0);
        // 等功率交叉：旧 cos、新 sin，瞬时功率之和恒为 1。
        final oldVol = cos(p * pi / 2);
        final newVol = sin(p * pi / 2);
        old.setVolume(oldVol.clamp(0.0, 1.0));
        next.setVolume(newVol.clamp(0.0, 1.0));
        if (i >= steps) {
          t.cancel();
          old.setVolume(0.0);
          next.setVolume(1.0);
          // 交叠一结束立即接棒（不等旧曲自然播完）：旧曲此刻已静音，
          // 立即换手保证「正在放的歌」与界面/歌词/媒体卡永远一致——
          // 否则拖动进度、网络卡顿、播完暂停等都会造成「界面是 A、出声是 B」。
          if (_crossfading && _preloadReady && _preloadForIndex == target) {
            _seamlessHandoff(target);
          } else {
            // 目标已失效：恢复旧曲音量、停掉渐入的新曲，绝不停在半哑状态。
            _crossfading = false;
            old.setVolume(1.0);
            _killOrphanPreload();
          }
        }
      },
    );
  }

  void _ramp(double from, double to, int ms) {
    _fadeTimer?.cancel();
    const steps = 25;
    var i = 0;
    _fadeTimer = Timer.periodic(
      Duration(milliseconds: (ms / steps).round()),
      (t) {
        i++;
        _player.setVolume((from + (to - from) * (i / steps)).clamp(0.0, 1.0));
        if (i >= steps) t.cancel();
      },
    );
  }

  /// 新歌开始后确保音量恢复（防止上一首淡出把音量停在 0 → 切歌没声）。
  void _startFadeIn() {
    final song = current;
    if (song == null) return;
    _fadeInSongId = song.id;
    if (api.smartFade) {
      _ramp(_player.volume, 1.0, 1500);
    } else if (_player.volume != 1.0) {
      _player.setVolume(1.0);
    }
  }

  List<Song> queue = [];
  int index = -1;
  PlayMode playMode = PlayMode.sequence;
  String? error;

  AudioPlayer get player => _player;
  Song? get current =>
      (queue.isEmpty || index < 0 || index >= queue.length) ? null : queue[index];
  bool get playing => _player.playing;

  /// 曲目自然播完时拦截（供“播完当前歌曲后停止”使用）。
  /// 返回 true 表示已处理，不再自动切下一首。
  bool Function()? interceptTrackEnd;

  /// 曲末拦截是否将生效（只探测、不执行副作用）。
  /// 交叠淡入淡出会在曲末提前换手、绕过 _onCompleted 的拦截时机，
  /// 所以要交叠前先确认：会被拦截就不交叠，让拦截器说了算。
  bool Function()? willInterceptTrackEnd;

  Stream<Duration> get positionStream => _posCtrl.stream;
  Stream<Duration?> get durationStream => _durCtrl.stream;

  // ---------------------------------------------------------------- 播放

  Future<void> playQueue(List<Song> songs, int start) async {
    if (songs.isEmpty) return;
    queue = List.of(songs);
    index = start.clamp(0, songs.length - 1);
    error = null;
    notifyListeners();
    await _playCurrent();
  }

  Future<void> playAt(int i) async {
    if (i < 0 || i >= queue.length) return;
    index = i;
    error = null;
    notifyListeners();
    await _playCurrent();
  }

  /// 从播放队列移除一首（index 自动校正；移除的是当前曲则自动切到下一首）。
  Future<void> removeFromQueue(int i) async {
    if (i < 0 || i >= queue.length) return;
    final removingCurrent = i == index;
    queue.removeAt(i);
    // 队列变了：预载目标是按下标记的，必须作废，
    // 否则稍后无缝接续会把「已删除/已移位」的歌当下一首接棒（歌画面对不上）。
    await _killOrphanPreload();
    if (queue.isEmpty) {
      index = -1;
      _crossfadeTimer?.cancel();
      _crossfading = false;
      await _killOrphanPreload();
      await _player.stop();
      notifyListeners();
      return;
    }
    if (i < index) {
      index--;
    } else if (removingCurrent) {
      index = index.clamp(0, queue.length - 1);
      notifyListeners();
      await _playCurrent();
      return;
    }
    notifyListeners();
  }

  /// 清空播放队列并停止播放。
  Future<void> clearQueue() async {
    queue.clear();
    index = -1;
    _crossfadeTimer?.cancel();
    _crossfading = false;
    await _killOrphanPreload();
    await _player.stop();
    notifyListeners();
  }

  int _skipCount = 0;

  /// 已预取的播放地址（切歌秒开）。
  final _urlCache = <int, String>{};

  Future<void> _playCurrent() async {
    final song = current;
    if (song == null) return;
    // 手动切歌：取消可能残留的交叠淡入淡出状态，并停掉「正在出声」的预载播放器
    // （交叠被打断时它会变成孤儿音频 → 两首歌同时播放）。详见 _killOrphanPreload。
    _crossfadeTimer?.cancel();
    _crossfading = false;
    await _killOrphanPreload();
    _log('play: start id=${song.id} name=${song.name} quality=${api.qualityBr}');
    try {
      // 本地文件：直接播，不走取地址/探测流程。
      if (song.filePath != null) {
        _skipCount = 0;
        _retriedOnce = false;
        await _player.setUrl(Uri.file(song.filePath!).toString(), headers: {});
        _log('play: setUrl(local) done');
        await _player.play();
        _startFadeIn();
        _smtcAnnounce(song);
        _log('play: play() done (local)');
        notifyListeners();
        return;
      }
      // 优先用预取地址；再按需取新地址。部分 CDN 节点不可达：
      // 取到地址先快速探测，拉不到就换一个地址重试。
      String? url = _urlCache.remove(song.id);
      if (url != null && !await api.probeStream(url)) url = null;
      for (var attempt = 0; attempt < 8 && url == null; attempt++) {
        final urls = await api.songUrls([song.id], br: api.qualityBr);
        final u = urls[song.id];
        if (u == null) break; // 无版权/需要会员：重取也没用
        if (await api.probeStream(u)) {
          url = u;
        }
      }
      if (url == null) {
        _log('play: no playable url, skip/error');
        _skipCount++;
        if (_skipCount < queue.length) {
          // 自动跳过无法播放的歌（无版权/需要会员）。
          final i = _nextIndex(auto: true);
          if (i != index) {
            index = i;
            notifyListeners();
            await _playCurrent();
            return;
          }
        }
        error = api.hasLoginCookie
            ? '《${song.name}》暂时无法播放（无版权或需要会员）'
            : '未登录只能播放少部分歌曲，登录后可正常播放';
        notifyListeners();
        return;
      }
      _skipCount = 0;
      _retriedOnce = false;
      _log('play: setUrl(net) url=${url.substring(0, url.length.clamp(0, 60))}');
      await _player.setUrl(url, headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
        'Referer': 'https://music.163.com/',
      });
      _log('play: setUrl(net) done');
      await _player.play();
      _startFadeIn();
      _smtcAnnounce(song);
      _log('play: play() done (net)');
      _prefetchNext(); // 后台预取下一首，切歌更快
    } on NcmException catch (e) {
      _log('play: NcmException $e');
      error = e.message;
      notifyListeners();
    } catch (e) {
      _log('play: EXCEPTION $e');
      if (!_retriedOnce) {
        // 播放失败自动重试一次（网络抖动 / 地址过期）。
        _retriedOnce = true;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await _playCurrent();
        return;
      }
      _retriedOnce = false;
      error = '播放失败：$e';
      notifyListeners();
    }
  }

  bool _retriedOnce = false;

  void _prefetchNext() {
    if (queue.length < 2) return;
    final nextId = queue[(index + 1) % queue.length].id;
    if (_urlCache.containsKey(nextId)) return;
    api.songUrls([nextId], br: api.qualityBr).then((urls) async {
      final u = urls[nextId];
      if (u != null && await api.probeStream(u)) {
        _urlCache[nextId] = u;
        while (_urlCache.length > 4) {
          _urlCache.remove(_urlCache.keys.first);
        }
      }
    }).catchError((_) {});
  }

  Future<void> toggle() async {
    if (current == null) return;
    if (_player.playing) {
      // 暂停也要停掉交叠残留（预载器可能正在渐入出声），否则暂停后另一首仍在放。
      _crossfadeTimer?.cancel();
      _crossfading = false;
      await _killOrphanPreload();
      if (_player.volume != 1.0) await _player.setVolume(1.0);
      await _player.pause();
    } else {
      // 刚暂停后恢复；从未加载过则重新取播放地址。
      if (_player.processingState == ProcessingState.idle) {
        await _playCurrent();
      } else {
        await _player.play();
        // 恢复播放：幂等重推元数据 + 状态，防止暂停期间媒体卡丢曲目信息。
        final s = current;
        if (s != null) _smtcAnnounce(s);
        RustCore.smtcStatus(true);
      }
    }
    notifyListeners();
  }

  Future<void> next() async {
    final i = _nextIndex();
    if (i == index && playMode != PlayMode.loopOne) return;
    await playAt(i);
  }

  Future<void> previous() async {
    if (queue.isEmpty) return;
    final i = playMode == PlayMode.shuffle
        ? _shuffleOther()
        : (index - 1 + queue.length) % queue.length;
    await playAt(i);
  }

  Future<void> seek(Duration position) => _player.seek(position);

  int _nextIndex({bool auto = false}) {
    if (queue.isEmpty) return index;
    switch (playMode) {
      case PlayMode.loopOne:
        return index;
      case PlayMode.shuffle:
        return _shuffleOther();
      case PlayMode.sequence:
        final next = index + 1;
        if (next >= queue.length) {
          return auto ? index : 0; // 列表播完停在末尾（自动模式）
        }
        return next;
    }
  }

  /// 随机模式的「换一首」：保证抽到的不是当前这首。
  /// 纯随机可以连抽同首——小队列里会表现成「一直重复放同一首歌」。
  int _shuffleOther() {
    if (queue.length <= 1) return index;
    var r = _rand.nextInt(queue.length - 1);
    if (r >= index) r++;
    return r;
  }

  void _onCompleted() {
    if (_handoffBusy) return; // 交叠结束的换手已在进行，不重复处理
    if (interceptTrackEnd?.call() == true) return;
    if (playMode == PlayMode.loopOne) {
      _player.seek(Duration.zero);
      _player.play();
      return;
    }
    final i = _nextIndex(auto: true);
    if (i != index) {
      // 下一首已预载且确为目标歌 → 无缝接续（无空挡）；否则回退为常规切歌。
      final preloaded = _preloadReady &&
          !_preloadBusy &&
          _preloadForIndex == i &&
          i >= 0 &&
          i < queue.length &&
          _preloadForId == queue[i].id;
      if (preloaded) {
        _seamlessHandoff(i);
      } else {
        playAt(i);
      }
    } else {
      notifyListeners();
    }
  }

  bool _preloadReady = false;
  int _preloadForIndex = -2;
  bool _preloadBusy = false;
  int _preloadForId = -2; // 预载目标歌曲 id：队列变动后校验，防错歌接棒
  int _loadGen = 0; // 预载装载代际：换手/杀预载后，在途装载必须中止
  bool _handoffBusy = false; // 无缝接续进行中：防重复换手、防与完成事件打架

  /// 停掉「正在出声」的预载播放器，杜绝交叠被打断后残留的孤儿音频（两首同播）。
  ///
  /// 关键：只在 `_preload.playing`（=上一次交叠已 play() 出声、且被打断）时才
  /// 调 stop()+静音。绝不对「空 / 仅装入未播放」的预载器调 stop()，否则会与
  /// `_ensurePreloaded` 的 setUrl 并发 / 对空播放器停播，存在崩溃风险。
  /// 无论如何都作废预载标记，让下一次 _ensurePreloaded 重新装入。
  Future<void> _killOrphanPreload() async {
    _loadGen++; // 作废在途预载装载
    if (_preload.playing) {
      try {
        await _preload.stop();
        await _preload.setVolume(0.0);
      } catch (_) {}
    }
    _preloadReady = false;
    _preloadForIndex = -2;
    _preloadForId = -2;
  }

  /// 预载下一首到 _preload（缓冲好、待接棒），供无缝接续。
  Future<void> _ensurePreloaded() async {
    if (_preloadBusy) return;
    if (queue.isEmpty) return;
    // 预载目标一旦钉住就不再重摇（shuffle 每次重随机会反复重载、甚至
    // 在交叠中途把正在渐入的歌 stop 掉重装，导致出声的歌和界面不一致）。
    final pinned = _preloadForIndex >= 0 &&
        _preloadForIndex != index &&
        _preloadForIndex < queue.length &&
        (_preloadReady || _preloadBusy);
    final i = pinned ? _preloadForIndex : _nextIndex(auto: true);
    if (i == index || i < 0 || i >= queue.length) return;
    if (_preloadReady && _preloadForIndex == i) return;
    // 开始装载前先作废旧的就绪标记：装载期间绝不能被无缝换手当作
    // 「已就绪」去换手，否则换手后 in-flight 的 setUrl 会落到接棒的
    // 活动播放器上——界面是 A、出声却是另一首歌。
    _preloadReady = false;
    _preloadForIndex = i;
    _preloadForId = queue[i].id;
    _preloadBusy = true;
    final target = _preload; // 绑定对象：中途换手换掉 this._preload 也不影响本次
    final gen = _loadGen;
    final song = queue[i];
    try {
      // 关键：先把预载播放器「彻底停下 + 静音」，再装入下一首。
      // 这样预载阶段绝不会把下一首也放出来、与当前曲同时发声（两首歌叠音）；
      // 只有接棒那一刻才由 _seamlessHandoff 拉满音量播放。
      await target.stop();
      await target.setVolume(0.0);
      if (gen != _loadGen) return;
      if (song.filePath != null) {
        await target.setUrl(Uri.file(song.filePath!).toString(), headers: {});
      } else {
        String? url = _urlCache[song.id];
        if (url == null || !await api.probeStream(url)) {
          url = null;
          for (var attempt = 0; attempt < 3 && url == null; attempt++) {
            final urls = await api.songUrls([song.id], br: api.qualityBr);
            final u = urls[song.id];
            if (u == null) break;
            if (await api.probeStream(u)) url = u;
          }
        }
        if (url == null) {
          _preloadReady = false;
          _preloadForIndex = -2;
          _preloadForId = -2;
          return; // 无版权/需会员：不预载，交回常规切歌处理
        }
        if (gen != _loadGen) return;
        await target.setUrl(url, headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
          'Referer': 'https://music.163.com/',
        });
      }
      if (gen != _loadGen) return;
      await target.setVolume(0.0); // 装入后再静音一次（setUrl 可能重置音量）
      await target.pause(); // 确保预载曲处于暂停、绝不提前出声
      _preloadReady = true;
    } catch (_) {
      _preloadReady = false;
      _preloadForIndex = -2;
      _preloadForId = -2;
    } finally {
      _preloadBusy = false;
    }
  }

  /// 无缝接续：预载好的 _preload 立即接棒，旧播放器转为下一次的预载器。
  Future<void> _seamlessHandoff(int i) async {
    if (_handoffBusy) return; // 防重复换手（完成事件与交叠结束同时触发）
    if (i < 0 || i >= queue.length) return;
    if (_preloadForId != queue[i].id) {
      // 预载的歌与目标对不上（队列中途变过）：放弃无缝，走常规切歌兜底。
      playAt(i);
      return;
    }
    _handoffBusy = true;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfading = false;
    _fadeTimer?.cancel();
    _loadGen++; // 作废任何在途预载装载
    try {
      final old = _player;
      _player = _preload;
      _preload = old;
      _preloadReady = false;
      _preloadForIndex = -2;
      _preloadForId = -2;
      _preloadBusy = false;
      index = i;
      error = null;
      final song = current;
      if (song != null) {
        _fadeInSongId = song.id;
        _fadeOutSongId = song.id;
      }
      // 旧播放器立即停播并静音，杜绝与接棒的新歌同时出声（串音）。
      try {
        await old.stop();
        await old.setVolume(0.0);
      } catch (_) {}
      // 交叠淡入淡出结束时新曲已在满音量；硬接（未交叠）则直接拉满接棒。
      await _player.setVolume(1.0);
      if (!_player.playing) await _player.play();
      _wireActive(); // 重新绑定监听/稳定流到新的活动播放器
      if (song != null) _smtcAnnounce(song); // 无缝接续：更新媒体会话曲目
      notifyListeners();
      _prefetchNext();
      _ensurePreloaded(); // 预载再下一首
    } finally {
      _handoffBusy = false;
    }
  }

  /// 外部触发的「立刻停声」（定时关闭/睡眠自动暂停）：暂停当前曲的同时，
  /// 停掉交叠淡入淡出与预载残留，保证没有下一首歌在背后继续出声、
  /// 造成「界面显示 A 已暂停、实际却在放 B」。
  Future<void> hardPause() async {
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfading = false;
    _fadeTimer?.cancel();
    await _killOrphanPreload();
    if (_player.volume != 1.0) await _player.setVolume(1.0);
    await _player.pause();
    notifyListeners();
  }

  void cyclePlayMode() {
    playMode = PlayMode.values[(playMode.index + 1) % PlayMode.values.length];
    notifyListeners();
    _persistPlayMode();
  }

  Future<void> shutdown() async {
    RustCore.smtcShutdown();
    _posFwd?.cancel();
    _durFwd?.cancel();
    _playingSub?.cancel();
    _procSub?.cancel();
    _fadeSub?.cancel();
    _fadeTimer?.cancel();
    _crossfadeTimer?.cancel();
    await _player.dispose();
    await _preload.dispose();
    await _posCtrl.close();
    await _durCtrl.close();
  }
}
