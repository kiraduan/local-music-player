import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:animations/animations.dart';

// Kira (v2.0.1) — a local music player built one-to-one on the Juice-1
// "All About the Vibe" design (see JUICE_SPECS.md for the source-verified
// values). Single theme, single AudioPlayer, standard just_audio +
// just_audio_background stack. Playback plumbing is deliberately kept in
// the first sections of this file, isolated from the UI code below it.

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'kiraduan.musicplayer.channel.audio',
    androidNotificationChannelName: '音乐播放',
    androidNotificationOngoing: true,
  );
  await AppSettings.load();
  runApp(const MusicApp());
}

// ---------------------------------------------------------------------------
// Model + platform channel (MediaStore access lives in MainActivity.kt)
// ---------------------------------------------------------------------------

class Song {
  final int id;
  final String title;
  final String artist;
  final String album;
  final int albumId;
  final int durationMs;
  final String uri;
  final String genre;

  /// MediaStore MIME type (e.g. "audio/flac"); '' when unknown.
  final String mimeType;

  /// Absolute file path (MediaStore DATA column); '' when unavailable
  /// (scoped storage may withhold it on some devices).
  final String path;

  const Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumId,
    required this.durationMs,
    required this.uri,
    required this.genre,
    this.mimeType = '',
    this.path = '',
  });

  factory Song.fromMap(Map<dynamic, dynamic> m) {
    String str(Object? v, String fallback) {
      final s = (v as String?)?.trim() ?? '';
      return s.isEmpty ? fallback : s;
    }

    return Song(
      id: (m['id'] as num).toInt(),
      title: str(m['title'], '未知歌曲'),
      artist: str(m['artist'], '未知艺术家'),
      album: str(m['album'], '未知专辑'),
      albumId: (m['albumId'] as num?)?.toInt() ?? -1,
      durationMs: (m['duration'] as num?)?.toInt() ?? 0,
      uri: m['uri'] as String,
      genre: str(m['genre'], '未知流派'),
      mimeType: (m['mime'] as String?) ?? '',
      path: (m['path'] as String?) ?? '',
    );
  }

  Duration get duration => Duration(milliseconds: durationMs);

  /// Short uppercase format label ("FLAC", "MP3", ...) derived from the
  /// MIME type; '' when the type is unknown.
  String get formatLabel {
    switch (mimeType.toLowerCase()) {
      case 'audio/flac':
      case 'audio/x-flac':
        return 'FLAC';
      case 'audio/mpeg':
      case 'audio/mp3':
        return 'MP3';
      case 'audio/ogg':
        return 'OGG';
      case 'audio/opus':
        return 'OPUS';
      case 'audio/mp4':
      case 'audio/x-m4a':
      case 'audio/m4a':
        return 'M4A';
      case 'audio/aac':
        return 'AAC';
      case 'audio/x-wav':
      case 'audio/wav':
      case 'audio/wave':
        return 'WAV';
      case 'audio/x-ms-wma':
        return 'WMA';
      default:
        final slash = mimeType.indexOf('/');
        if (slash >= 0 && slash < mimeType.length - 1) {
          return mimeType.substring(slash + 1).toUpperCase();
        }
        return '';
    }
  }
}

class MediaLibrary {
  static const MethodChannel _channel =
      MethodChannel('kiraduan.musicplayer/media');

  static Future<bool> hasPermission() async =>
      await _channel.invokeMethod<bool>('hasPermission') ?? false;

  static Future<bool> requestPermission() async =>
      await _channel.invokeMethod<bool>('requestPermission') ?? false;

  static Future<List<Song>> querySongs() async {
    final result = await _channel.invokeListMethod<dynamic>('querySongs');
    return (result ?? [])
        .map((e) => Song.fromMap(e as Map<dynamic, dynamic>))
        .toList();
  }

  static final Map<int, Future<Uint8List?>> _artCache = {};

  static Future<Uint8List?> artwork(Song song) {
    return _artCache.putIfAbsent(song.id, () async {
      try {
        return await _channel.invokeMethod<Uint8List>(
          'getArtwork',
          {'id': song.id, 'albumId': song.albumId},
        );
      } catch (_) {
        return null;
      }
    });
  }

  static final Map<int, Future<String?>> _lyricsCache = {};

  /// Embedded lyrics for [song] (ID3v2 USLT / Vorbis LYRICS), parsed on
  /// the platform side; null when the file carries none.
  static Future<String?> lyrics(Song song) {
    return _lyricsCache.putIfAbsent(song.id, () async {
      try {
        return await _channel.invokeMethod<String>(
          'getLyrics',
          {'uri': song.uri},
        );
      } catch (_) {
        return null;
      }
    });
  }
}

class PlayerController {
  final AudioPlayer player = AudioPlayer();
  List<Song> queue = const [];

  Song? get currentSong {
    final i = player.currentIndex;
    if (i == null || i < 0 || i >= queue.length) return null;
    return queue[i];
  }

  Future<void> playQueue(List<Song> songs, int index) async {
    queue = songs;
    final sources = songs
        .map(
          (s) => AudioSource.uri(
            Uri.parse(s.uri),
            tag: MediaItem(
              id: s.id.toString(),
              title: s.title,
              artist: s.artist,
              album: s.album,
              duration: s.duration,
              artUri: Uri.parse(
                'content://media/external/audio/albumart/${s.albumId}',
              ),
            ),
          ),
        )
        .toList();
    await player.setAudioSources(
      sources,
      initialIndex: index,
      initialPosition: Duration.zero,
    );
    await player.play();
  }

  /// Jump to an item already in the loaded queue (used by the up-next
  /// sheet). The index is in queue order, matching [Song] list order.
  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= queue.length) return;
    await player.seek(Duration.zero, index: index);
    await player.play();
  }

  /// Juice designs' previous-button behavior: when the track has been
  /// playing for a while (> 3 s), "previous" first restarts the current
  /// track; only a press near the start goes to the previous track.
  Future<void> smartPrevious() async {
    if (player.position > const Duration(seconds: 3)) {
      await player.seek(Duration.zero);
    } else {
      await player.seekToPrevious();
    }
  }

  // --- Sleep timer (v2.0.4, session-only, never persisted) ---------------
  // Lives here, not in the player page, so it keeps running when the
  // page is popped. Firing does exactly one thing: pause playback.

  Timer? _sleepTimer;

  /// When the active sleep timer fires; null when no timer is set.
  DateTime? sleepDeadline;

  /// The duration the user picked (15/30/60 min); null when off.
  Duration? sleepTimerDuration;

  /// Set (or replace) the sleep timer; null turns it off.
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepTimerDuration = duration;
    if (duration == null) {
      sleepDeadline = null;
      return;
    }
    sleepDeadline = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () {
      _sleepTimer = null;
      sleepDeadline = null;
      sleepTimerDuration = null;
      player.pause();
    });
  }

  /// Time left on the active sleep timer; null when off.
  Duration? get sleepTimeRemaining {
    final deadline = sleepDeadline;
    if (deadline == null) return null;
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

final PlayerController controller = PlayerController();


// ---------------------------------------------------------------------------
// Settings (persisted with SharedPreferences)
// ---------------------------------------------------------------------------

class AppSettings {
  static const _kMotionEnabled = 'motion_enabled';

  /// Master motion toggle; the system reduced-motion setting is also
  /// honored (see juiceMotionOn).
  static bool motionEnabled = true;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      motionEnabled = prefs.getBool(_kMotionEnabled) ?? true;
    } catch (_) {
      // Keep the defaults when storage is unavailable.
    }
  }

  static Future<void> setMotionEnabled(bool value) async {
    motionEnabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kMotionEnabled, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }
}

/// Effective motion: the in-app 动效 toggle AND the system's
/// reduced-motion setting must both allow it.
bool juiceMotionOn(BuildContext context) =>
    AppSettings.motionEnabled && !MediaQuery.of(context).disableAnimations;

/// [ms] as a Duration when motion is on, zero when it is off.
Duration juiceDur(BuildContext context, int ms) =>
    juiceMotionOn(context) ? Duration(milliseconds: ms) : Duration.zero;

class JuiceTheme {
  final String id;

  /// Text font for the theme (vibe: Arimo; window/nightdrive: Roboto) and
  /// the mono font for times/labels (Roboto Mono).
  final String fontFamily;
  final String monoFamily;

  /// Song-list page background.
  final Color listBackground;

  /// Song-row card face / playing-row face, corners and borders.
  final Color cardColor;
  final Color cardPlayingColor;
  final Color? cardBorderColor;
  final Color? cardPlayingBorderColor;
  final double cardRadius;
  final double listCoverRadius;

  /// List text colors; [playingColor] is also the row's highlight accent.
  final Color titleColor;
  final Color subtitleColor;
  final Color playingColor;

  /// Player page background (flat in all three designs).
  final Color playerBackground;

  /// Mini-bar play button face (solid in all three designs now).
  final Color miniPlayColor;
  final Gradient? miniPlayGradient;
  final Color miniPlayIconColor;

  /// Mini bar style B backdrop.
  final Gradient barGradient;

  const JuiceTheme({
    required this.id,
    required this.fontFamily,
    required this.monoFamily,
    required this.listBackground,
    required this.cardColor,
    required this.cardPlayingColor,
    this.cardBorderColor,
    this.cardPlayingBorderColor,
    required this.cardRadius,
    required this.listCoverRadius,
    required this.titleColor,
    required this.subtitleColor,
    required this.playingColor,
    required this.playerBackground,
    required this.miniPlayColor,
    this.miniPlayGradient,
    required this.miniPlayIconColor,
    required this.barGradient,
  });

  static const vibe = JuiceTheme(
    id: 'vibe',
    fontFamily: 'Arimo',
    monoFamily: 'Roboto Mono',
    listBackground: Color(0xFF151515),
    cardColor: Color(0xFF1E1E1E),
    cardPlayingColor: Color(0xFF242424),
    cardRadius: 14,
    listCoverRadius: 5,
    titleColor: Color(0xFFEEEEEE),
    subtitleColor: Color(0xFF858585),
    playingColor: Color(0xFFE00000),
    playerBackground: Color(0xFF151515),
    miniPlayColor: Color(0xFFE00000),
    miniPlayIconColor: Color(0xFFEEEEEE),
    barGradient: LinearGradient(
      colors: [Color(0xFF1B1B1B), Color(0xFF1B1B1B)],
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
    ),
  );

  /// The one and only theme (v2.0.1: Vibe only).
  static const JuiceTheme current = vibe;
}

// ---------------------------------------------------------------------------
// Lyrics + Up Next drawers (v2.0.0, per JUICE_SPECS.md): in all three Juice
// designs these open as bottom drawers, not separate pages. Queue rows
// come from the loaded queue; tapping a row plays that track and closes
// the drawer. Lyrics come from the file's embedded tags via the platform
// channel (ID3v2 USLT / Vorbis LYRICS); LRC timestamps drive the
// current-line highlight (200 ms color transition) when present, and
// files without embedded lyrics get an elegant empty state.
// ---------------------------------------------------------------------------

String formatDuration(Duration d) {
  final m = d.inMinutes;
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

void openQueueDrawer(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => const _QueueDrawer(),
  );
}

void openLyricsDrawer(BuildContext context, Song song) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => _LyricsDrawer(song: song),
  );
}

/// Drawer container skinned per theme (background, top corners, border,
/// max height) straight from JUICE_SPECS.md.

class _DrawerShell extends StatelessWidget {
  final Widget child;

  const _DrawerShell({required this.child});

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.72;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141414),
        borderRadius:
            const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: const Color(0xFF262226)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SafeArea(top: false, child: child),
      ),
    );
  }
}

Widget _drawerHeader(
  BuildContext context, {
  required String title,
}) {
  final theme = JuiceTheme.current;
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(height: 12),
      Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: const Color(0xFF3A3A3A),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 8, 4),
        child: Row(
          children: [
            Text(
              title.toUpperCase(),
              style: TextStyle(
                fontFamily: theme.monoFamily,
                fontSize: 11,
                letterSpacing: 1,
                color: const Color(0xFF858585),
              ),
            ),
            const Spacer(),
            IconButton(
              icon: const Icon(
                Icons.close,
                size: 22,
                color: Color(0xFF858585),
              ),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    ],
  );
}

class _QueueDrawer extends StatefulWidget {
  const _QueueDrawer();

  @override
  State<_QueueDrawer> createState() => _QueueDrawerState();
}

class _QueueDrawerState extends State<_QueueDrawer> {
  StreamSubscription<int?>? _sub;
  int? _index;

  @override
  void initState() {
    super.initState();
    _index = controller.player.currentIndex;
    _sub = controller.player.currentIndexStream.listen((i) {
      if (mounted) setState(() => _index = i);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _jump(int index) {
    controller.jumpTo(index);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    final queue = controller.queue;
    final current = _index ?? -1;
    // Vibe's drawer lists only what follows the current track.
    final start = current + 1;
    final indices = <int>[
      for (var i = start; i < queue.length; i++) i,
    ];
    return _DrawerShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _drawerHeader(
            context,
            title: 'Up Next',
          ),
          if (indices.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 36),
              child: Text(
                queue.isEmpty ? '队列是空的' : '后面没有更多歌曲了',
                style: TextStyle(
                  fontFamily: theme.fontFamily,
                  fontSize: 14,
                  color: theme.subtitleColor,
                ),
              ),
            )
          else
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 16),
                itemCount: indices.length,
                itemBuilder: (context, n) {
                  final i = indices[n];
                  return _queueRow(queue[i], i);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _queueRow(Song song, int index) {
    return InkWell(
      onTap: () => _jump(index),
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFF262226))),
        ),
        child: Row(
          children: [
            ArtworkView(song: song, size: 38, radius: 5),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Arimo',
                      fontSize: 14,
                      color: Color(0xFFDDDDDD),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Roboto Mono',
                      fontSize: 11,
                      color: Color(0xFF777777),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              formatDuration(song.duration),
              style: const TextStyle(
                fontFamily: 'Roboto Mono',
                fontSize: 11,
                color: Color(0xFF777777),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LyricLine {
  final Duration? time;
  final String text;

  const _LyricLine(this.time, this.text);
}

/// Parse embedded lyrics: LRC-style timed lines when timestamps exist,
/// plain lines otherwise.
List<_LyricLine> _parseLyrics(String raw) {
  final timeRe = RegExp(r'^\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]\s*(.*)$');
  final timed = <_LyricLine>[];
  final plain = <_LyricLine>[];
  for (final line in raw.split('\n')) {
    final t = line.trim();
    if (t.isEmpty) continue;
    final m = timeRe.firstMatch(t);
    if (m != null) {
      var ms = 0;
      final frac = m.group(3);
      if (frac != null) {
        ms = int.parse(frac.padRight(3, '0').substring(0, 3));
      }
      final text = m.group(4)!.trim();
      if (text.isNotEmpty) {
        timed.add(
          _LyricLine(
            Duration(
              minutes: int.parse(m.group(1)!),
              seconds: int.parse(m.group(2)!),
              milliseconds: ms,
            ),
            text,
          ),
        );
      }
    } else {
      plain.add(_LyricLine(null, t));
    }
  }
  if (timed.length >= 2) {
    timed.sort((a, b) => a.time!.compareTo(b.time!));
    return timed;
  }
  return plain;
}

class _LyricsDrawer extends StatelessWidget {
  final Song song;

  const _LyricsDrawer({required this.song});

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    return _DrawerShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _drawerHeader(context, title: 'Lyrics'),
          Flexible(
            child: FutureBuilder<String?>(
              future: MediaLibrary.lyrics(song),
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 56),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: theme.playingColor,
                      ),
                    ),
                  );
                }
                final raw = snapshot.data;
                if (raw == null || raw.trim().isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(32, 40, 32, 48),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.lyrics_outlined,
                          size: 44,
                          color: theme.subtitleColor,
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '暂无歌词',
                          style: TextStyle(
                            fontFamily: theme.fontFamily,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: theme.titleColor,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '这首歌没有内嵌歌词',
                          style: TextStyle(
                            fontFamily: theme.fontFamily,
                            fontSize: 13,
                            color: theme.subtitleColor,
                          ),
                        ),
                      ],
                    ),
                  );
                }
                return _LyricsLines(lines: _parseLyrics(raw));
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _LyricsLines extends StatelessWidget {
  final List<_LyricLine> lines;

  const _LyricsLines({required this.lines});

  TextStyle _style(bool current) {
    return TextStyle(
      fontFamily: 'Arimo',
      fontSize: 20,
      height: 1.35,
      letterSpacing: -0.3,
      color: current ? const Color(0xFFFFFFFF) : const Color(0xFF555555),
    );
  }

  @override
  Widget build(BuildContext context) {
    final timed = lines.any((l) => l.time != null);
    const padding = EdgeInsets.fromLTRB(20, 8, 20, 28);
    const gap = 16.0;

    Widget list(int currentIdx) {
      return ListView.builder(
        shrinkWrap: true,
        padding: padding,
        itemCount: lines.length,
        itemBuilder: (context, i) {
          final isCurrent = timed ? i == currentIdx : true;
          return Padding(
            padding: EdgeInsets.only(bottom: i == lines.length - 1 ? 0 : gap),
            child: AnimatedDefaultTextStyle(
              duration: juiceDur(context, 200),
              style: _style(isCurrent),
              child: Text(lines[i].text),
            ),
          );
        },
      );
    }

    if (!timed) return list(-1);
    return StreamBuilder<Duration>(
      stream: controller.player.positionStream,
      initialData: controller.player.position,
      builder: (context, snapshot) {
        final pos = snapshot.data ?? Duration.zero;
        var idx = -1;
        for (var i = 0; i < lines.length; i++) {
          final t = lines[i].time;
          if (t == null || t > pos) break;
          idx = i;
        }
        return list(idx);
      },
    );
  }
}


// ---------------------------------------------------------------------------
// Player page menu (v2.0.4): the top-right three-dot button on the player
// page opens this sheet with two entries — 睡眠定时 (sleep timer; state
// lives in PlayerController, so it survives page pops) and 歌曲信息
// (song info). Sub-views swap in place inside the one sheet. Same drawer
// skin as the lyrics / up-next sheets above.
// ---------------------------------------------------------------------------

void openPlayerMenu(BuildContext context, Song song) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => _PlayerMenuSheet(song: song),
  );
}

enum _MenuView { root, timer, info }

class _PlayerMenuSheet extends StatefulWidget {
  final Song song;

  const _PlayerMenuSheet({required this.song});

  @override
  State<_PlayerMenuSheet> createState() => _PlayerMenuSheetState();
}

class _PlayerMenuSheetState extends State<_PlayerMenuSheet> {
  _MenuView _view = _MenuView.root;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Tick once a second so the sleep-timer countdown labels stay live
    // while the sheet is open.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _DrawerShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _drawerHeader(
            context,
            title: switch (_view) {
              _MenuView.root => 'Menu',
              _MenuView.timer => 'Sleep Timer',
              _MenuView.info => 'Song Info',
            },
          ),
          switch (_view) {
            _MenuView.root => _rootView(),
            _MenuView.timer => _timerView(),
            _MenuView.info => _infoView(),
          },
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  // --- Root: the two entries ---------------------------------------------

  Widget _rootView() {
    final remaining = controller.sleepTimeRemaining;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _menuRow(
          icon: Icons.timer_outlined,
          label: '睡眠定时',
          trailing:
              remaining == null ? '关闭' : '还剩 ${formatDuration(remaining)}',
          onTap: () => setState(() => _view = _MenuView.timer),
        ),
        _menuRow(
          icon: Icons.info_outline,
          label: '歌曲信息',
          onTap: () => setState(() => _view = _MenuView.info),
        ),
      ],
    );
  }

  Widget _menuRow({
    required IconData icon,
    required String label,
    String? trailing,
    required VoidCallback onTap,
  }) {
    final theme = JuiceTheme.current;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Row(
          children: [
            Icon(icon, size: 20, color: const Color(0xFFEEEEEE)),
            const SizedBox(width: 14),
            Text(
              label,
              style: TextStyle(
                fontFamily: theme.fontFamily,
                fontSize: 15,
                color: const Color(0xFFEEEEEE),
              ),
            ),
            const Spacer(),
            if (trailing != null)
              Text(
                trailing,
                style: TextStyle(
                  fontFamily: theme.monoFamily,
                  fontSize: 11,
                  color: const Color(0xFF858585),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // --- Sleep timer options -------------------------------------------------

  Widget _timerView() {
    final theme = JuiceTheme.current;
    final remaining = controller.sleepTimeRemaining;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (remaining != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '还剩 ${formatDuration(remaining)} 后暂停播放',
                style: TextStyle(
                  fontFamily: theme.monoFamily,
                  fontSize: 11,
                  color: const Color(0xFF858585),
                ),
              ),
            ),
          ),
        _timerOption(label: '关闭', value: null),
        _timerOption(label: '15 分钟', value: const Duration(minutes: 15)),
        _timerOption(label: '30 分钟', value: const Duration(minutes: 30)),
        _timerOption(label: '60 分钟', value: const Duration(minutes: 60)),
        _backRow(),
      ],
    );
  }

  Widget _timerOption({required String label, required Duration? value}) {
    final theme = JuiceTheme.current;
    final selected = controller.sleepTimerDuration == value;
    return InkWell(
      onTap: () {
        controller.setSleepTimer(value);
        Navigator.of(context).pop();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(
                fontFamily: theme.fontFamily,
                fontSize: 15,
                color: const Color(0xFFEEEEEE),
              ),
            ),
            const Spacer(),
            if (selected)
              const Icon(
                Icons.check,
                size: 18,
                color: Color(0xFFE00000),
              ),
          ],
        ),
      ),
    );
  }

  // --- Song info -------------------------------------------------------------

  Widget _infoView() {
    final song = widget.song;
    final format = song.formatLabel.isNotEmpty
        ? song.formatLabel
        : (song.mimeType.isNotEmpty ? song.mimeType : '未知');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _infoRow(label: '标题', value: song.title),
        _infoRow(label: '歌手', value: song.artist),
        _infoRow(label: '专辑', value: song.album),
        _infoRow(label: '格式', value: format),
        _infoRow(label: '时长', value: formatDuration(song.duration)),
        if (song.path.isNotEmpty)
          _infoRow(label: '文件路径', value: song.path, mono: true),
        _backRow(),
      ],
    );
  }

  Widget _infoRow({
    required String label,
    required String value,
    bool mono = false,
  }) {
    final theme = JuiceTheme.current;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: TextStyle(
                fontFamily: theme.fontFamily,
                fontSize: 13,
                color: const Color(0xFF858585),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: mono ? 3 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: mono ? theme.monoFamily : theme.fontFamily,
                fontSize: mono ? 11 : 14,
                height: 1.35,
                color: const Color(0xFFEEEEEE),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _backRow() {
    final theme = JuiceTheme.current;
    return InkWell(
      onTap: () => setState(() => _view = _MenuView.root),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            const Icon(
              Icons.arrow_back,
              size: 18,
              color: Color(0xFF858585),
            ),
            const SizedBox(width: 10),
            Text(
              '返回',
              style: TextStyle(
                fontFamily: theme.fontFamily,
                fontSize: 14,
                color: const Color(0xFF858585),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


// ---------------------------------------------------------------------------
// App
// ---------------------------------------------------------------------------

// Material 3's official Android page transition (fade forwards).
const _androidTransitions = PageTransitionsTheme(
  builders: <TargetPlatform, PageTransitionsBuilder>{
    TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
  },
);

class MusicApp extends StatelessWidget {
  const MusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFFE00000); // Juice vibe red
    return MaterialApp(
      title: 'Kira',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
        fontFamily: 'Arimo',
        pageTransitionsTheme: _androidTransitions,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
        fontFamily: 'Arimo',
        pageTransitionsTheme: _androidTransitions,
      ),
      themeMode: ThemeMode.system,
      home: const HomePage(),
    );
  }
}

enum _LoadState { loading, noPermission, ready }

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  _LoadState _state = _LoadState.loading;
  bool _refreshing = false;
  List<Song> _songs = const [];
  int? _currentIndex;
  StreamSubscription<int?>? _indexSub;

  final ScrollController _scrollController = ScrollController();

  // Fixed bottom tab bar (Juice library A): 0 Library / 1 Artists /
  // 2 Genres / 3 Albums. _group is the drilled-into group name on the
  // grouped tabs (null = group list).
  int _tab = 0;
  String? _group;

  static const _tabTitles = ['LIBRARY', 'ARTISTS', 'GENRES', 'ALBUMS'];

  // Library search (Juice library designs): live filter by title/artist.
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  List<Song>? _filtered;

  // Search focus state drives Juice library B's focus styling (vibe).
  final FocusNode _searchFocus = FocusNode();
  bool _searchFocused = false;

  void _onSearchFocus() {
    if (mounted) setState(() => _searchFocused = _searchFocus.hasFocus);
  }

  List<Song> get _displaySongs => _filtered ?? _songs;

  @override
  void initState() {
    super.initState();
    _indexSub = controller.player.currentIndexStream.listen((i) {
      if (mounted) setState(() => _currentIndex = i);
    });
    _searchFocus.addListener(_onSearchFocus);
    _load();
  }

  @override
  void dispose() {
    _indexSub?.cancel();
    _scrollController.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _applyQuery(String value) {
    setState(() {
      _query = value;
      final q = value.trim().toLowerCase();
      _filtered = q.isEmpty
          ? null
          : _songs
              .where(
                (s) =>
                    s.title.toLowerCase().contains(q) ||
                    s.artist.toLowerCase().contains(q),
              )
              .toList();
    });
  }

  Future<void> _load() async {
    setState(() => _state = _LoadState.loading);
    var granted = await MediaLibrary.hasPermission();
    if (!granted) {
      granted = await MediaLibrary.requestPermission();
    }
    if (!mounted) return;
    if (!granted) {
      setState(() => _state = _LoadState.noPermission);
      return;
    }
    try {
      final songs = await MediaLibrary.querySongs();
      if (!mounted) return;
      setState(() {
        _songs = songs;
        _state = _LoadState.ready;
      });
      if (_query.isNotEmpty) _applyQuery(_query);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _songs = const [];
        _state = _LoadState.ready;
      });
    }
  }

  /// Manual re-scan from the AppBar refresh button. Unlike [_load] this
  /// keeps the current list on screen (no full loading-state flip, so the
  /// tab bar / mini bar stay put) and preserves tab/group/search state.
  /// The button icon spins while the query runs, with a minimum visible
  /// duration: a local MediaStore query can finish inside a single frame,
  /// which made the old wiring (flip to the loading state and back) feel
  /// completely dead. A brief SnackBar confirms the new track count; a
  /// failed query keeps the old list instead of wiping it.
  Future<void> _refresh() async {
    if (_refreshing || _state != _LoadState.ready) return;
    setState(() => _refreshing = true);
    final stopwatch = Stopwatch()..start();
    try {
      final songs = await MediaLibrary.querySongs();
      if (!mounted) return;
      setState(() => _songs = songs);
      if (_query.isNotEmpty) _applyQuery(_query);
      const minSpin = Duration(milliseconds: 600);
      if (stopwatch.elapsed < minSpin) {
        await Future<void>.delayed(minSpin - stopwatch.elapsed);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已重新扫描，共 ${_songs.length} 首'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('重新扫描失败，请重试'),
          duration: Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  bool _isCurrent(Song song, List<Song> list) {
    return controller.queue.isNotEmpty &&
        _currentIndex != null &&
        _currentIndex! >= 0 &&
        _currentIndex! < controller.queue.length &&
        controller.queue[_currentIndex!].id == song.id &&
        identical(controller.queue, list);
  }

  String _countLabel() {
    switch (_tab) {
      case 1:
        return '${_songs.map((s) => s.artist).toSet().length} ARTISTS';
      case 2:
        return '${_songs.map((s) => s.genre).toSet().length} GENRES';
      case 3:
        return '${_songs.map((s) => s.album).toSet().length} ALBUMS';
      default:
        return '${_songs.length} TRACKS';
    }
  }

  Future<void> _playAt(int index, [List<Song>? songs]) async {
    try {
      await controller.playQueue(songs ?? _displaySongs, index);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('无法播放这个文件：$e')),
      );
    }
  }

  /// Search field from the Juice library designs (h44; #1B1B1B face,
  /// #242424 border, radius 6). Follows library B:
  /// on focus the surface shifts to #242424 and the border lightens to
  /// #3A3A3A. Live-filters by title/artist.
  Widget _searchBar() {
    final theme = JuiceTheme.current;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          color: _searchFocused
              ? const Color(0xFF242424)
              : const Color(0xFF1B1B1B),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: _searchFocused
                ? const Color(0xFF3A3A3A)
                : const Color(0xFF242424),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Icon(Icons.search, size: 20, color: theme.subtitleColor),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                focusNode: _searchFocus,
                onChanged: _applyQuery,
                style: TextStyle(
                  fontFamily: theme.fontFamily,
                  fontSize: 14,
                  color: theme.titleColor,
                ),
                decoration: InputDecoration.collapsed(
                  hintText: '搜索歌曲 / 歌手',
                  hintStyle: TextStyle(
                    fontFamily: theme.monoFamily,
                    fontSize: 12,
                    color: theme.subtitleColor,
                  ),
                ),
              ),
            ),
            if (_query.isNotEmpty)
              IconButton(
                icon: Icon(Icons.close, size: 18, color: theme.subtitleColor),
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 32, height: 32),
                onPressed: () {
                  _searchCtrl.clear();
                  _applyQuery('');
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    return Scaffold(
      backgroundColor: theme.listBackground,
      appBar: AppBar(
        backgroundColor: theme.listBackground,
        foregroundColor: theme.titleColor,
        elevation: 0,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _BrandMark(size: 18),
            const SizedBox(width: 10),
            Text(
              _tabTitles[_tab],
              style: const TextStyle(
                fontFamily: 'Roboto Mono',
                fontSize: 14,
                fontWeight: FontWeight.w500,
                letterSpacing: 2,
              ),
            ),
          ],
        ),
        actions: [
          if (_state == _LoadState.ready)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Text(
                  _countLabel(),
                  style: const TextStyle(
                    fontFamily: 'Roboto Mono',
                    fontSize: 10,
                    letterSpacing: 1,
                    color: Color(0xFF858585),
                  ),
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsPage()),
              );
              if (mounted) setState(() {});
            },
          ),
          IconButton(
            icon: _refreshing
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.playingColor,
                    ),
                  )
                : const Icon(Icons.refresh),
            tooltip: '重新扫描',
            onPressed: _refreshing ? null : _refresh,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_state == _LoadState.ready && _tab == 0) _searchBar(),
          Expanded(child: _tabBody()),
        ],
      ),
      // The A-dock mini bar sits directly above the fixed tab bar; it
      // hides itself when nothing is playing.
      bottomNavigationBar: _state == _LoadState.ready
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MiniPlayerBar(),
                _tabBar(),
              ],
            )
          : null,
    );
  }

  Widget _tabBody() {
    if (_state != _LoadState.ready) return _buildBody();
    switch (_tab) {
      case 1:
        return _groupTab((s) => s.artist, '暂无歌手信息');
      case 2:
        return _groupTab((s) => s.genre, '暂无流派信息');
      case 3:
        return _groupTab((s) => s.album, '暂无专辑信息');
      default:
        return _buildBody();
    }
  }

  /// Fixed bottom tab bar from Juice library A: 4 tabs, h52, Roboto Mono
  /// 9px uppercase labels; inactive #858585, active white label + red icon.
  Widget _tabBar() {
    final theme = JuiceTheme.current;
    Widget tab(int index, IconData icon, String label) {
      final active = _tab == index;
      return Expanded(
        child: InkWell(
          onTap: () => setState(() {
            _tab = index;
            _group = null;
          }),
          child: SizedBox(
            height: 52,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: active
                      ? const Color(0xFFE00000)
                      : theme.subtitleColor,
                ),
                const SizedBox(height: 3),
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: theme.monoFamily,
                    fontSize: 9,
                    letterSpacing: 0.5,
                    color: active
                        ? const Color(0xFFEEEEEE)
                        : theme.subtitleColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF1B1B1B),
        border: Border(top: BorderSide(color: Color(0xFF242424))),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            tab(0, Icons.library_music, 'LIBRARY'),
            tab(1, Icons.person_outline, 'ARTISTS'),
            tab(2, Icons.category_outlined, 'GENRES'),
            tab(3, Icons.album_outlined, 'ALBUMS'),
          ],
        ),
      ),
    );
  }

  /// Grouped tab (Artists / Genres / Albums): a simple two-level view —
  /// group rows first (name + track count); tapping one lists its songs
  /// with the standard vibe rows, and playing from there queues the group.
  Widget _groupTab(String Function(Song) keyOf, String emptyText) {
    final group = _group;
    if (group != null) {
      final songs = _songs.where((s) => keyOf(s) == group).toList();
      return Column(
        children: [
          _groupHeader(group, songs.length),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 12),
              itemCount: songs.length,
              itemBuilder: (context, index) {
                final song = songs[index];
                return _VibeSongRow(
                  song: song,
                  isCurrent: _isCurrent(song, songs),
                  onTap: () => _playAt(index, songs),
                );
              },
            ),
          ),
        ],
      );
    }
    final counts = <String, int>{};
    for (final song in _songs) {
      counts.update(keyOf(song), (v) => v + 1, ifAbsent: () => 1);
    }
    final names = counts.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (names.isEmpty) {
      return Center(
        child: Text(
          emptyText,
          style: TextStyle(
            fontFamily: JuiceTheme.current.fontFamily,
            color: JuiceTheme.current.titleColor,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: names.length,
      itemBuilder: (context, index) {
        final name = names[index];
        return _groupRow(name, counts[name]!, () {
          setState(() => _group = name);
        });
      },
    );
  }

  Widget _groupHeader(String name, int count) {
    final theme = JuiceTheme.current;
    return Container(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF1E1E1E))),
      ),
      child: Row(
        children: [
          IconButton(
            icon: Icon(Icons.arrow_back, size: 22, color: theme.titleColor),
            onPressed: () => setState(() => _group = null),
          ),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: theme.fontFamily,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: theme.titleColor,
              ),
            ),
          ),
          Text(
            '$count TRACKS',
            style: TextStyle(
              fontFamily: theme.monoFamily,
              fontSize: 10,
              letterSpacing: 1,
              color: theme.subtitleColor,
            ),
          ),
          const SizedBox(width: 16),
        ],
      ),
    );
  }

  Widget _groupRow(String name, int count, VoidCallback onTap) {
    final theme = JuiceTheme.current;
    return InkWell(
      onTap: onTap,
      highlightColor: const Color(0xFF212121),
      splashColor: const Color(0xFF212121),
      child: Container(
        constraints: const BoxConstraints(minHeight: 58),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        decoration: BoxDecoration(
          border:
              const Border(bottom: BorderSide(color: Color(0xFF1E1E1E))),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: theme.fontFamily,
                  fontSize: 14,
                  color: theme.titleColor,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '$count',
              style: TextStyle(
                fontFamily: theme.monoFamily,
                fontSize: 11,
                color: theme.subtitleColor,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: theme.subtitleColor),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    switch (_state) {
      case _LoadState.loading:
        return Center(
          child: CircularProgressIndicator(color: JuiceTheme.current.playingColor),
        );
      case _LoadState.noPermission:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.library_music_outlined,
                  size: 72,
                  color: JuiceTheme.current.playingColor,
                ),
                const SizedBox(height: 16),
                Text(
                  '需要读取本机音乐文件的权限，才能列出并播放你手机里的歌曲。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: JuiceTheme.current.titleColor),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _load,
                  child: const Text('授予权限'),
                ),
              ],
            ),
          ),
        );
      case _LoadState.ready:
        if (_songs.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.music_off_outlined,
                    size: 72,
                    color: JuiceTheme.current.playingColor,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '没有在本机找到音乐文件',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: JuiceTheme.current.titleColor),
                  ),
                  const SizedBox(height: 24),
                  FilledButton.tonal(
                    onPressed: _load,
                    child: const Text('重新扫描'),
                  ),
                ],
              ),
            ),
          );
        }
        final display = _displaySongs;
        final listTheme = JuiceTheme.current;
        if (display.isEmpty) {
          return Center(
            child: Text(
              '没有找到匹配的歌曲',
              style: TextStyle(
                fontFamily: listTheme.fontFamily,
                color: listTheme.titleColor,
              ),
            ),
          );
        }
        return ListView.builder(
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(
            0,
            2,
            0,
            12,
          ),
          itemCount: display.length,
          itemBuilder: (context, index) {
            final song = display[index];
            return _VibeSongRow(
              song: song,
              isCurrent: _isCurrent(song, display),
              onTap: () => _playAt(index),
            );
          },
        );
    }
  }
}

/// Vibe library row (Juice library variant A): a flat divider row —
/// 38px thumb (radius 5), 14px title, Roboto Mono 11 artist/duration,
/// 1px #1E1E1E bottom divider; the playing row gets a #191919 face, a
/// bold white title and the red mini equalizer in place of the duration.

class _VibeSongRow extends StatelessWidget {
  final Song song;
  final bool isCurrent;
  final VoidCallback onTap;

  const _VibeSongRow({
    required this.song,
    required this.isCurrent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Row radii and the hairline divider are fixed at Juice library A's
    // values (both toggles dropped by Duan in v2.0.2).
    final row = InkWell(
      onTap: onTap,
      highlightColor: const Color(0xFF212121),
      splashColor: const Color(0xFF212121),
      child: Container(
        constraints: const BoxConstraints(minHeight: 58),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        decoration: BoxDecoration(
          color: isCurrent
              ? const Color(0xFF191919)
              : Colors.transparent,
          border:
              const Border(bottom: BorderSide(color: Color(0xFF1E1E1E))),
        ),
        child: Row(
          children: [
            ArtworkView(song: song, size: 38, radius: 5),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Arimo',
                      fontSize: 14,
                      fontWeight:
                          isCurrent ? FontWeight.w700 : FontWeight.w400,
                      color: const Color(0xFFEEEEEE),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Roboto Mono',
                      fontSize: 11,
                      color: Color(0xFF858585),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (isCurrent)
              const _MiniEqualizer()
            else
              Text(
                formatDuration(song.duration),
                style: const TextStyle(
                  fontFamily: 'Roboto Mono',
                  fontSize: 11,
                  color: Color(0xFF858585),
                ),
              ),
          ],
        ),
      ),
    );
    return row;
  }
}

class ArtworkView extends StatelessWidget {
  final Song song;
  final double size;
  final double radius;

  const ArtworkView({
    super.key,
    required this.song,
    required this.size,
    required this.radius,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: FutureBuilder<Uint8List?>(
          future: MediaLibrary.artwork(song),
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            if (bytes != null && bytes.isNotEmpty) {
              return Image.memory(bytes, fit: BoxFit.cover);
            }
            return Container(
              color: scheme.surfaceContainerHighest,
              child: Icon(
                Icons.music_note,
                size: size * 0.5,
                color: scheme.onSurfaceVariant,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _MiniPlayButton extends StatelessWidget {
  final double size;
  final Color background;
  final Color foreground;

  const _MiniPlayButton({
    required this.size,
    required this.background,
    required this.foreground,
  });

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<PlayerState>(
      stream: player.playerStateStream,
      builder: (context, snapshot) {
        final state = snapshot.data;
        final playing = state?.playing ?? false;
        final processing = state?.processingState ?? ProcessingState.idle;
        final content = SizedBox(
          width: size,
          height: size,
          child: processing == ProcessingState.loading
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: foreground,
                  ),
                )
              : Icon(
                  playing ? Icons.pause : Icons.play_arrow,
                  color: foreground,
                  size: size * 0.58,
                ),
        );
        Future<void> onTap() async {
          if (processing == ProcessingState.completed) {
            await player.seek(Duration.zero);
          }
          if (playing) {
            await player.pause();
          } else {
            await player.play();
          }
        }
        return Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: content,
          ),
        );
      },
    );
  }
}

Widget _miniTextColumn(Song song, Color titleColor, Color artistColor) {
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        song.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: titleColor,
        ),
      ),
      const SizedBox(height: 1),
      Text(
        song.artist,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: artistColor),
      ),
    ],
  );
}

/// The mini player: Juice library A's full-width docked bar (h54,
/// #1B1B1B face) sitting directly above the tab bar — 34px thumbnail,
/// 32px red play circle with a white icon, and the 1.5px red progress
/// line along its TOP edge. Tapping it expands into the full player
/// page (OpenContainer morph).
class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({super.key});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, snapshot) {
        final song = controller.currentSong;
        if (song == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;

        Widget progressLine() {
          return StreamBuilder<Duration>(
            stream: player.positionStream,
            initialData: player.position,
            builder: (context, snap) {
              final dur = player.duration ?? Duration.zero;
              final pos = snap.data ?? Duration.zero;
              final f = dur.inMilliseconds > 0
                  ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
                  : 0.0;
              return Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: f,
                  child: Container(
                    height: 1.5,
                    color: const Color(0xFFE00000),
                  ),
                ),
              );
            },
          );
        }

        return OpenContainer(
          transitionType: ContainerTransitionType.fade,
          transitionDuration: juiceDur(context, 450),
          closedElevation: 0,
          closedColor: Colors.transparent,
          openColor: scheme.surface,
          closedShape: const RoundedRectangleBorder(),
          tappable: false,
          openBuilder: (context, _) => const PlayerPage(),
          closedBuilder: (context, open) => Container(
            color: const Color(0xFF1B1B1B),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                progressLine(),
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: open,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          ArtworkView(song: song, size: 34, radius: 5),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _miniTextColumn(
                              song,
                              const Color(0xFFEEEEEE),
                              const Color(0xFF858585),
                            ),
                          ),
                          _MiniPlayButton(
                            size: 32,
                            background: Color(0xFFE00000),
                            foreground: Color(0xFFEEEEEE),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.skip_next,
                              color: Color(0xFFEEEEEE),
                            ),
                            onPressed: () => player.seekToNext(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    final scheme = Theme.of(context).colorScheme;
    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: scheme.primary,
            ),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: [
          header('动效'),
          SwitchListTile(
            title: const Text('动效'),
            subtitle: const Text('界面动画与过渡（同时遵循系统减弱动效设置）'),
            value: AppSettings.motionEnabled,
            onChanged: (v) async {
              await AppSettings.setMotionEnabled(v);
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 12),
          ListTile(
            leading: Icon(Icons.info_outline, color: theme.subtitleColor),
            title: Text(
              '界面设计：Juice-1「All About the Vibe」',
              style: TextStyle(fontSize: 13, color: theme.subtitleColor),
            ),
          ),
        ],
      ),
    );
  }
}

const _juiceCurve = Cubic(0.22, 1.0, 0.36, 1.0);

class _BrandMark extends StatelessWidget {
  final double size;

  const _BrandMark({required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: const Color(0xFFE00000),
          width: size * 0.13,
        ),
      ),
      child: Center(
        child: Container(
          width: size * 0.34,
          height: size * 0.34,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0xFFE00000),
          ),
        ),
      ),
    );
  }
}

/// vibe's red mini equalizer: 4 bars that dance only while playing
/// (periods .9/.65/1.05/.75s, heights 4→15→7px); paused they freeze at
/// 3px and fade to 45% opacity.

class _MiniEqualizer extends StatefulWidget {
  const _MiniEqualizer();

  @override
  State<_MiniEqualizer> createState() => _MiniEqualizerState();
}

class _MiniEqualizerState extends State<_MiniEqualizer>
    with SingleTickerProviderStateMixin {
  static const _periods = [0.9, 0.65, 1.05, 0.75];
  static const _delays = [0.0, 0.15, 0.3, 0.1];

  late final AnimationController _ctrl;
  StreamSubscription<PlayerState>? _sub;
  bool _playing = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4200),
    );
    _playing = controller.player.playing;
    if (_playing && AppSettings.motionEnabled) _ctrl.repeat();
    _sub = controller.player.playerStateStream.listen((s) {
      if (!mounted) return;
      setState(() => _playing = s.playing);
      if (s.playing && AppSettings.motionEnabled) {
        _ctrl.repeat();
      } else {
        _ctrl.stop();
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  static const _stillHeights = [9.0, 13.0, 7.0, 11.0];

  double _barHeight(int i, bool motion) {
    if (!_playing) return 3;
    if (!motion) return _stillHeights[i];
    final t = _ctrl.value * 4.2;
    final phase = ((t + _delays[i]) / _periods[i]) % 1.0;
    if (phase < 0.5) {
      return 4 + 11 * Curves.easeInOut.transform(phase * 2);
    }
    return 15 - 8 * Curves.easeInOut.transform((phase - 0.5) * 2);
  }

  @override
  Widget build(BuildContext context) {
    final motion = juiceMotionOn(context);
    return AnimatedOpacity(
      opacity: _playing ? 1 : 0.45,
      duration: juiceDur(context, 200),
      child: SizedBox(
        height: 16,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) => Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < 4; i++)
                Padding(
                  padding: EdgeInsets.only(right: i < 3 ? 2.5 : 0),
                  child: Container(
                    width: 2.5,
                    height: _barHeight(i, motion),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE00000),
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Press feedback from the designs: scale to [scale] while pressed.

class _ScaleOnPress extends StatefulWidget {
  final double scale;
  final VoidCallback onTap;
  final Widget child;

  const _ScaleOnPress({
    required this.scale,
    required this.onTap,
    required this.child,
  });

  @override
  State<_ScaleOnPress> createState() => _ScaleOnPressState();
}

class _ScaleOnPressState extends State<_ScaleOnPress> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) {
        setState(() => _down = false);
        widget.onTap();
      },
      onTapCancel: () => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: juiceDur(context, 120),
        child: widget.child,
      ),
    );
  }
}

/// Round transport button (vibe's prev/next: 50px #292929 circles).

class _TransportCircle extends StatefulWidget {
  final double size;
  final Color bg;
  final IconData icon;
  final Color iconColor;
  final double iconSize;
  final VoidCallback onPressed;

  const _TransportCircle({
    required this.size,
    required this.bg,
    required this.icon,
    required this.iconColor,
    required this.iconSize,
    required this.onPressed,
  });

  @override
  State<_TransportCircle> createState() => _TransportCircleState();
}

class _TransportCircleState extends State<_TransportCircle> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) {
        setState(() => _down = false);
        widget.onPressed();
      },
      onTapCancel: () => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? 0.92 : 1,
        duration: juiceDur(context, 120),
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: widget.bg),
          child: Icon(
            widget.icon,
            color: widget.iconColor,
            size: widget.iconSize,
          ),
        ),
      ),
    );
  }
}

/// Shuffle/repeat button with the designs' active dot underneath
/// (vibe: red dot; window: white square dot; nightdrive: purple dot).

class _DotIconButton extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color idleColor;
  final Color activeColor;
  final Color dotColor;
  final bool squareDot;
  final double size;
  final VoidCallback onPressed;

  const _DotIconButton({
    required this.icon,
    required this.active,
    required this.idleColor,
    required this.activeColor,
    required this.dotColor,
    required this.squareDot,
    required this.size,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size + 8,
      child: Column(
        children: [
          IconButton(
            icon: Icon(icon),
            iconSize: 22,
            color: active ? activeColor : idleColor,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(width: size, height: size),
            onPressed: onPressed,
          ),
          const SizedBox(height: 2),
          Container(
            width: 4,
            height: 4,
            decoration: BoxDecoration(
              color: active ? dotColor : Colors.transparent,
              shape: squareDot ? BoxShape.rectangle : BoxShape.circle,
            ),
          ),
        ],
      ),
    );
  }
}

/// The main play/pause button: vibe's 68px #292929 circle, press scale
/// 0.92 (140ms), icon crossfades on play-state changes.

class _JuicePlayButton extends StatefulWidget {
  final double size;
  final Color bg;
  final Color iconColor;
  final double iconSize;

  const _JuicePlayButton({
    required this.size,
    required this.bg,
    required this.iconColor,
    required this.iconSize,
  });

  @override
  State<_JuicePlayButton> createState() => _JuicePlayButtonState();
}

class _JuicePlayButtonState extends State<_JuicePlayButton> {
  bool _down = false;
  bool _playing = false;
  ProcessingState _processing = ProcessingState.idle;

  Future<void> _toggle() async {
    final player = controller.player;
    if (_processing == ProcessingState.completed) {
      await player.seek(Duration.zero);
    }
    if (_playing) {
      await player.pause();
    } else {
      await player.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<PlayerState>(
      stream: player.playerStateStream,
      builder: (context, snapshot) {
        final state = snapshot.data;
        _playing = state?.playing ?? false;
        _processing = state?.processingState ?? ProcessingState.idle;
        final loading = _processing == ProcessingState.loading;
        final content = SizedBox(
          width: widget.size,
          height: widget.size,
          child: loading
              ? Padding(
                  padding: EdgeInsets.all(widget.size * 0.3),
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: widget.iconColor,
                  ),
                )
              : AnimatedSwitcher(
                  duration: juiceDur(context, 200),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(scale: animation, child: child),
                  ),
                  child: Icon(
                    _playing ? Icons.pause : Icons.play_arrow,
                    key: ValueKey<bool>(_playing),
                    color: widget.iconColor,
                    size: widget.iconSize,
                  ),
                ),
        );
        return GestureDetector(
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) {
            setState(() => _down = false);
            _toggle();
          },
          onTapCancel: () => setState(() => _down = false),
          child: AnimatedScale(
            scale: _down ? 0.92 : 1,
            duration: juiceDur(context, 140),
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: widget.bg,
                shape: BoxShape.circle,
              ),
              child: content,
            ),
          ),
        );
      },
    );
  }
}

class _CoverCard extends StatelessWidget {
  final Song song;

  const _CoverCard({super.key, required this.song});

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    return AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF1E1E1E),
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.55),
              blurRadius: 44,
              offset: const Offset(0, 22),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: FutureBuilder<Uint8List?>(
            future: MediaLibrary.artwork(song),
            builder: (context, snapshot) {
              final bytes = snapshot.data;
              if (bytes != null && bytes.isNotEmpty) {
                return Image.memory(bytes, fit: BoxFit.cover);
              }
              return Container(
                color: const Color(0xFF1E1E1E),
                child: Icon(
                  Icons.music_note,
                  size: 96,
                  color: theme.subtitleColor,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class PlayerPage extends StatelessWidget {
  const PlayerPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    return Scaffold(
      backgroundColor: theme.playerBackground,
      body: StreamBuilder<int?>(
        stream: controller.player.currentIndexStream,
        builder: (context, snapshot) {
          final song = controller.currentSong;
          if (song == null) {
            return SafeArea(
              child: Center(
                child: Text(
                  '没有正在播放的歌曲',
                  style: TextStyle(
                    fontFamily: theme.fontFamily,
                    color: theme.subtitleColor,
                  ),
                ),
              ),
            );
          }
          return SafeArea(child: _PlayerBody(song: song));
        },
      ),
    );
  }
}

class _PlayerBody extends StatefulWidget {
  final Song song;

  const _PlayerBody({required this.song});

  @override
  State<_PlayerBody> createState() => _PlayerBodyState();
}

class _PlayerBodyState extends State<_PlayerBody>
    with SingleTickerProviderStateMixin {
  // Drag-down-to-dismiss (v2.0.3): pulling down on the artwork or on
  // the empty area above the bottom toolbar drags the whole page along
  // with the finger; releasing past [_dismissDistance] (or with a
  // downward fling past [_dismissVelocity]) slides the page the rest
  // of the way off and pops back to the library, anything less springs
  // back into place. With motion off there is no follow-finger — a
  // decisive pull just pops. The drag zones deliberately cover only
  // non-interactive areas, so the seek bar, the transport buttons and
  // the chevron never compete with the gesture; and popping the route
  // never touches the global player, so playback continues
  // uninterrupted on the home mini bar.
  static const double _dismissDistance = 120;
  static const double _dismissVelocity = 700;

  double _dragOffset = 0;
  double _dragAccum = 0;
  bool _popped = false;

  late final AnimationController _settle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  Animation<double>? _settleAnim;
  int _settleGen = 0;

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  void _settleListener() {
    final anim = _settleAnim;
    if (anim == null || !mounted) return;
    setState(() => _dragOffset = anim.value);
  }

  /// Animate [_dragOffset] to [target] on the juice curve;
  /// [onComplete] runs if this animation is the one that finishes.
  void _settleTo(double target, {VoidCallback? onComplete}) {
    final gen = ++_settleGen;
    _settleAnim?.removeListener(_settleListener);
    _settleAnim = Tween<double>(begin: _dragOffset, end: target).animate(
      CurvedAnimation(parent: _settle, curve: _juiceCurve),
    );
    _settleAnim!.addListener(_settleListener);
    void statusListener(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      _settle.removeStatusListener(statusListener);
      _settleAnim?.removeListener(_settleListener);
      if (gen == _settleGen && mounted) onComplete?.call();
    }

    _settle.addStatusListener(statusListener);
    _settle.forward(from: 0);
  }

  void _onDragStart(DragStartDetails _) {
    _settleGen++;
    _settle.stop();
    _dragAccum = _dragOffset;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final dy = details.primaryDelta ?? 0;
    if (dy == 0) return;
    _dragAccum = (_dragAccum + dy).clamp(0.0, double.infinity);
    if (juiceMotionOn(context) && _dragAccum != _dragOffset) {
      setState(() => _dragOffset = _dragAccum);
    }
  }

  void _onDragEnd(DragEndDetails details) {
    _finishDrag(details.primaryVelocity ?? 0);
  }

  void _onDragCancel() => _finishDrag(0);

  void _finishDrag(double velocity) {
    final motion = juiceMotionOn(context);
    final distance = motion ? _dragOffset : _dragAccum;
    final dismiss = distance > _dismissDistance || velocity > _dismissVelocity;
    _dragAccum = 0;
    if (!motion) {
      if (dismiss && !_popped) {
        _popped = true;
        Navigator.of(context).pop();
      }
      return;
    }
    if (dismiss) {
      final height = MediaQuery.of(context).size.height;
      _settleTo(
        height,
        onComplete: () {
          if (!_popped) {
            _popped = true;
            Navigator.of(context).pop();
          }
        },
      );
    } else if (_dragOffset > 0) {
      _settleTo(0);
    }
  }

  /// A vertical-drag zone for the dismiss gesture (see the note on the
  /// state fields): opaque, so empty areas still catch the drag.
  Widget _dragZone({required Widget child}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: _onDragStart,
      onVerticalDragUpdate: _onDragUpdate,
      onVerticalDragEnd: _onDragEnd,
      onVerticalDragCancel: _onDragCancel,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    return Transform.translate(
      offset: Offset(0, _dragOffset),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topBar(context, theme),
            const SizedBox(height: 14),
          StreamBuilder<PlayerState>(
            stream: controller.player.playerStateStream,
            builder: (context, snapshot) {
              final playing = snapshot.data?.playing ?? false;
              final motion = juiceMotionOn(context);
              return _dragZone(
                child: AnimatedScale(
                  scale: playing ? 1 : 0.94,
                  duration: motion
                      ? const Duration(milliseconds: 420)
                      : Duration.zero,
                  curve: _juiceCurve,
                  child: AnimatedSwitcher(
                    duration: motion
                        ? const Duration(milliseconds: 240)
                        : Duration.zero,
                    child: _CoverCard(
                      key: ValueKey<int>(widget.song.id),
                      song: widget.song,
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 24),
          _titleBlock(theme),
          const SizedBox(height: 18),
          const WaveformSeekBar(),
          const SizedBox(height: 20),
          _controlsRow(theme),
          Expanded(child: _dragZone(child: const SizedBox.expand())),
          _bottomToolbar(context, theme),
          const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context, JuiceTheme theme) {
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          IconButton(
            icon: Icon(
              Icons.keyboard_arrow_down,
              size: 28,
              color: theme.titleColor,
            ),
            onPressed: () => Navigator.of(context).pop(),
          ),
          const Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _BrandMark(size: 14),
                SizedBox(width: 8),
                Text(
                  'NOW PLAYING',
                  style: TextStyle(
                    fontFamily: 'Roboto Mono',
                    fontSize: 10,
                    letterSpacing: 1.2,
                    color: Color(0xFF858585),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(
              Icons.more_vert,
              size: 24,
              color: Color(0xFFEEEEEE),
            ),
            onPressed: () => openPlayerMenu(
              context,
              controller.currentSong ?? widget.song,
            ),
          ),
        ],
      ),
    );
  }

  Widget _titleBlock(JuiceTheme theme) {
    // Title/artist left, red mini equalizer right.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Arimo',
                  fontSize: 22,
                  height: 1.2,
                  letterSpacing: -0.4,
                  color: Color(0xFFEEEEEE),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                widget.song.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Arimo',
                  fontSize: 15,
                  color: Color(0xFF858585),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        const Padding(
          padding: EdgeInsets.only(bottom: 4),
          child: _MiniEqualizer(),
        ),
      ],
    );
  }

  Widget _controlsRow(JuiceTheme theme) {
    final player = controller.player;
    final shuffleButton = StreamBuilder<bool>(
      stream: player.shuffleModeEnabledStream,
      initialData: player.shuffleModeEnabled,
      builder: (context, snapshot) {
        final enabled = snapshot.data ?? false;
        return _DotIconButton(
          icon: Icons.shuffle,
          active: enabled,
          idleColor: const Color(0xFF858585),
          activeColor: Colors.white,
          dotColor: const Color(0xFFE00000),
          squareDot: false,
          size: 44,
          onPressed: () => player.setShuffleModeEnabled(!enabled),
        );
      },
    );
    final repeatButton = StreamBuilder<LoopMode>(
      stream: player.loopModeStream,
      initialData: player.loopMode,
      builder: (context, snapshot) {
        final mode = snapshot.data ?? LoopMode.off;
        return _DotIconButton(
          icon: mode == LoopMode.one ? Icons.repeat_one : Icons.repeat,
          active: mode != LoopMode.off,
          idleColor: const Color(0xFF858585),
          activeColor: Colors.white,
          dotColor: const Color(0xFFE00000),
          squareDot: false,
          size: 44,
          onPressed: () {
            final next = switch (mode) {
              LoopMode.off => LoopMode.all,
              LoopMode.all => LoopMode.one,
              LoopMode.one => LoopMode.off,
            };
            player.setLoopMode(next);
          },
        );
      },
    );
    final prevButton = _TransportCircle(
      size: 50,
      bg: const Color(0xFF292929),
      icon: Icons.skip_previous,
      iconColor: const Color(0xFFEEEEEE),
      iconSize: 26,
      onPressed: () => controller.smartPrevious(),
    );
    final nextButton = _TransportCircle(
      size: 50,
      bg: const Color(0xFF292929),
      icon: Icons.skip_next,
      iconColor: const Color(0xFFEEEEEE),
      iconSize: 26,
      onPressed: () => player.seekToNext(),
    );
    const playButton = _JuicePlayButton(
      size: 68,
      bg: Color(0xFF292929),
      iconColor: Color(0xFFEEEEEE),
      iconSize: 26,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [shuffleButton, prevButton, playButton, nextButton, repeatButton],
    );
  }

  Widget _bottomToolbar(BuildContext context, JuiceTheme theme) {
    // Two quiet mono tool buttons, Lyrics left / Up Next right.
    Widget tool(IconData icon, String label, VoidCallback onTap) {
      return _ScaleOnPress(
        scale: 0.96,
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(22)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: const Color(0xFF858585)),
              const SizedBox(width: 8),
              Text(
                label,
                style: const TextStyle(
                  fontFamily: 'Roboto Mono',
                  fontSize: 10,
                  letterSpacing: 1,
                  color: Color(0xFF858585),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        tool(Icons.chat_bubble_outline, 'LYRICS', () {
          openLyricsDrawer(context, widget.song);
        }),
        tool(Icons.format_list_bulleted, 'UP NEXT', () {
          openQueueDrawer(context);
        }),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Seek bars (v2.0.0, per JUICE_SPECS.md). All three share the drag/settle
// contract: the thumb follows the finger while dragging, the seek commits
// once on release, and after release the displayed position holds at the
// seek target until the position stream catches up.
// ---------------------------------------------------------------------------

/// vibe's signature seek: a #242424 capsule (h54, radius 30) holding the
/// elapsed / remaining times in Roboto Mono and exactly 27 waveform bars
/// in the design's own height sequence — played bars white, the rest
/// #444444 (120ms color transition).

class WaveformSeekBar extends StatefulWidget {
  const WaveformSeekBar({super.key});

  @override
  State<WaveformSeekBar> createState() => _WaveformSeekBarState();
}

class _WaveformSeekBarState extends State<WaveformSeekBar> {
  static const _heights = <double>[
    10, 16, 22, 14, 26, 18, 30, 24, 15, 28, 20, 32, 22, 16, 26, 30, 18, 24,
    14, 28, 20, 26, 16, 22, 14, 18, 12,
  ];

  Duration? _dragPos;
  Duration? _holdPos;
  StreamSubscription<int?>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = controller.player.currentIndexStream.listen((_) {
      _holdPos = null;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Duration _effective(Duration streamPos) {
    if (_dragPos != null) return _dragPos!;
    final hold = _holdPos;
    if (hold != null &&
        (streamPos - hold).abs() > const Duration(seconds: 1)) {
      return hold;
    }
    return streamPos;
  }

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      initialData: player.position,
      builder: (context, snapshot) {
        final duration = player.duration ?? Duration.zero;
        final streamPos = snapshot.data ?? Duration.zero;
        var display = _effective(streamPos);
        if (display > duration) display = duration;
        if (display < Duration.zero) display = Duration.zero;
        final progress = duration.inMilliseconds > 0
            ? (display.inMilliseconds / duration.inMilliseconds)
                .clamp(0.0, 1.0)
            : 0.0;
        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            void updateDrag(double dx) {
              if (duration.inMilliseconds <= 0 || width <= 0) return;
              final f = (dx / width).clamp(0.0, 1.0);
              setState(() => _dragPos = duration * f);
            }

            void commit() {
              final target = _dragPos;
              if (target == null) return;
              setState(() {
                _holdPos = target;
                _dragPos = null;
              });
              player.seek(target);
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (d) => updateDrag(d.localPosition.dx),
              onHorizontalDragUpdate: (d) => updateDrag(d.localPosition.dx),
              onHorizontalDragEnd: (_) => commit(),
              onTapDown: (d) => updateDrag(d.localPosition.dx),
              onTapUp: (_) => commit(),
              child: Container(
                height: 54,
                decoration: BoxDecoration(
                  color: const Color(0xFF242424),
                  borderRadius: BorderRadius.circular(30),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Text(
                      formatDuration(display),
                      style: const TextStyle(
                        fontFamily: 'Roboto Mono',
                        fontSize: 10,
                        color: Color(0xFF858585),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            for (var i = 0; i < _heights.length; i++)
                              AnimatedContainer(
                                duration: juiceDur(context, 120),
                                width: 3,
                                height: _heights[i],
                                decoration: BoxDecoration(
                                  color: (i + 0.5) / _heights.length <= progress
                                      ? Colors.white
                                      : const Color(0xFF444444),
                                  borderRadius: BorderRadius.circular(1.5),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '-${formatDuration(duration - display)}',
                      style: const TextStyle(
                        fontFamily: 'Roboto Mono',
                        fontSize: 10,
                        color: Color(0xFF858585),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// The line-style seek used by window (2px line, 10px SQUARE white thumb
/// scaling 1.3 while dragging) and nightdrive (4px rounded track, purple
/// fill, 12px white round knob scaling 1.35). Times sit in a row below.
