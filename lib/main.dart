import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:animations/animations.dart';


Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'kiraduan.musicplayer.channel.audio',
    androidNotificationChannelName: '音乐播放',
    androidNotificationOngoing: true,
  );
  await AppSettings.load();
  unawaited(Sfx.init());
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

  /// MediaStore MIME type (e.g. "audio/flac"); '' when unknown.
  final String mimeType;

  const Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumId,
    required this.durationMs,
    required this.uri,
    this.mimeType = '',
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
      mimeType: (m['mime'] as String?) ?? '',
    );
  }

  Duration get duration => Duration(milliseconds: durationMs);

  /// Short uppercase format label for the designs' format badge
  /// ("FLAC", "MP3", ...); '' when the format is unknown.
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
      case 'audio/x-aiff':
      case 'audio/aiff':
        return 'AIFF';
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

// ---------------------------------------------------------------------------
// Player
// ---------------------------------------------------------------------------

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
}

final PlayerController controller = PlayerController();

// ---------------------------------------------------------------------------
// Settings (persisted with SharedPreferences)
// ---------------------------------------------------------------------------

class AppSettings {
  static const _kMiniBarStyle = 'mini_bar_style';
  static const _kJuiceTheme = 'juice_theme';
  static const _kSfxEnabled = 'sfx_enabled';
  static const _kListDividers = 'list_dividers';
  static const _kCornerStyle = 'corner_style';
  static const _kMiniBarForm = 'mini_bar_form';
  static const _kMotionEnabled = 'motion_enabled';

  /// 'a' = floating frosted-glass capsule, 'b' = bottom gradient bar.
  static String miniBarStyle = 'a';

  /// Active Juice theme (v2.0.0): 'vibe' (All About the Vibe, the default —
  /// Duan's favorite), 'window' (Come To The Window) or 'nightdrive'
  /// (Night Drive).
  static String juiceTheme = 'vibe';

  /// UI sound effects (currently only the 'window' theme has a sound
  /// set). Default ON.
  static bool sfxEnabled = true;

  /// Library row dividers (Juice library A shows them, B hides them).
  static bool listDividers = true;

  /// Corner style for the vibe library: 'regular' （规整， A/B radii) or
  /// 'round' （圆润， C's larger radii).
  static String cornerStyle = 'regular';

  /// Mini bar form for the bottom-bar style: 'dock' （通栏， library A)
  /// or 'floating' （悬浮卡片， library C). Default 'floating' (the mix
  /// Duan approved). The capsule style ignores this.
  static String miniBarForm = 'floating';

  /// Master motion toggle; the system reduced-motion setting is also
  /// honored (see juiceMotionOn).
  static bool motionEnabled = true;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      miniBarStyle = prefs.getString(_kMiniBarStyle) ?? 'a';
      juiceTheme = prefs.getString(_kJuiceTheme) ?? 'vibe';
      sfxEnabled = prefs.getBool(_kSfxEnabled) ?? true;
      listDividers = prefs.getBool(_kListDividers) ?? true;
      cornerStyle = prefs.getString(_kCornerStyle) ?? 'regular';
      miniBarForm = prefs.getString(_kMiniBarForm) ?? 'floating';
      motionEnabled = prefs.getBool(_kMotionEnabled) ?? true;
    } catch (_) {
      // Keep the default when storage is unavailable.
    }
  }

  static Future<void> setMiniBarStyle(String value) async {
    miniBarStyle = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kMiniBarStyle, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }

  static Future<void> setJuiceTheme(String value) async {
    juiceTheme = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kJuiceTheme, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }

  static Future<void> setSfxEnabled(bool value) async {
    sfxEnabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kSfxEnabled, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }

  static Future<void> setListDividers(bool value) async {
    listDividers = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kListDividers, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }

  static Future<void> setCornerStyle(String value) async {
    cornerStyle = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kCornerStyle, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }

  static Future<void> setMiniBarForm(String value) async {
    miniBarForm = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kMiniBarForm, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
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

// ---------------------------------------------------------------------------
// UI sound effects (v2.0.0): a tiny service on its own just_audio player,
// fully separate from the music player so ticks never interrupt or duck
// playback. Only the 'window' theme has a sound set for now; the asset
// folder is chosen per theme id so more sets can be added later.
// ---------------------------------------------------------------------------

class Sfx {
  Sfx._();

  /// Sound-set folder per theme id (only 'window' exists for now).
  static const _sets = <String, String>{
    'window': 'assets/sfx/window',
  };

  static AudioPlayer? _scrollA;
  static AudioPlayer? _scrollB;
  static AudioPlayer? _pressPlayer;
  static AudioPlayer? _playPlayer;
  static bool _flip = false;
  static bool _ready = false;
  static DateTime _lastScroll = DateTime.fromMillisecondsSinceEpoch(0);

  static bool _enabledFor(String theme) =>
      _ready && AppSettings.sfxEnabled && _sets.containsKey(theme);

  static Future<void> init() async {
    try {
      AudioPlayer make() => AudioPlayer(
            handleInterruptions: false,
            handleAudioSessionActivation: false,
          );
      _scrollA = make();
      _scrollB = make();
      _pressPlayer = make();
      _playPlayer = make();
      const dir = 'assets/sfx/window';
      await Future.wait([
        _scrollA!.setAsset('$dir/scroll.wav'),
        _scrollB!.setAsset('$dir/scroll.wav'),
        _pressPlayer!.setAsset('$dir/press.wav'),
        _playPlayer!.setAsset('$dir/play.wav'),
      ]);
      for (final p in [_scrollA!, _scrollB!, _pressPlayer!, _playPlayer!]) {
        await p.setVolume(0.5);
      }
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  /// Home-list ratchet tick (window theme): fired by the list's scroll
  /// listener each time a row boundary is crossed; throttled to >= 45 ms
  /// and alternated across two players so quick ticks can overlap.
  static void scroll(String theme) {
    if (!_enabledFor(theme)) return;
    final now = DateTime.now();
    if (now.difference(_lastScroll).inMilliseconds < 45) return;
    _lastScroll = now;
    _flip = !_flip;
    _tap(_flip ? _scrollA : _scrollB);
  }

  /// Short click for transport / toolbar button presses.
  static void press(String theme) {
    if (_enabledFor(theme)) _tap(_pressPlayer);
  }

  /// Deeper thock for the big play/pause button.
  static void playToggle(String theme) {
    if (_enabledFor(theme)) _tap(_playPlayer);
  }

  static void _tap(AudioPlayer? p) {
    if (p == null) return;
    unawaited(() async {
      try {
        await p.seek(Duration.zero);
        await p.play();
      } catch (_) {
        // SFX must never break the UI.
      }
    }());
  }
}

// ---------------------------------------------------------------------------
// Juice themes (v2.0.0): the three Juice-1 design concepts Duan approved on
// 2026-12-07, re-skinned to the source-verified specs in JUICE_SPECS.md
// (values read from the exported design sources, not guessed):
//   vibe      — "All About the Vibe": #151515, RED #e00000 accent, capsule
//               waveform seek with the design's 27 bar heights, red mini
//               equalizer, dark round transport buttons.
//   window    — "Come To The Window": pure black, EVERYTHING radius 0,
//               white square play button, 2px seek line, square thumb.
//   nightdrive— "Night Drive": #090909, PURPLE #5800ff accent (no orange
//               in the UI), purple round play button, format badge.
// Lyrics / Up Next are bottom drawers in all three designs. The home list
// page has no Juice design yet; it is styled from each theme's palette /
// row language here so it can be re-skinned when those designs arrive.
// ---------------------------------------------------------------------------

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

  static const window = JuiceTheme(
    id: 'window',
    fontFamily: 'Roboto',
    monoFamily: 'Roboto Mono',
    listBackground: Color(0xFF000000),
    cardColor: Color(0xFF171717),
    cardPlayingColor: Color(0xFF242424),
    cardBorderColor: Color(0xFF262626),
    cardPlayingBorderColor: Color(0xFF262626),
    cardRadius: 0,
    listCoverRadius: 0,
    titleColor: Color(0xFFEEEEEE),
    subtitleColor: Color(0xFFAAAAAA),
    playingColor: Color(0xFFFFFFFF),
    playerBackground: Color(0xFF000000),
    miniPlayColor: Color(0xFFEEEEEE),
    miniPlayIconColor: Colors.black,
    barGradient: LinearGradient(
      colors: [Color(0xFF171717), Color(0xFF000000)],
    ),
  );

  static const nightdrive = JuiceTheme(
    id: 'nightdrive',
    fontFamily: 'Roboto',
    monoFamily: 'Roboto Mono',
    listBackground: Color(0xFF090909),
    cardColor: Color(0xFF161616),
    cardPlayingColor: Color(0xFF1C1C1C),
    cardBorderColor: Color(0xFF2A2A2A),
    cardPlayingBorderColor: Color(0xFF5800FF),
    cardRadius: 10,
    listCoverRadius: 6,
    titleColor: Color(0xFFF7F7F7),
    subtitleColor: Color(0xFF888888),
    playingColor: Color(0xFF5800FF),
    playerBackground: Color(0xFF090909),
    miniPlayColor: Color(0xFF5800FF),
    miniPlayIconColor: Colors.white,
    barGradient: LinearGradient(
      colors: [Color(0xFF1C1C1C), Color(0xFF090909)],
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
    ),
  );

  static JuiceTheme get current => switch (AppSettings.juiceTheme) {
        'window' => window,
        'nightdrive' => nightdrive,
        _ => vibe,
      };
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
  final theme = JuiceTheme.current;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(
      alpha: theme.id == 'window'
          ? 0.65
          : theme.id == 'nightdrive'
              ? 0.68
              : 0.6,
    ),
    builder: (_) => const _QueueDrawer(),
  );
}

void openLyricsDrawer(BuildContext context, Song song) {
  final theme = JuiceTheme.current;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(
      alpha: theme.id == 'window'
          ? 0.65
          : theme.id == 'nightdrive'
              ? 0.68
              : 0.6,
    ),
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
    final theme = JuiceTheme.current;
    final maxH = MediaQuery.of(context).size.height *
        (theme.id == 'window'
            ? 0.74
            : theme.id == 'nightdrive'
                ? 0.70
                : 0.72);
    final decoration = switch (theme.id) {
      'window' => const BoxDecoration(
          color: Color(0xFF171717),
          border: Border(top: BorderSide(color: Color(0xFF444444))),
        ),
      'nightdrive' => BoxDecoration(
          color: const Color(0xFF161616),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: const Color(0xFF2A2A2A)),
        ),
      _ => BoxDecoration(
          color: const Color(0xFF141414),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: const Color(0xFF262226)),
        ),
    };
    return Container(
      decoration: decoration,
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
  final closeButton = IconButton(
    icon: Icon(
      Icons.close,
      size: 22,
      color: theme.id == 'vibe'
          ? const Color(0xFF858585)
          : const Color(0xFFAAAAAA),
    ),
    onPressed: () => Navigator.of(context).pop(),
  );
  if (theme.id == 'vibe') {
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
              closeButton,
            ],
          ),
        ),
      ],
    );
  }
  if (theme.id == 'window') {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 12, 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF333333))),
      ),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: Color(0xFFEEEEEE),
            ),
          ),
          const Spacer(),
          closeButton,
        ],
      ),
    );
  }
  return Container(
    padding: const EdgeInsets.fromLTRB(24, 16, 16, 12),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: Color(0xFF222222))),
    ),
    child: Row(
      children: [
        Text(
          title,
          style: const TextStyle(
            fontFamily: 'Roboto',
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: Color(0xFFF7F7F7),
          ),
        ),
        const Spacer(),
        closeButton,
      ],
    ),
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
    // vibe's drawer lists only what follows the current track; window and
    // nightdrive start AT the current track (it is the first row/card).
    final start = theme.id == 'vibe'
        ? current + 1
        : (current < 0 ? 0 : current);
    final indices = <int>[
      for (var i = start; i < queue.length; i++) i,
    ];
    return _DrawerShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _drawerHeader(
            context,
            title: theme.id == 'window' ? 'Up next' : 'Up Next',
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
                padding: EdgeInsets.only(
                  top: theme.id == 'nightdrive' ? 10 : 0,
                  bottom: 16,
                ),
                itemCount: indices.length,
                itemBuilder: (context, n) {
                  final i = indices[n];
                  return _queueRow(theme, queue[i], i, i == current);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _queueRow(JuiceTheme theme, Song song, int index, bool isCurrent) {
    if (theme.id == 'window') {
      return InkWell(
        onTap: () => _jump(index),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 11),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xFF333333))),
          ),
          child: Row(
            children: [
              ArtworkView(song: song, size: 44, radius: 0),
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
                        fontFamily: 'Roboto',
                        fontSize: 15,
                        fontWeight:
                            isCurrent ? FontWeight.w600 : FontWeight.w400,
                        color: const Color(0xFFEEEEEE),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'Roboto',
                        fontSize: 12,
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
                  fontSize: 12,
                  color: Color(0xFF777777),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (theme.id == 'nightdrive') {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        child: InkWell(
          onTap: () => _jump(index),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF080808),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isCurrent
                    ? const Color(0xFF5800FF)
                    : const Color(0xFF171717),
              ),
            ),
            child: Row(
              children: [
                ArtworkView(song: song, size: 40, radius: 6),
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
                          fontFamily: 'Roboto',
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFF7F7F7),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        song.formatLabel.isEmpty
                            ? song.artist
                            : '${song.artist} · ${song.formatLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'Roboto Mono',
                          fontSize: 11,
                          color: Color(0xFF888888),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    // vibe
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

  TextStyle _style(JuiceTheme theme, bool current) {
    if (theme.id == 'window') {
      return TextStyle(
        fontFamily: 'Roboto',
        fontSize: 18,
        height: 1.45,
        letterSpacing: -0.3,
        fontWeight: current ? FontWeight.w600 : FontWeight.w400,
        color: current ? const Color(0xFFFFFFFF) : const Color(0xFF666666),
      );
    }
    if (theme.id == 'nightdrive') {
      return TextStyle(
        fontFamily: 'Roboto',
        fontSize: 18,
        height: 1.5,
        fontWeight: current ? FontWeight.w700 : FontWeight.w400,
        color: current ? const Color(0xFFF7F7F7) : const Color(0xFF888888),
      );
    }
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
    final theme = JuiceTheme.current;
    final timed = lines.any((l) => l.time != null);
    final padding = switch (theme.id) {
      'window' => const EdgeInsets.fromLTRB(24, 20, 24, 32),
      'nightdrive' => const EdgeInsets.fromLTRB(24, 16, 24, 24),
      _ => const EdgeInsets.fromLTRB(20, 8, 20, 28),
    };
    final gap = theme.id == 'window'
        ? 18.0
        : theme.id == 'nightdrive'
            ? 12.0
            : 16.0;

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
              style: _style(theme, isCurrent),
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
    const seed = Color(0xFF3A5FA8); // deep space blue (Altitude palette)
    return MaterialApp(
      title: '本地音乐',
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
  List<Song> _songs = const [];
  int? _currentIndex;
  StreamSubscription<int?>? _indexSub;

  // Scroll tracking for the window theme's ratchet SFX: one tick per
  // song-row boundary crossed (see _onScroll).
  final ScrollController _scrollController = ScrollController();
  double _lastTickOffset = 0;
  static const double _rowExtent = 92;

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
    _scrollController.addListener(_onScroll);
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

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final offset = _scrollController.offset;
    if ((offset - _lastTickOffset).abs() >= _rowExtent) {
      _lastTickOffset = offset;
      Sfx.scroll(AppSettings.juiceTheme);
    }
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

  Future<void> _playAt(int index) async {
    try {
      await controller.playQueue(_displaySongs, index);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法播放这个文件')),
      );
    }
  }

  /// Search field from the Juice library designs (h44; vibe: #1B1B1B
  /// face, #242424 border, radius 6). Live-filters by title/artist.
  Widget _searchBar() {
    final theme = JuiceTheme.current;
    final isVibe = theme.id == 'vibe';
    final isWindow = theme.id == 'window';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          // Vibe follows Juice library B: on focus the surface shifts to
          // #242424 and the border lightens to #3A3A3A.
          color: isVibe
              ? (_searchFocused
                  ? const Color(0xFF242424)
                  : const Color(0xFF1B1B1B))
              : theme.cardColor,
          borderRadius: BorderRadius.circular(
            isVibe
                ? (AppSettings.cornerStyle == 'round' ? 10 : 6)
                : (isWindow ? 0 : 10),
          ),
          border: Border.all(
            color: isVibe
                ? (_searchFocused
                    ? const Color(0xFF3A3A3A)
                    : const Color(0xFF242424))
                : (theme.cardBorderColor ?? const Color(0xFF242424)),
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
        title: theme.id == 'vibe'
            ? const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _BrandMark(size: 18),
                  SizedBox(width: 10),
                  Text(
                    'LIBRARY',
                    style: TextStyle(
                      fontFamily: 'Roboto Mono',
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 2,
                    ),
                  ),
                ],
              )
            : const Text('本地音乐'),
        actions: [
          if (theme.id == 'vibe' && _state == _LoadState.ready)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Text(
                  '${_songs.length} TRACKS',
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
            icon: const Icon(Icons.refresh),
            tooltip: '重新扫描',
            onPressed: _state == _LoadState.loading ? null : _load,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_state == _LoadState.ready) _searchBar(),
          Expanded(
            child: _state == _LoadState.ready &&
                    (AppSettings.miniBarStyle == 'a' ||
                        (AppSettings.miniBarStyle == 'b' &&
                            AppSettings.miniBarForm == 'floating'))
                ? Stack(
                    children: [
                      _buildBody(),
                      if (AppSettings.miniBarStyle == 'a')
                        const Positioned(
                          left: 12,
                          right: 12,
                          bottom: 12,
                          child: MiniPlayerCapsule(),
                        )
                      else
                        const Positioned(
                          left: 10,
                          right: 10,
                          bottom: 8,
                          child: MiniPlayerBar(),
                        ),
                    ],
                  )
                : _buildBody(),
          ),
        ],
      ),
      bottomNavigationBar: _state == _LoadState.ready &&
              AppSettings.miniBarStyle == 'b' &&
              AppSettings.miniBarForm == 'dock'
          ? const MiniPlayerBar()
          : null,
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
            listTheme.id == 'vibe' ? 2 : 12,
            0,
            (AppSettings.miniBarStyle == 'a' ||
                        (AppSettings.miniBarStyle == 'b' &&
                            AppSettings.miniBarForm == 'floating')) &&
                    controller.queue.isNotEmpty
                ? 108
                : 12,
          ),
          itemCount: display.length,
          itemBuilder: (context, index) {
            final song = display[index];
            final isCurrent = controller.queue.isNotEmpty &&
                _currentIndex != null &&
                _currentIndex! >= 0 &&
                _currentIndex! < controller.queue.length &&
                controller.queue[_currentIndex!].id == song.id &&
                identical(controller.queue, display);
            if (listTheme.id == 'vibe') {
              return _VibeSongRow(
                song: song,
                isCurrent: isCurrent,
                onTap: () => _playAt(index),
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: SongTile(
                song: song,
                isCurrent: isCurrent,
                onTap: () => _playAt(index),
              ),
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
    // Variant differences are settings-driven: 圆角风格 switches between
    // A's flat divider row and C's rounded card row; 列表分隔线 toggles
    // the hairline (A vs B).
    final round = AppSettings.cornerStyle == 'round';
    final showDivider = AppSettings.listDividers && !round;
    final row = InkWell(
      onTap: onTap,
      highlightColor: const Color(0xFF212121),
      splashColor: const Color(0xFF212121),
      child: Container(
        constraints: const BoxConstraints(minHeight: 58),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        decoration: BoxDecoration(
          color: isCurrent
              ? (round ? const Color(0xFF282828) : const Color(0xFF191919))
              : (round ? const Color(0xFF1B1B1B) : Colors.transparent),
          borderRadius: round ? BorderRadius.circular(10) : null,
          border: showDivider
              ? const Border(bottom: BorderSide(color: Color(0xFF1E1E1E)))
              : null,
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
              _MiniEqualizer(barWidth: round ? 3 : 2.5)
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
    if (round) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
        child: row,
      );
    }
    return row;
  }
}

class SongTile extends StatelessWidget {
  final Song song;
  final bool isCurrent;
  final VoidCallback onTap;

  const SongTile({
    super.key,
    required this.song,
    required this.isCurrent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Juice themes (v2.0.0): card face, corners and the playing-row
    // highlight all come from the active theme spec.
    final theme = JuiceTheme.current;
    final cardColor = isCurrent ? theme.cardPlayingColor : theme.cardColor;
    final cardRadius = theme.cardRadius;
    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(cardRadius),
        border: Border.all(
          color: isCurrent
              ? (theme.cardPlayingBorderColor ?? Colors.transparent)
              : (theme.cardBorderColor ?? Colors.transparent),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.06),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(cardRadius),
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          leading: ArtworkView(
            song: song,
            size: 64,
            radius: theme.listCoverRadius,
          ),
          title: Text(
            song.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: theme.fontFamily,
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: isCurrent ? theme.playingColor : theme.titleColor,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              song.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: theme.fontFamily,
                fontSize: 13.5,
                color: theme.subtitleColor,
              ),
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isCurrent)
                Icon(Icons.equalizer, size: 18, color: theme.playingColor),
              if (isCurrent) const SizedBox(width: 6),
              Text(
                formatDuration(song.duration),
                style: TextStyle(
                  fontFamily: theme.monoFamily,
                  fontSize: 12,
                  color: theme.subtitleColor,
                ),
              ),
            ],
          ),
          onTap: onTap,
        ),
      ),
    );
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

// ---------------------------------------------------------------------------
// Mini player + full player page
// ---------------------------------------------------------------------------

class _MiniPlayButton extends StatelessWidget {
  final double size;
  final Color background;
  final Color foreground;
  final Gradient? gradient;

  const _MiniPlayButton({
    required this.size,
    required this.background,
    required this.foreground,
    this.gradient,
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
        if (gradient != null) {
          return Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: gradient,
            ),
            child: Material(
              type: MaterialType.transparency,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: content,
              ),
            ),
          );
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

/// Style A (Duan's pick, 2026-12-04): floating frosted-glass capsule that
/// hovers over the list — round cover, glass surface, indigo play button.
/// Tapping it expands the capsule into the full player page
/// (OpenContainer morph, added at Duan's request 2026-12-04).
class MiniPlayerCapsule extends StatelessWidget {
  const MiniPlayerCapsule({super.key});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, snapshot) {
        final song = controller.currentSong;
        if (song == null) return const SizedBox.shrink();
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final scheme = Theme.of(context).colorScheme;
        return OpenContainer(
          transitionType: ContainerTransitionType.fade,
          transitionDuration: juiceDur(context, 450),
          closedElevation: 0,
          closedColor: Colors.transparent,
          openColor: scheme.surface,
          closedShape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(30)),
          ),
          tappable: false,
          openBuilder: (context, _) => const PlayerPage(),
          closedBuilder: (context, open) => Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(30),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(30),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: Material(
                  color: isDark
                      ? scheme.surfaceContainerHigh.withValues(alpha: 0.78)
                      : Colors.white.withValues(alpha: 0.78),
                  child: InkWell(
                    onTap: open,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          ArtworkView(song: song, size: 46, radius: 23),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _miniTextColumn(
                              song,
                              scheme.onSurface,
                              scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _MiniPlayButton(
                            size: 46,
                            background: JuiceTheme.current.miniPlayColor,
                            foreground: JuiceTheme.current.miniPlayIconColor,
                            gradient: JuiceTheme.current.miniPlayGradient,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Style B (2026-12-04): bottom bar that expands into the player page
/// with the OpenContainer morph. Two forms (settings 迷你条形态）:
/// 'dock' — full-width bar fixed to the screen bottom (Juice library A;
/// vibe gets a 1.5px red progress line along its TOP edge);
/// 'floating' — a rounded card hovering over the list (Juice library C;
/// radius 12, #282828 for vibe, progress line along the BOTTOM edge).
/// HomePage decides where it sits (bottomNavigationBar vs overlay).
class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({super.key});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    final floating = AppSettings.miniBarForm == 'floating';
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, snapshot) {
        final song = controller.currentSong;
        if (song == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final t = JuiceTheme.current;
        final isVibe = t.id == 'vibe';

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
          closedShape: floating
              ? const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                )
              : const RoundedRectangleBorder(),
          tappable: false,
          openBuilder: (context, _) => const PlayerPage(),
          closedBuilder: (context, open) => Container(
            decoration: floating
                ? BoxDecoration(
                    color:
                        isVibe ? const Color(0xFF282828) : t.cardPlayingColor,
                    borderRadius: BorderRadius.circular(12),
                  )
                : BoxDecoration(gradient: t.barGradient),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(floating ? 12 : 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isVibe && !floating) progressLine(),
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: open,
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          child: Row(
                            children: [
                              ArtworkView(
                                song: song,
                                size: isVibe ? 34 : 48,
                                radius:
                                    isVibe ? 5 : (t.id == 'window' ? 0 : 6),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _miniTextColumn(
                                  song,
                                  isVibe
                                      ? const Color(0xFFEEEEEE)
                                      : Colors.white,
                                  isVibe
                                      ? const Color(0xFF858585)
                                      : Colors.white70,
                                ),
                              ),
                              _MiniPlayButton(
                                size: isVibe ? 32 : 44,
                                background: t.miniPlayColor,
                                foreground: t.miniPlayIconColor,
                                gradient: t.miniPlayGradient,
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.skip_next,
                                  color: isVibe
                                      ? const Color(0xFFEEEEEE)
                                      : Colors.white,
                                ),
                                onPressed: () => player.seekToNext(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (isVibe && floating) progressLine(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = AppSettings.miniBarStyle;
    final juiceTheme = AppSettings.juiceTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              '主题',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
          RadioListTile<String>(
            value: 'vibe',
            groupValue: juiceTheme,
            title: const Text('主题 · Vibe'),
            subtitle: const Text('All About the Vibe：炭黑底、红色点缀、波形胶囊进度条、红色均衡器'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setJuiceTheme(v);
              if (mounted) setState(() {});
            },
          ),
          RadioListTile<String>(
            value: 'window',
            groupValue: juiceTheme,
            title: const Text('主题 · Window'),
            subtitle: const Text('Come To The Window：近黑极简、大方块封面、白色方形播放键'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setJuiceTheme(v);
              if (mounted) setState(() {});
            },
          ),
          RadioListTile<String>(
            value: 'nightdrive',
            groupValue: juiceTheme,
            title: const Text('主题 · Night Drive'),
            subtitle: const Text('Night Drive：深黑底、紫色强调、格式徽章、Up Next 胶囊按钮'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setJuiceTheme(v);
              if (mounted) setState(() {});
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              '音效',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
          SwitchListTile(
            value: AppSettings.sfxEnabled,
            title: const Text('界面音效'),
            subtitle: const Text('Window 主题：列表滚动的咔哒声与按键音'),
            onChanged: (v) async {
              await AppSettings.setSfxEnabled(v);
              if (mounted) setState(() {});
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              '主题细节',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
          SwitchListTile(
            value: AppSettings.listDividers,
            title: const Text('列表分隔线'),
            subtitle: const Text('Vibe 选歌页行与行之间的细线（设计 A 有 / B 无）'),
            onChanged: (v) async {
              await AppSettings.setListDividers(v);
              if (mounted) setState(() {});
            },
          ),
          RadioGroup<String>(
            groupValue: AppSettings.cornerStyle,
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setCornerStyle(v);
              if (mounted) setState(() {});
            },
            child: const Column(
              children: [
                RadioListTile<String>(
                  value: 'regular',
                  title: Text('圆角 · 规整'),
                  subtitle: Text('设计 A/B 的小圆角'),
                ),
                RadioListTile<String>(
                  value: 'round',
                  title: Text('圆角 · 圆润'),
                  subtitle: Text('设计 C 的大圆角：搜索框、列表行、迷你条'),
                ),
              ],
            ),
          ),
          RadioGroup<String>(
            groupValue: AppSettings.miniBarForm,
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setMiniBarForm(v);
              if (mounted) setState(() {});
            },
            child: const Column(
              children: [
                RadioListTile<String>(
                  value: 'dock',
                  title: Text('迷你条 · 通栏'),
                  subtitle: Text('贴底通栏长条（设计 A；底栏样式选「贴底渐变」时生效）'),
                ),
                RadioListTile<String>(
                  value: 'floating',
                  title: Text('迷你条 · 悬浮卡片'),
                  subtitle: Text('圆角悬浮卡片（设计 C；底栏样式选「贴底渐变」时生效）'),
                ),
              ],
            ),
          ),
          SwitchListTile(
            value: AppSettings.motionEnabled,
            title: const Text('动效'),
            subtitle: const Text('封面缩放、均衡器、按钮按压等动画；同时跟随系统的「减少动态效果」'),
            onChanged: (v) async {
              await AppSettings.setMotionEnabled(v);
              if (mounted) setState(() {});
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              '底栏样式',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
          RadioListTile<String>(
            value: 'a',
            groupValue: style,
            title: const Text('悬浮胶囊'),
            subtitle: const Text('毛玻璃胶囊悬浮在列表上方，圆形封面'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setMiniBarStyle(v);
              if (mounted) setState(() {});
            },
          ),
          RadioListTile<String>(
            value: 'b',
            groupValue: style,
            title: const Text('贴底渐变'),
            subtitle: const Text('靛蓝渐变长条固定在屏幕底部'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setMiniBarStyle(v);
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
    );
  }
}

class PlayPauseButton extends StatelessWidget {
  final double size;

  const PlayPauseButton({super.key, this.size = 48});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<PlayerState>(
      stream: player.playerStateStream,
      builder: (context, snapshot) {
        final state = snapshot.data;
        final playing = state?.playing ?? false;
        final processing = state?.processingState ?? ProcessingState.idle;
        // Only the initial load shows a spinner. A seek makes ExoPlayer
        // report a brief buffering state; swapping the button to a spinner
        // for that moment made the control row flash on every seek.
        if (processing == ProcessingState.loading) {
          return SizedBox(
            width: size,
            height: size,
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
          );
        }
        return IconButton(
          iconSize: size,
          icon: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(scale: animation, child: child),
            ),
            child: Icon(
              playing
                  ? Icons.pause_circle_filled
                  : Icons.play_circle_filled,
              key: ValueKey<bool>(playing),
              size: size,
            ),
          ),
          onPressed: () async {
            if (processing == ProcessingState.completed) {
              await player.seek(Duration.zero);
            }
            if (playing) {
              await player.pause();
            } else {
              await player.play();
            }
          },
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Player page (v2.0.0, per JUICE_SPECS.md): one page, three spec-exact
// skins. Shared motion language from the designs: artwork scales down
// when paused (vibe .94/420ms, window .985 + opacity .88/600ms,
// nightdrive .93/420ms, all on the juice curve), 240ms artwork crossfade
// on track change (nightdrive swaps instantly), press scale ~.92/120ms,
// seek thumbs grow while dragging.
// ---------------------------------------------------------------------------

/// The designs' shared easing: cubic-bezier(0.22, 1, 0.36, 1).
const _juiceCurve = Cubic(0.22, 1.0, 0.36, 1.0);

/// The red ring + dot brand mark (vibe player header + library header).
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
  /// Bar width: 2.5 in the player / regular rows, 3 in C-style round rows.
  final double barWidth;

  const _MiniEqualizer({this.barWidth = 2.5});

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
                    width: widget.barWidth,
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

/// The main play/pause button, faced per theme by the caller:
/// vibe 68px #292929 circle; window 64px white SQUARE (press = bg whitens
/// + 1px downward shift); nightdrive 72px purple circle with glow.
class _JuicePlayButton extends StatefulWidget {
  final double size;
  final Color bg;
  final Color? pressedBg;
  final Color iconColor;
  final double iconSize;
  final bool square;
  final Color? borderColor;
  final List<BoxShadow>? shadow;
  final double pressScale;
  final double pressDy;

  const _JuicePlayButton({
    required this.size,
    required this.bg,
    this.pressedBg,
    required this.iconColor,
    required this.iconSize,
    this.square = false,
    this.borderColor,
    this.shadow,
    this.pressScale = 0.92,
    this.pressDy = 0,
  });

  @override
  State<_JuicePlayButton> createState() => _JuicePlayButtonState();
}

class _JuicePlayButtonState extends State<_JuicePlayButton> {
  bool _down = false;
  bool _playing = false;
  ProcessingState _processing = ProcessingState.idle;

  Future<void> _toggle() async {
    Sfx.playToggle(AppSettings.juiceTheme);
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
            scale: _down ? widget.pressScale : 1,
            duration: juiceDur(context, 140),
            child: AnimatedContainer(
              duration: juiceDur(context, 150),
              transform: Matrix4.translationValues(
                0,
                _down ? widget.pressDy : 0,
                0,
              ),
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: _down && widget.pressedBg != null
                    ? widget.pressedBg
                    : widget.bg,
                shape: widget.square ? BoxShape.rectangle : BoxShape.circle,
                border: widget.borderColor != null
                    ? Border.all(color: widget.borderColor!)
                    : null,
                boxShadow: widget.shadow,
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
    final (radius, bg, borderColor, shadow) = switch (theme.id) {
      'window' => (
          0.0,
          const Color(0xFF171717),
          const Color(0xFF262626),
          const <BoxShadow>[],
        ),
      'nightdrive' => (
          15.0,
          const Color(0xFF161616),
          const Color(0xFF222222),
          [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.75),
              blurRadius: 56,
              offset: const Offset(0, 28),
            ),
          ],
        ),
      _ => (
          14.0,
          const Color(0xFF1E1E1E),
          null,
          [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.55),
              blurRadius: 44,
              offset: const Offset(0, 22),
            ),
          ],
        ),
    };
    return AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(radius),
          border: borderColor != null
              ? Border.all(color: borderColor)
              : null,
          boxShadow: shadow,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: FutureBuilder<Uint8List?>(
            future: MediaLibrary.artwork(song),
            builder: (context, snapshot) {
              final bytes = snapshot.data;
              if (bytes != null && bytes.isNotEmpty) {
                return Image.memory(bytes, fit: BoxFit.cover);
              }
              return Container(
                color: bg,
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

class _PlayerBody extends StatelessWidget {
  final Song song;

  const _PlayerBody({required this.song});

  @override
  Widget build(BuildContext context) {
    final theme = JuiceTheme.current;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: theme.id == 'window' ? 24 : 20,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _topBar(context, theme),
          const SizedBox(height: 14),
          StreamBuilder<PlayerState>(
            stream: controller.player.playerStateStream,
            builder: (context, snapshot) {
              final playing = snapshot.data?.playing ?? false;
              final pauseScale = theme.id == 'window'
                  ? 0.985
                  : theme.id == 'nightdrive'
                      ? 0.93
                      : 0.94;
              final motion = juiceMotionOn(context);
              return AnimatedScale(
                scale: playing ? 1 : pauseScale,
                duration: motion
                    ? Duration(
                        milliseconds: theme.id == 'window' ? 600 : 420,
                      )
                    : Duration.zero,
                curve: _juiceCurve,
                child: AnimatedOpacity(
                  opacity: theme.id == 'window' ? (playing ? 1 : 0.88) : 1,
                  duration: motion
                      ? const Duration(milliseconds: 250)
                      : Duration.zero,
                  child: AnimatedSwitcher(
                    duration: motion
                        ? Duration(
                            milliseconds: theme.id == 'nightdrive' ? 0 : 240,
                          )
                        : Duration.zero,
                    child: _CoverCard(key: ValueKey<int>(song.id), song: song),
                  ),
                ),
              );
            },
          ),
          SizedBox(height: theme.id == 'nightdrive' ? 28 : 24),
          _titleBlock(theme),
          const SizedBox(height: 18),
          if (theme.id == 'vibe')
            const WaveformSeekBar()
          else if (theme.id == 'window')
            const _LineSeekBar(
              trackHeight: 2,
              trackColor: Color(0xFF333333),
              fillColor: Color(0xFFEEEEEE),
              thumbSize: 10,
              thumbColor: Colors.white,
              thumbRadius: 0,
              dragScale: 1.3,
              timeStyle: TextStyle(
                fontFamily: 'Roboto Mono',
                fontSize: 12,
                color: Color(0xFFAAAAAA),
              ),
              paddedTimes: false,
            )
          else
            const _LineSeekBar(
              trackHeight: 4,
              trackColor: Color(0xFF2A2A2A),
              fillColor: Color(0xFF5800FF),
              thumbSize: 12,
              thumbColor: Colors.white,
              thumbRadius: 6,
              thumbShadow: [
                BoxShadow(
                  color: Color(0x99000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
              dragScale: 1.35,
              timeStyle: TextStyle(
                fontFamily: 'Roboto Mono',
                fontSize: 12,
                color: Color(0xFF888888),
              ),
              paddedTimes: true,
            ),
          SizedBox(height: theme.id == 'vibe' ? 20 : 14),
          _controlsRow(theme),
          const Spacer(),
          _bottomToolbar(context, theme),
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  Widget _topBar(BuildContext context, JuiceTheme theme) {
    final back = IconButton(
      icon: Icon(
        Icons.keyboard_arrow_down,
        size: 28,
        color: theme.titleColor,
      ),
      onPressed: () => Navigator.of(context).pop(),
    );
    if (theme.id == 'window') {
      return SizedBox(
        height: 48,
        child: Row(
          children: [
            back,
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    'Now playing',
                    style: TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 12,
                      letterSpacing: 0.2,
                      color: Color(0xFFAAAAAA),
                    ),
                  ),
                  if (song.formatLabel.isNotEmpty)
                    Text(
                      song.formatLabel,
                      style: const TextStyle(
                        fontFamily: 'Roboto Mono',
                        fontSize: 11,
                        color: Color(0xFF666666),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(
                Icons.favorite_border,
                size: 24,
                color: Color(0xFFEEEEEE),
              ),
              onPressed: null,
            ),
          ],
        ),
      );
    }
    if (theme.id == 'nightdrive') {
      return SizedBox(
        height: 48,
        child: Row(
          children: [
            back,
            const Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Now Playing',
                    style: TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                      color: Color(0xFFF7F7F7),
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'LOCAL FILES',
                    style: TextStyle(
                      fontFamily: 'Roboto Mono',
                      fontSize: 10,
                      letterSpacing: 0.8,
                      color: Color(0xFF888888),
                    ),
                  ),
                ],
              ),
            ),
            const IconButton(
              icon: Icon(Icons.more_vert, size: 24, color: Color(0xFFF7F7F7)),
              onPressed: null,
            ),
          ],
        ),
      );
    }
    // vibe
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          back,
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
          const IconButton(
            icon: Icon(Icons.more_vert, size: 24, color: Color(0xFFEEEEEE)),
            onPressed: null,
          ),
        ],
      ),
    );
  }

  Widget _titleBlock(JuiceTheme theme) {
    if (theme.id == 'window') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            song.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontSize: 24,
              fontWeight: FontWeight.w700,
              height: 1.18,
              letterSpacing: -0.8,
              color: Color(0xFFEEEEEE),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            song.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontSize: 15,
              color: Color(0xFFAAAAAA),
            ),
          ),
        ],
      );
    }
    if (theme.id == 'nightdrive') {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'Roboto',
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    height: 1.18,
                    letterSpacing: -0.7,
                    color: Color(0xFFF7F7F7),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'Roboto',
                    fontSize: 16,
                    color: Color(0xFF888888),
                  ),
                ),
              ],
            ),
          ),
          if (song.formatLabel.isNotEmpty) ...[
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF161616),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: const Color(0xFF2A2A2A)),
              ),
              child: Text(
                song.formatLabel,
                style: const TextStyle(
                  fontFamily: 'Roboto Mono',
                  fontSize: 11,
                  letterSpacing: 0.6,
                  color: Color(0xFF888888),
                ),
              ),
            ),
          ],
        ],
      );
    }
    // vibe: title/artist left, red mini equalizer right.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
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
                  fontSize: 22,
                  height: 1.2,
                  letterSpacing: -0.4,
                  color: Color(0xFFEEEEEE),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                song.artist,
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
    final isWindow = theme.id == 'window';
    final isNight = theme.id == 'nightdrive';
    final shuffleIdle = isNight
        ? const Color(0xFF888888)
        : isWindow
            ? const Color(0xFF666666)
            : const Color(0xFF858585);
    final shuffleActive = isNight ? const Color(0xFF6010FF) : Colors.white;
    final dotColor = isNight
        ? const Color(0xFF5800FF)
        : isWindow
            ? Colors.white
            : const Color(0xFFE00000);
    final shuffleButton = StreamBuilder<bool>(
      stream: player.shuffleModeEnabledStream,
      initialData: player.shuffleModeEnabled,
      builder: (context, snapshot) {
        final enabled = snapshot.data ?? false;
        return _DotIconButton(
          icon: Icons.shuffle,
          active: enabled,
          idleColor: shuffleIdle,
          activeColor: shuffleActive,
          dotColor: dotColor,
          squareDot: isWindow,
          size: isNight ? 48 : 44,
          onPressed: () {
            Sfx.press(theme.id);
            player.setShuffleModeEnabled(!enabled);
          },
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
          idleColor: shuffleIdle,
          activeColor: shuffleActive,
          dotColor: dotColor,
          squareDot: isWindow,
          size: isNight ? 48 : 44,
          onPressed: () {
            Sfx.press(theme.id);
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
    void prev() {
      Sfx.press(theme.id);
      controller.smartPrevious();
    }

    void next() {
      Sfx.press(theme.id);
      player.seekToNext();
    }

    final Widget prevButton;
    final Widget nextButton;
    if (theme.id == 'vibe') {
      prevButton = _TransportCircle(
        size: 50,
        bg: const Color(0xFF292929),
        icon: Icons.skip_previous,
        iconColor: const Color(0xFFEEEEEE),
        iconSize: 26,
        onPressed: prev,
      );
      nextButton = _TransportCircle(
        size: 50,
        bg: const Color(0xFF292929),
        icon: Icons.skip_next,
        iconColor: const Color(0xFFEEEEEE),
        iconSize: 26,
        onPressed: next,
      );
    } else {
      prevButton = IconButton(
        icon: const Icon(Icons.skip_previous),
        iconSize: 28,
        color: theme.titleColor,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        onPressed: prev,
      );
      nextButton = IconButton(
        icon: const Icon(Icons.skip_next),
        iconSize: 28,
        color: theme.titleColor,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        onPressed: next,
      );
    }
    final Widget playButton;
    if (isWindow) {
      playButton = const _JuicePlayButton(
        size: 64,
        bg: Color(0xFFEEEEEE),
        pressedBg: Colors.white,
        iconColor: Colors.black,
        iconSize: 26,
        square: true,
        borderColor: Color(0xFFEEEEEE),
        pressScale: 1,
        pressDy: 1,
      );
    } else if (isNight) {
      playButton = const _JuicePlayButton(
        size: 72,
        bg: Color(0xFF5800FF),
        pressedBg: Color(0xFF6010FF),
        iconColor: Colors.white,
        iconSize: 28,
        shadow: [
          BoxShadow(
            color: Color(0x595800FF),
            blurRadius: 28,
            offset: Offset(0, 12),
          ),
        ],
        pressScale: 0.93,
      );
    } else {
      playButton = const _JuicePlayButton(
        size: 68,
        bg: Color(0xFF292929),
        iconColor: Color(0xFFEEEEEE),
        iconSize: 26,
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [shuffleButton, prevButton, playButton, nextButton, repeatButton],
    );
  }

  Widget _bottomToolbar(BuildContext context, JuiceTheme theme) {
    if (theme.id == 'window') {
      Widget half(IconData icon, String label, VoidCallback onTap) {
        return Expanded(
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              height: 52,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 18, color: const Color(0xFFAAAAAA)),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: const TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 13,
                      color: Color(0xFFAAAAAA),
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
          border: Border(top: BorderSide(color: Color(0xFF262626))),
        ),
        child: Row(
          children: [
            half(Icons.music_note, 'Lyrics', () {
              Sfx.press(theme.id);
              openLyricsDrawer(context, song);
            }),
            Container(width: 1, height: 52, color: const Color(0xFF262626)),
            half(Icons.format_list_bulleted, 'Up Next', () {
              Sfx.press(theme.id);
              openQueueDrawer(context);
            }),
          ],
        ),
      );
    }
    if (theme.id == 'nightdrive') {
      Widget capsule(IconData icon, String label, VoidCallback onTap) {
        return Expanded(
          child: _ScaleOnPress(
            scale: 0.97,
            onTap: onTap,
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: const Color(0xFF161616),
                borderRadius: BorderRadius.circular(40),
                border: Border.all(color: const Color(0xFF2A2A2A)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 18, color: const Color(0xFFF7F7F7)),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: const TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 14,
                      color: Color(0xFFF7F7F7),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      return Container(
        padding: const EdgeInsets.only(top: 12),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFF171717))),
        ),
        child: Row(
          children: [
            capsule(Icons.lyrics_outlined, 'Lyrics', () {
              Sfx.press(theme.id);
              openLyricsDrawer(context, song);
            }),
            const SizedBox(width: 12),
            capsule(Icons.queue_music, 'Up Next', () {
              Sfx.press(theme.id);
              openQueueDrawer(context);
            }),
          ],
        ),
      );
    }
    // vibe: two quiet mono tool buttons, Lyrics left / Up Next right.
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
          Sfx.press(theme.id);
          openLyricsDrawer(context, song);
        }),
        tool(Icons.format_list_bulleted, 'UP NEXT', () {
          Sfx.press(theme.id);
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
class _LineSeekBar extends StatefulWidget {
  final double trackHeight;
  final Color trackColor;
  final Color fillColor;
  final double thumbSize;
  final Color thumbColor;
  final double thumbRadius;
  final List<BoxShadow>? thumbShadow;
  final double dragScale;
  final TextStyle timeStyle;
  final bool paddedTimes;

  const _LineSeekBar({
    required this.trackHeight,
    required this.trackColor,
    required this.fillColor,
    required this.thumbSize,
    required this.thumbColor,
    required this.thumbRadius,
    this.thumbShadow,
    required this.dragScale,
    required this.timeStyle,
    required this.paddedTimes,
  });

  @override
  State<_LineSeekBar> createState() => _LineSeekBarState();
}

class _LineSeekBarState extends State<_LineSeekBar> {
  Duration? _dragPos;
  Duration? _holdPos;
  bool _dragging = false;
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

  String _fmt(Duration d) {
    if (!widget.paddedTimes) return formatDuration(d);
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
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
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 44,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  void updateDrag(double dx) {
                    if (duration.inMilliseconds <= 0 || width <= 0) return;
                    final f = (dx / width).clamp(0.0, 1.0);
                    setState(() {
                      _dragging = true;
                      _dragPos = duration * f;
                    });
                  }

                  void commit() {
                    final target = _dragPos;
                    setState(() {
                      _dragging = false;
                      _dragPos = null;
                      if (target != null) _holdPos = target;
                    });
                    if (target != null) player.seek(target);
                  }

                  final thumbTop = (44 - widget.thumbSize) / 2;
                  final trackTop = (44 - widget.trackHeight) / 2;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (d) =>
                        updateDrag(d.localPosition.dx),
                    onHorizontalDragUpdate: (d) =>
                        updateDrag(d.localPosition.dx),
                    onHorizontalDragEnd: (_) => commit(),
                    onTapDown: (d) => updateDrag(d.localPosition.dx),
                    onTapUp: (_) => commit(),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          top: trackTop,
                          child: Container(
                            height: widget.trackHeight,
                            decoration: BoxDecoration(
                              color: widget.trackColor,
                              borderRadius: BorderRadius.circular(99),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          top: trackTop,
                          width: progress * width,
                          child: Container(
                            height: widget.trackHeight,
                            decoration: BoxDecoration(
                              color: widget.fillColor,
                              borderRadius: BorderRadius.circular(99),
                            ),
                          ),
                        ),
                        Positioned(
                          left: progress * width - widget.thumbSize / 2,
                          top: thumbTop,
                          child: AnimatedScale(
                            scale: _dragging ? widget.dragScale : 1,
                            duration: juiceDur(context, 150),
                            child: Container(
                              width: widget.thumbSize,
                              height: widget.thumbSize,
                              decoration: BoxDecoration(
                                color: widget.thumbColor,
                                borderRadius:
                                    BorderRadius.circular(widget.thumbRadius),
                                boxShadow: widget.thumbShadow,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_fmt(display), style: widget.timeStyle),
                Text('-${_fmt(duration - display)}', style: widget.timeStyle),
              ],
            ),
          ],
        );
      },
    );
  }
}
