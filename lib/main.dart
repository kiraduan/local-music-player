import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';


Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'kiraduan.musicplayer.channel.audio',
    androidNotificationChannelName: '音乐播放',
    androidNotificationOngoing: true,
  );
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
            icon: const Icon(Icons.refresh),
            tooltip: '重新扫描',
            onPressed: _state == _LoadState.loading ? null : _load,
          ),
        ],
      ),
      body: _buildBody(),
      bottomNavigationBar:
          _state == _LoadState.ready ? const MiniPlayer() : null,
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
          padding: const EdgeInsets.symmetric(vertical: 12),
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
    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.06),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          leading: ArtworkView(song: song, size: 64, radius: 12),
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

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, snapshot) {
        final song = controller.currentSong;
        if (song == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        return Material(
          color: scheme.surfaceContainer,
          child: InkWell(
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const PlayerPage()),
              );
            },
            child: SafeArea(
              top: false,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Hero(
                      tag: 'artwork_${song.id}',
                      child: Material(
                        type: MaterialType.transparency,
                        child: ArtworkView(song: song, size: 44, radius: 8),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          Text(
                            song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    const PlayPauseButton(size: 40),
                    IconButton(
                      icon: const Icon(Icons.skip_next),
                      onPressed: () => player.seekToNext(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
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
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [scheme.primaryContainer, scheme.surface],
          stops: const [0.0, 0.8],
        ),
      ),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('正在播放'),
          backgroundColor: Colors.transparent,
          elevation: 0,
        ),
        body: StreamBuilder<int?>(
        stream: player.currentIndexStream,
        builder: (context, snapshot) {
          final song = controller.currentSong;
          if (song == null) {
            return const Center(child: Text('暂无正在播放的歌曲'));
          }
          // Fixed artwork size: the cover can no longer be resized (and made
          // to jitter) by height changes in the seek bar below it.
          final artSize =
              (MediaQuery.sizeOf(context).width - 56).clamp(0.0, 360.0);
          return Transform.translate(
            offset: Offset(0, _dragOffset),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.96, end: 1.0)
                          .animate(animation),
                      child: child,
                    ),
                  ),
                  child: Column(
                    key: ValueKey(song.id),
                    children: [
                      const SizedBox(height: 12),
                      Center(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onVerticalDragUpdate: _onArtworkDragUpdate,
                          onVerticalDragEnd: _onArtworkDragEnd,
                          child: SizedBox(
                            width: artSize,
                            height: artSize,
                            child: Hero(
                              tag: 'artwork_${song.id}',
                              child: Material(
                                type: MaterialType.transparency,
                                child: ArtworkView(
                                  song: song,
                                  size: artSize,
                                  radius: 24,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 28),
                      Text(
                        song.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 20),
                      const SizedBox(height: 78, child: SeekBar()),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          const ShuffleButton(),
                          IconButton(
                            iconSize: 40,
                            icon: const Icon(Icons.skip_previous),
                            onPressed: () => player.seekToPrevious(),
                          ),
                          const PlayPauseButton(size: 64),
                          IconButton(
                            iconSize: 40,
                            icon: const Icon(Icons.skip_next),
                            onPressed: () => player.seekToNext(),
                          ),
                          const RepeatButton(),
                        ],
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
        ),
      ),
    );
  }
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
            return Column(
              children: [
                Slider(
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        formatDuration(
                          Duration(milliseconds: valueMs.round()),
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text(
                        formatDuration(duration),
                        style: Theme.of(context).textTheme.bodySmall,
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
