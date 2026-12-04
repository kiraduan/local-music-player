import 'dart:async';
import 'dart:math' as math;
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

  const Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumId,
    required this.durationMs,
    required this.uri,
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
    );
  }

  Duration get duration => Duration(milliseconds: durationMs);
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
}

final PlayerController controller = PlayerController();

// ---------------------------------------------------------------------------
// Settings (persisted with SharedPreferences)
// ---------------------------------------------------------------------------

class AppSettings {
  static const _kMiniBarStyle = 'mini_bar_style';
  static const _kUiStyle = 'ui_style';

  /// 'a' = floating frosted-glass capsule, 'b' = bottom indigo gradient bar.
  static String miniBarStyle = 'a';

  /// 'classic' = the v1.3.6 look (ripple player), 'md3e' = Material 3
  /// Expressive (wavy seek bar, chunky shapes, solid indigo backdrop).
  static String uiStyle = 'classic';

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      miniBarStyle = prefs.getString(_kMiniBarStyle) ?? 'a';
      uiStyle = prefs.getString(_kUiStyle) ?? 'classic';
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

  static Future<void> setUiStyle(String value) async {
    uiStyle = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kUiStyle, value);
    } catch (_) {
      // Non-fatal: the choice still applies for this session.
    }
  }
}

void openPlayerPage(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => const PlayerPage()),
  );
}

String formatDuration(Duration d) {
  final total = d.inSeconds;
  final m = total ~/ 60;
  final s = total % 60;
  if (m >= 60) {
    final h = m ~/ 60;
    return '$h:${(m % 60).toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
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
        fontFamily: 'Allo',
        pageTransitionsTheme: _androidTransitions,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
        fontFamily: 'Allo',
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

  @override
  void initState() {
    super.initState();
    _indexSub = controller.player.currentIndexStream.listen((i) {
      if (mounted) setState(() => _currentIndex = i);
    });
    _load();
  }

  @override
  void dispose() {
    _indexSub?.cancel();
    super.dispose();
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
      await controller.playQueue(_songs, index);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法播放这个文件')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地音乐'),
        actions: [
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
      body: _state == _LoadState.ready && AppSettings.miniBarStyle == 'a'
          ? Stack(
              children: [
                _buildBody(),
                const Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: MiniPlayerCapsule(),
                ),
              ],
            )
          : _buildBody(),
      bottomNavigationBar:
          _state == _LoadState.ready && AppSettings.miniBarStyle == 'b'
              ? const MiniPlayerBar()
              : null,
    );
  }

  Widget _buildBody() {
    switch (_state) {
      case _LoadState.loading:
        return const Center(child: CircularProgressIndicator());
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
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 16),
                const Text(
                  '需要读取本机音乐文件的权限，才能列出并播放你手机里的歌曲。',
                  textAlign: TextAlign.center,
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
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  const Text('没有在本机找到音乐文件', textAlign: TextAlign.center),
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
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(
            0,
            12,
            0,
            AppSettings.miniBarStyle == 'a' && controller.queue.isNotEmpty
                ? 108
                : 12,
          ),
          itemCount: _songs.length,
          itemBuilder: (context, index) {
            final song = _songs[index];
            final isCurrent = controller.queue.isNotEmpty &&
                _currentIndex != null &&
                _currentIndex! >= 0 &&
                _currentIndex! < controller.queue.length &&
                controller.queue[_currentIndex!].id == song.id &&
                identical(controller.queue, _songs);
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
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Draft-approved look (2026-12-04): big soft card per song — large cover,
    // white face in light mode, generous air around each row.
    final cardColor = isCurrent
        ? scheme.primaryContainer.withValues(alpha: isDark ? 0.45 : 0.55)
        : (isDark ? scheme.surfaceContainerLow : Colors.white);
    // MD3E style: extra-large expressive corners on cards and covers.
    final md3e = AppSettings.uiStyle == 'md3e';
    final cardRadius = md3e ? 28.0 : 20.0;
    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(cardRadius),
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
          leading: ArtworkView(song: song, size: 64, radius: md3e ? 18 : 12),
          title: Text(
            song.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: isCurrent ? scheme.primary : null,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              song.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13.5),
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isCurrent)
                Icon(Icons.equalizer, size: 18, color: scheme.primary),
              if (isCurrent) const SizedBox(width: 6),
              Text(
                formatDuration(song.duration),
                style: Theme.of(context).textTheme.bodySmall,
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
        return Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () async {
              if (processing == ProcessingState.completed) {
                await player.seek(Duration.zero);
              }
              if (playing) {
                await player.pause();
              } else {
                await player.play();
              }
            },
            child: SizedBox(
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
            ),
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
          transitionDuration: const Duration(milliseconds: 450),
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
                          const _MiniPlayButton(
                            size: 46,
                            background: Color(0xFF3A5FA8),
                            foreground: Colors.white,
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

/// Style B (2026-12-04): full-width bar fixed to the bottom, deep indigo
/// gradient echoing the player page, white text and controls. Expands into
/// the player page with the same OpenContainer morph as style A.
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
        return OpenContainer(
          transitionType: ContainerTransitionType.fade,
          transitionDuration: const Duration(milliseconds: 450),
          closedElevation: 0,
          closedColor: Colors.transparent,
          openColor: scheme.surface,
          closedShape: const RoundedRectangleBorder(),
          tappable: false,
          openBuilder: (context, _) => const PlayerPage(),
          closedBuilder: (context, open) => Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF3A5FA8), Color(0xFF10182E)],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              ),
            ),
            child: Material(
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
                        ArtworkView(song: song, size: 48, radius: 10),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _miniTextColumn(
                            song,
                            Colors.white,
                            Colors.white70,
                          ),
                        ),
                        const _MiniPlayButton(
                          size: 44,
                          background: Colors.transparent,
                          foreground: Colors.white,
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.skip_next,
                            color: Colors.white,
                          ),
                          onPressed: () => player.seekToNext(),
                        ),
                      ],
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
    final uiStyle = AppSettings.uiStyle;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              '界面风格',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
          RadioListTile<String>(
            value: 'classic',
            groupValue: uiStyle,
            title: const Text('现在的风格'),
            subtitle: const Text('波纹背景播放页'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setUiStyle(v);
              if (mounted) setState(() {});
            },
          ),
          RadioListTile<String>(
            value: 'md3e',
            groupValue: uiStyle,
            title: const Text('MD3E'),
            subtitle: const Text('Material 3 Expressive：波浪进度条、大块按钮、纯色背景'),
            onChanged: (v) async {
              if (v == null) return;
              await AppSettings.setUiStyle(v);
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

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with SingleTickerProviderStateMixin {
  // Pull down on the artwork to dismiss the page (mainstream-player gesture).
  double _dragOffset = 0;
  double _snapStart = 0;
  late final AnimationController _snapBack;

  @override
  void initState() {
    super.initState();
    _snapBack = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        setState(() {
          _dragOffset =
              _snapStart * (1 - Curves.easeOut.transform(_snapBack.value));
        });
      });
  }

  @override
  void dispose() {
    _snapBack.dispose();
    super.dispose();
  }

  void _onArtworkDragUpdate(DragUpdateDetails details) {
    if (_snapBack.isAnimating) _snapBack.stop();
    setState(() {
      _dragOffset = (_dragOffset + details.delta.dy).clamp(0.0, 400.0);
    });
  }

  void _onArtworkDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_dragOffset > 110 || velocity > 650) {
      Navigator.of(context).pop();
      return;
    }
    _snapStart = _dragOffset;
    _snapBack.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    final md3e = AppSettings.uiStyle == 'md3e';
    return Scaffold(
      backgroundColor: Colors.black,
      body: StreamBuilder<int?>(
        stream: player.currentIndexStream,
        builder: (context, snapshot) {
          final song = controller.currentSong;
          if (song == null) {
            return const Center(
              child: Text(
                '暂无正在播放的歌曲',
                style: TextStyle(color: Colors.white),
              ),
            );
          }
          final coverSize =
              (MediaQuery.sizeOf(context).width * 0.80).clamp(240.0, 380.0);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: _onArtworkDragUpdate,
            onVerticalDragEnd: _onArtworkDragEnd,
            child: Transform.translate(
              offset: Offset(0, _dragOffset),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Background: classic = liquid-metal ripple shader (v1.3.6);
                  // MD3E = solid expressive indigo (draft approved 2026-12-04).
                  if (md3e)
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xFF2C2CA6), Color(0xFF17175C)],
                        ),
                      ),
                    )
                  else
                    const RippleBackground(),
                  // Soft legibility gradient at the very top and bottom.
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x40000000),
                          Color(0x00000000),
                          Color(0x00000000),
                          Color(0x59000000),
                        ],
                        stops: [0.0, 0.25, 0.7, 1.0],
                      ),
                    ),
                  ),
                  SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        children: [
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              _GlassCircleButton(
                                size: 46,
                                icon: Icons.arrow_back_ios_new,
                                onPressed: () =>
                                    Navigator.of(context).pop(),
                              ),
                              const Spacer(),
                              _GlassCircleButton(
                                size: 46,
                                icon: Icons.more_horiz,
                                onPressed: () async {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => const SettingsPage(),
                                    ),
                                  );
                                  // A style switch in Settings restyles
                                  // this page immediately on return.
                                  if (mounted) setState(() {});
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          const Text(
                            'NOW PLAYING',
                            style: TextStyle(
                              color: Color(0x8CFFFFFF),
                              fontSize: 11,
                              letterSpacing: 5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 18),
                          // Cover card, crossfading on track change (artwork
                          // only, so the chrome never shakes).
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 450),
                            switchInCurve: Curves.easeOut,
                            switchOutCurve: Curves.easeIn,
                            child: _CoverCard(
                              key: ValueKey(song.id),
                              song: song,
                              size: coverSize,
                              radius: md3e ? 38 : 26,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            song.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: md3e ? 33 : 26,
                              fontWeight:
                                  md3e ? FontWeight.w800 : FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ArtistPill(artist: song.artist),
                          const SizedBox(height: 14),
                          md3e ? const WavySeekBar() : const SeekBar(),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const _GlassShuffleButton(),
                              if (md3e)
                                _GlassPillButton(
                                  icon: Icons.skip_previous,
                                  onPressed: () => player.seekToPrevious(),
                                )
                              else
                                _GlassCircleButton(
                                  size: 56,
                                  icon: Icons.skip_previous,
                                  onPressed: () => player.seekToPrevious(),
                                ),
                              _SolidPlayPauseButton(size: md3e ? 84 : 76),
                              if (md3e)
                                _GlassPillButton(
                                  icon: Icons.skip_next,
                                  onPressed: () => player.seekToNext(),
                                )
                              else
                                _GlassCircleButton(
                                  size: 56,
                                  icon: Icons.skip_next,
                                  onPressed: () => player.seekToNext(),
                                ),
                              const _GlassRepeatButton(),
                            ],
                          ),
                          const SizedBox(height: 30),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Liquid-metal ripple background (v1.3.6): a fragment shader port of the
// MetalForge "Ripple" look — flowing deep-blue chrome waves. The flow speeds
// up while music plays and eases down when paused.
// ---------------------------------------------------------------------------

class RippleBackground extends StatefulWidget {
  const RippleBackground({super.key});

  @override
  State<RippleBackground> createState() => _RippleBackgroundState();
}

class _RippleBackgroundState extends State<RippleBackground>
    with SingleTickerProviderStateMixin {
  ui.FragmentShader? _shader;
  late final AnimationController _tick;
  double _time = 0;
  double _speed = 0.3;
  double _targetSpeed = 0.3;
  StreamSubscription<PlayerState>? _stateSub;

  @override
  void initState() {
    super.initState();
    _tick = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..addListener(() {
        _speed += (_targetSpeed - _speed) * 0.04;
        setState(() => _time += 0.05 * _speed);
      });
    _tick.repeat();
    _stateSub = controller.player.playerStateStream.listen((s) {
      _targetSpeed = s.playing ? 1.0 : 0.3;
    });
    ui.FragmentProgram.fromAsset('shaders/ripple.frag').then((program) {
      if (mounted) setState(() => _shader = program.fragmentShader());
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _tick.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader == null) {
      return const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1B2A52), Color(0xFF0A0F22)],
          ),
        ),
      );
    }
    return CustomPaint(
      painter: _RipplePainter(shader, _time),
      size: Size.infinite,
    );
  }
}

class _RipplePainter extends CustomPainter {
  final ui.FragmentShader shader;
  final double time;

  _RipplePainter(this.shader, this.time);

  @override
  void paint(Canvas canvas, Size size) {
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, time);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _RipplePainter oldDelegate) =>
      oldDelegate.time != time;
}

class _CoverCard extends StatelessWidget {
  final Song song;
  final double size;
  final double radius;

  const _CoverCard({
    super.key,
    required this.song,
    required this.size,
    this.radius = 26,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 34,
            offset: Offset(0, 18),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: FutureBuilder<Uint8List?>(
          future: MediaLibrary.artwork(song),
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            if (bytes != null && bytes.isNotEmpty) {
              return Image.memory(
                bytes,
                fit: BoxFit.cover,
                width: size,
                height: size,
              );
            }
            return const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF3A5FA8), Color(0xFF10182E)],
                ),
              ),
              child: Center(
                child: Icon(
                  Icons.music_note,
                  size: 84,
                  color: Color(0x3DFFFFFF),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  final double size;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool active;

  const _GlassCircleButton({
    required this.size,
    required this.icon,
    required this.onPressed,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Material(
          color: Colors.white.withValues(alpha: active ? 0.34 : 0.16),
          shape: const CircleBorder(
            side: BorderSide(color: Color(0x33FFFFFF)),
          ),
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(
                icon,
                color: Colors.white,
                size: size * 0.52,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// MD3E transport button: a wide frosted-glass pill instead of a circle.
class _GlassPillButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;

  const _GlassPillButton({required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Material(
          color: Colors.white.withValues(alpha: 0.16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28),
            side: const BorderSide(color: Color(0x33FFFFFF)),
          ),
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: 74,
              height: 56,
              child: Icon(icon, color: Colors.white, size: 30),
            ),
          ),
        ),
      ),
    );
  }
}

class _SolidPlayPauseButton extends StatelessWidget {
  final double size;

  const _SolidPlayPauseButton({required this.size});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<PlayerState>(
      stream: player.playerStateStream,
      builder: (context, snapshot) {
        final state = snapshot.data;
        final playing = state?.playing ?? false;
        final processing = state?.processingState ?? ProcessingState.idle;
        if (processing == ProcessingState.loading) {
          return SizedBox(
            width: size,
            height: size,
            child: const Padding(
              padding: EdgeInsets.all(22),
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: Color(0xFF14213D),
              ),
            ),
          );
        }
        return Material(
          color: Colors.white,
          shape: const CircleBorder(),
          elevation: 6,
          shadowColor: const Color(0x55000000),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () async {
              if (processing == ProcessingState.completed) {
                await player.seek(Duration.zero);
              }
              if (playing) {
                await player.pause();
              } else {
                await player.play();
              }
            },
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(
                playing ? Icons.pause : Icons.play_arrow,
                size: size * 0.52,
                color: const Color(0xFF14213D),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _GlassShuffleButton extends StatelessWidget {
  const _GlassShuffleButton();

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<bool>(
      stream: player.shuffleModeEnabledStream,
      builder: (context, snapshot) {
        final enabled = snapshot.data ?? false;
        return _GlassCircleButton(
          size: 42,
          icon: Icons.shuffle,
          active: enabled,
          onPressed: () => player.setShuffleModeEnabled(!enabled),
        );
      },
    );
  }
}

class _GlassRepeatButton extends StatelessWidget {
  const _GlassRepeatButton();

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<LoopMode>(
      stream: player.loopModeStream,
      builder: (context, snapshot) {
        final mode = snapshot.data ?? LoopMode.off;
        final (icon, active) = switch (mode) {
          LoopMode.off => (Icons.repeat, false),
          LoopMode.all => (Icons.repeat, true),
          LoopMode.one => (Icons.repeat_one, true),
        };
        return _GlassCircleButton(
          size: 42,
          icon: icon,
          active: active,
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
  }
}

class _ArtistPill extends StatelessWidget {
  final String artist;

  const _ArtistPill({required this.artist});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: const Color(0x33FFFFFF)),
          ),
          child: Text(
            artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// MD3E wavy seek bar (v1.3.7): the Material 3 Expressive signature slider —
// a sine-wave track that flows while music plays and flattens when paused,
// with a chunky pill thumb. Same drag/settle contract as SeekBar: the thumb
// follows the finger while dragging, the seek commits once on release, and
// after release the thumb holds the released position until the position
// stream catches up.
// ---------------------------------------------------------------------------

class WavySeekBar extends StatefulWidget {
  const WavySeekBar({super.key});

  @override
  State<WavySeekBar> createState() => _WavySeekBarState();
}

class _WavySeekBarState extends State<WavySeekBar> {
  double? _dragMs;
  double? _settleMs;
  StreamSubscription<Duration>? _posSub;
  Timer? _settleTimer;

  @override
  void initState() {
    super.initState();
    _posSub = controller.player.positionStream.listen((pos) {
      final target = _settleMs;
      if (target != null && (pos.inMilliseconds - target).abs() < 750) {
        _settleTimer?.cancel();
        if (mounted) setState(() => _settleMs = null);
      }
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _settleTimer?.cancel();
    super.dispose();
  }

  void _commitSeek(double ms) {
    final player = controller.player;
    setState(() {
      _dragMs = null;
      _settleMs = ms;
    });
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _settleMs = null);
    });
    player.seek(Duration(milliseconds: ms.round()));
  }

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<Duration?>(
      stream: player.durationStream,
      builder: (context, durSnap) {
        final duration = durSnap.data ?? controller.currentSong?.duration ??
            Duration.zero;
        return StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, posSnap) {
            final position = posSnap.data ?? Duration.zero;
            final maxMs = duration.inMilliseconds.toDouble();
            final streamMs = maxMs <= 0
                ? 0.0
                : position.inMilliseconds
                    .clamp(0, duration.inMilliseconds)
                    .toDouble();
            final valueMs = _dragMs ?? _settleMs ?? streamMs;
            final remaining =
                duration - Duration(milliseconds: valueMs.round());
            final labelStyle = Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: Colors.white70);
            return Column(
              children: [
                StreamBuilder<PlayerState>(
                  stream: player.playerStateStream,
                  builder: (context, stateSnap) {
                    final playing = stateSnap.data?.playing ?? false;
                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth;
                        double msFromDx(double dx) => maxMs <= 0
                            ? 0.0
                            : (dx / width).clamp(0.0, 1.0) * maxMs;
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onHorizontalDragStart: maxMs <= 0
                              ? null
                              : (d) {
                                  _settleTimer?.cancel();
                                  setState(() {
                                    _settleMs = null;
                                    _dragMs = msFromDx(d.localPosition.dx);
                                  });
                                },
                          onHorizontalDragUpdate: maxMs <= 0
                              ? null
                              : (d) => setState(
                                    () => _dragMs = msFromDx(d.localPosition.dx),
                                  ),
                          onHorizontalDragEnd: maxMs <= 0
                              ? null
                              : (_) {
                                  final target = _dragMs;
                                  if (target != null) _commitSeek(target);
                                },
                          onTapDown: maxMs <= 0
                              ? null
                              : (d) => _commitSeek(msFromDx(d.localPosition.dx)),
                          child: SizedBox(
                            height: 46,
                            child: _WavyTrack(
                              progress: maxMs <= 0 ? 0 : valueMs / maxMs,
                              playing: playing,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        formatDuration(
                          Duration(milliseconds: valueMs.round()),
                        ),
                        style: labelStyle,
                      ),
                      Text(
                        '-${formatDuration(remaining.isNegative ? Duration.zero : remaining)}',
                        style: labelStyle,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _WavyTrack extends StatefulWidget {
  final double progress;
  final bool playing;

  const _WavyTrack({required this.progress, required this.playing});

  @override
  State<_WavyTrack> createState() => _WavyTrackState();
}

class _WavyTrackState extends State<_WavyTrack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _tick;
  double _phase = 0;
  double _amp = 1.5;
  double _flow = 0.18; // lerps toward 1.0 playing / 0.18 paused

  @override
  void initState() {
    super.initState();
    _tick = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..addListener(() {
        final target = widget.playing ? 1.0 : 0.18;
        _flow += (target - _flow) * 0.05;
        setState(() {
          _amp = 1.5 + 4.0 * _flow;
          _phase += 2.4 * _flow;
        });
      });
    _tick.repeat();
  }

  @override
  void dispose() {
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _WavySeekPainter(
        progress: widget.progress,
        phase: _phase,
        amp: _amp,
      ),
      size: Size.infinite,
    );
  }
}

class _WavySeekPainter extends CustomPainter {
  final double progress;
  final double phase;
  final double amp;

  const _WavySeekPainter({
    required this.progress,
    required this.phase,
    required this.amp,
  });

  static const _wavelength = 46.0;

  double _waveY(double x, double cy) =>
      cy + amp * math.sin(2 * math.pi * (x - phase) / _wavelength);

  Path _wavePath(double from, double to, double cy) {
    final path = Path();
    for (double x = from; x <= to; x += 3) {
      final y = _waveY(x, cy);
      if (x == from) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.lineTo(to, _waveY(to, cy));
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final progressX = (progress * size.width).clamp(0.0, size.width);
    canvas.drawPath(
      _wavePath(0, size.width, cy),
      Paint()
        ..color = const Color(0x59FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
    if (progressX > 0) {
      canvas.drawPath(
        _wavePath(0, progressX, cy),
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round,
      );
    }
    // Chunky pill thumb riding the wave at the progress point.
    final thumbCx =
        math.min(math.max(progressX, 15.0), math.max(15.0, size.width - 15));
    final thumb = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(thumbCx, _waveY(progressX, cy)),
        width: 30,
        height: 15,
      ),
      const Radius.circular(7.5),
    );
    canvas.drawRRect(thumb, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _WavySeekPainter old) =>
      old.progress != progress || old.phase != phase || old.amp != amp;
}

class SeekBar extends StatefulWidget {
  const SeekBar({super.key});

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  // While the user drags, the thumb follows the finger (not the position
  // stream) and the seek is committed once, on release. After release the
  // thumb keeps showing the released position until the position stream
  // catches up to it — handing over immediately made the thumb jump once
  // when the (stale) stream position took over.
  double? _dragMs;
  double? _settleMs;
  StreamSubscription<Duration>? _posSub;
  Timer? _settleTimer;

  @override
  void initState() {
    super.initState();
    _posSub = controller.player.positionStream.listen((pos) {
      final target = _settleMs;
      if (target != null && (pos.inMilliseconds - target).abs() < 750) {
        _settleTimer?.cancel();
        if (mounted) setState(() => _settleMs = null);
      }
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _settleTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<Duration?>(
      stream: player.durationStream,
      builder: (context, durSnap) {
        final duration = durSnap.data ?? controller.currentSong?.duration ??
            Duration.zero;
        return StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, posSnap) {
            final position = posSnap.data ?? Duration.zero;
            final maxMs = duration.inMilliseconds.toDouble();
            final streamMs = maxMs <= 0
                ? 0.0
                : position.inMilliseconds
                    .clamp(0, duration.inMilliseconds)
                    .toDouble();
            final valueMs = _dragMs ?? _settleMs ?? streamMs;
            final remaining = duration - Duration(milliseconds: valueMs.round());
            final labelStyle = Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: Colors.white70);
            return Column(
              children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: const Color(0x3DFFFFFF),
                    thumbColor: Colors.white,
                    overlayColor: const Color(0x1FFFFFFF),
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 7),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 14),
                  ),
                  child: Slider(
                    value: valueMs,
                  min: 0,
                  max: maxMs <= 0 ? 1 : maxMs,
                  onChangeStart: maxMs <= 0
                      ? null
                      : (v) {
                          _settleTimer?.cancel();
                          setState(() {
                            _settleMs = null;
                            _dragMs = v;
                          });
                        },
                  onChanged: maxMs <= 0
                      ? null
                      : (v) => setState(() => _dragMs = v),
                  onChangeEnd: maxMs <= 0
                      ? null
                      : (v) {
                          setState(() {
                            _dragMs = null;
                            _settleMs = v;
                          });
                          _settleTimer?.cancel();
                          _settleTimer =
                              Timer(const Duration(milliseconds: 1500), () {
                            if (mounted) setState(() => _settleMs = null);
                          });
                          player.seek(Duration(milliseconds: v.round()));
                        },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        formatDuration(
                          Duration(milliseconds: valueMs.round()),
                        ),
                        style: labelStyle,
                      ),
                      Text(
                        '-${formatDuration(remaining.isNegative ? Duration.zero : remaining)}',
                        style: labelStyle,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class ShuffleButton extends StatelessWidget {
  const ShuffleButton({super.key});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<bool>(
      stream: player.shuffleModeEnabledStream,
      builder: (context, snapshot) {
        final enabled = snapshot.data ?? false;
        return IconButton(
          icon: const Icon(Icons.shuffle),
          color: enabled ? scheme.primary : scheme.onSurfaceVariant,
          tooltip: '随机播放',
          onPressed: () => player.setShuffleModeEnabled(!enabled),
        );
      },
    );
  }
}

class RepeatButton extends StatelessWidget {
  const RepeatButton({super.key});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<LoopMode>(
      stream: player.loopModeStream,
      builder: (context, snapshot) {
        final mode = snapshot.data ?? LoopMode.off;
        final (icon, active) = switch (mode) {
          LoopMode.off => (Icons.repeat, false),
          LoopMode.all => (Icons.repeat, true),
          LoopMode.one => (Icons.repeat_one, true),
        };
        return IconButton(
          icon: Icon(icon),
          color: active ? scheme.primary : scheme.onSurfaceVariant,
          tooltip: '循环模式',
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
  }
}
