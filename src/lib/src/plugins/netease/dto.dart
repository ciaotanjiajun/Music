/// 把网易云上游响应翻译成协议 v1 的**通用领域模型 JSON**。
///
/// 宿主只认识这些与来源无关的字段；所有网易云字段名/路径/状态码都在这里消化。
library;

int _int(Object? v, [int d = 0]) => v is num ? v.toInt() : d;
String _str(Object? v, [String d = '']) => (v ?? '').toString().trim().isEmpty
    ? d
    : v.toString().trim();
Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// Track：`{id,name,artists:[{id,name}],albumId,albumName,coverUrl,durationMs}`。
Map<String, dynamic> track(Object? raw, {String fallbackCover = ''}) {
  final m = _map(raw);
  final arRaw = m['ar'] ?? m['artists'];
  final artists = <Map<String, dynamic>>[];
  if (arRaw is List) {
    for (final a in arRaw) {
      if (a is Map) {
        final name = _str(a['name']);
        if (name.isNotEmpty) {
          artists.add({'id': _int(a['id']), 'name': name});
        }
      } else if (_str(a).isNotEmpty) {
        artists.add({'id': 0, 'name': _str(a)});
      }
    }
  }
  final al = _map(m['al'] ?? m['album']);
  final cover = _str(al['picUrl'],
      _str(m['coverUrl'], _str(m['picUrl'], fallbackCover)));
  return {
    'id': _int(m['id']),
    'name': _str(m['name']),
    'artists': artists,
    'albumId': _int(al['id'], _int(m['albumId'])),
    'albumName': _str(al['name'], _str(m['album'])),
    'coverUrl': cover,
    'durationMs': _int(m['dt'], _int(m['duration'], _int(m['durationMs']))),
  };
}

List<Map<String, dynamic>> tracks(Object? raw, {String fallbackCover = ''}) {
  if (raw is! List) return const [];
  return [
    for (final e in raw)
      if (e is Map) track(e, fallbackCover: fallbackCover),
  ];
}

/// Playlist：`{id,name,coverUrl,trackCount,creatorName,subscribed}`。
Map<String, dynamic> playlist(Object? raw) {
  final m = _map(raw);
  final creator = _map(m['creator']);
  return {
    'id': _int(m['id']),
    'name': _str(m['name']),
    'coverUrl': _str(m['coverUrl'], _str(m['coverImgUrl'], _str(m['picUrl']))),
    'trackCount': _int(m['trackCount']),
    'creatorName': _str(m['creatorName'], _str(creator['nickname'])),
    'subscribed': m['subscribed'] == true,
  };
}

List<Map<String, dynamic>> playlists(Object? raw) {
  if (raw is! List) return const [];
  return [
    for (final e in raw)
      if (e is Map) playlist(e),
  ];
}

Map<String, dynamic> artist(Object? raw) {
  final m = _map(raw);
  return {
    'id': _int(m['id']),
    'name': _str(m['name']),
    'avatarUrl': _str(m['avatarUrl'],
        _str(m['img1v1Url'], _str(m['picUrl'], _str(m['coverUrl'])))),
    'briefDesc': _str(m['briefDesc'], _str(m['description'])),
    'albumCount': _int(m['albumCount'], _int(m['albumSize'])),
    'mvCount': _int(m['mvCount'], _int(m['mvSize'])),
  };
}

Map<String, dynamic> album(Object? raw) {
  final m = _map(raw);
  final artistMap = _map(m['artist']);
  final artists = m['artists'];
  String artistName = _str(m['artistName'], _str(artistMap['name']));
  if (artistName.isEmpty && artists is List && artists.isNotEmpty) {
    artistName = _map(artists.first)['name']?.toString() ?? '';
  }
  return {
    'id': _int(m['id']),
    'name': _str(m['name']),
    'coverUrl': _str(m['coverUrl'], _str(m['picUrl'], _str(m['coverImgUrl']))),
    'artistName': artistName,
    'publishTimeMs': _int(m['publishTimeMs'], _int(m['publishTime'])),
  };
}

Map<String, dynamic> userInfo(Object? raw, {List<dynamic>? recentSongs}) {
  final m = _map(raw);
  final profile = m['profile'] is Map ? _map(m['profile']) : m;
  final recentRaw = recentSongs ?? m['recentSongs'] ?? m['listenedSongs'];
  return {
    'userId': _int(profile['userId']),
    'nickname': _str(profile['nickname']),
    'avatarUrl': _str(profile['avatarUrl']),
    'signature': _str(profile['signature']),
    'follows': _int(profile['follows']),
    'followeds': _int(profile['followeds']),
    'eventCount': _int(profile['eventCount']),
    'listenSongs': _int(profile['listenSongs']),
    'birthdayMs': _int(profile['birthdayMs'], _int(profile['birthday'])),
    'province': _int(profile['province']),
    'city': _int(profile['city']),
    'recentSongs': recentRaw is List ? tracks(recentRaw) : const [],
  };
}

Map<String, dynamic> userLevel(Object? raw) {
  final root = _map(raw);
  final d = root['data'] is Map ? _map(root['data']) : root;
  return {
    'level': _int(d['level']),
    'progress': (d['progress'] as num?)?.toDouble() ?? 0.0,
    'listenSongs': _int(d['listenSongs'], _int(d['nowPlayCount'])),
    'nextPlayCount': _int(d['nextPlayCount']),
  };
}

Map<String, dynamic> comment(Object? raw) {
  final m = _map(raw);
  final user = _map(m['user']);
  return {
    'userId': _int(user['userId']),
    'nickname': _str(user['nickname'], '匿名用户'),
    'avatarUrl': _str(user['avatarUrl']),
    'content': _str(m['content']),
    'ipLocation': _str(m['ipLocation']),
    'likedCount': _int(m['likedCount']),
    'timeMs': _int(m['timeMs'], _int(m['time'])),
  };
}

Map<String, dynamic> accountDto(Map<String, dynamic>? profile) {
  if (profile == null || profile.isEmpty) {
    return {'loggedIn': false, 'userId': 0, 'nickname': '', 'avatarUrl': '', 'vip': false};
  }
  return {
    'loggedIn': true,
    'userId': _int(profile['userId']),
    'nickname': _str(profile['nickname']),
    'avatarUrl': _str(profile['avatarUrl']),
    'vip': _int(profile['vipType']) > 0,
  };
}

Map<String, dynamic> podcastEpisodeFromRecommend(Object? item, {int fallbackShowId = 0, String fallbackShowName = ''}) {
  final m = _map(item);
  final program = _map(m['program']);
  final radio = _map(program['radio'] ?? m['radio']);
  final mainSong = _map(program['mainSong']);
  final showId = _int(radio['id'], fallbackShowId);
  final showName = _str(radio['name'], fallbackShowName);
  final cover = _str(program['coverUrl'],
      _str(m['picUrl'], _str(mainSong['picUrl'], _str(mainSong['coverUrl']))));
  final id = _int(mainSong['id'], _int(program['mainSongId'], _int(program['id'])));
  return {
    'showId': showId,
    'showName': showName,
    'song': {
      'id': id,
      'name': _str(program['name'], _str(m['name'])),
      'artists': [
        {'id': showId, 'name': showName.isEmpty ? '播客' : showName}
      ],
      'albumId': showId,
      'albumName': showName,
      'coverUrl': cover,
      'durationMs': _int(program['duration'], _int(m['duration'])),
    },
  };
}

Map<String, dynamic> podcastEpisode(
  Object? item, {
  required int showId,
  required String showName,
}) {
  final p = _map(item);
  final mainSong = _map(p['mainSong']);
  final cover = _str(p['coverUrl'],
      _str(mainSong['picUrl'], _str(mainSong['coverUrl'])));
  final id = _int(mainSong['id'], _int(p['mainSongId'], _int(p['id'])));
  return {
    'showId': showId,
    'showName': showName,
    'song': {
      'id': id,
      'name': _str(p['name']),
      'artists': [
        {'id': showId, 'name': showName.isEmpty ? '播客' : showName}
      ],
      'albumId': showId,
      'albumName': showName,
      'coverUrl': cover,
      'durationMs': _int(p['duration']),
    },
  };
}

Map<String, dynamic> podcastShow(Object? raw) {
  final m = _map(raw);
  return {
    'id': _int(m['id']),
    'name': _str(m['name']),
    'coverUrl': _str(m['coverUrl'], _str(m['picUrl'], _str(m['coverImgUrl']))),
    'description': _str(m['description'], _str(m['desc'], _str(m['rcmdText']))),
  };
}