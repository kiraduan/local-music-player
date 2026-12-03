import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:genui/genui.dart' hide formatDuration;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'main.dart';

/// AI playlist page (A2UI trial, v1.3.0).
///
/// The user describes the playlist they want; Gemini (called directly with
/// the user's own API key, stored only on this device) answers with A2UI
/// messages, which the GenUI SDK renders as a native, tappable playlist
/// card. Buttons in that card carry `playSong` / `playAll` events whose
/// context holds library song ids; those two actions are intercepted here
/// and executed locally instead of being sent back to the model.
class AiPlaylistPage extends StatefulWidget {
  final List<Song> library;

  const AiPlaylistPage({super.key, required this.library});

  @override
  State<AiPlaylistPage> createState() => _AiPlaylistPageState();
}

class _AiPlaylistPageState extends State<AiPlaylistPage> {
  static const _keyPref = 'gemini_api_key';
  // Lite first: it produced valid A2UI fastest in the local dry run;
  // the full Flash model is the fallback.
  static const _models = ['gemini-3.5-flash-lite', 'gemini-3.5-flash'];

  final TextEditingController _input = TextEditingController();
  late final SurfaceController _surfaceController;
  late final A2uiTransportAdapter _adapter;
  late final Conversation _conversation;
  late final String _systemPrompt;
  late final Map<int, Song> _byId;

  StreamSubscription<ConversationEvent>? _eventSub;
  String? _apiKey;
  String? _workingModel;
  String? _error;
  List<int> _lastPlaylistIds = const [];
  final List<Map<String, Object>> _history = [];

  static const _examples = ['来个夜跑歌单', '安静一点的，睡前听', '提神的，上班路上听', '节奏快一点的排一起'];

  @override
  void initState() {
    super.initState();
    _byId = {for (final s in widget.library) s.id: s};
    final catalog = BasicCatalogItems.asCatalog();
    _surfaceController = SurfaceController(catalogs: [catalog]);
    _adapter = A2uiTransportAdapter(onSend: _handleSend);
    _conversation = Conversation(
      controller: _surfaceController,
      transport: _adapter,
    );
    _eventSub = _conversation.events.listen((event) {
      if (event is ConversationError && mounted) {
        setState(() => _error = _friendlyError(event.error));
      }
    });
    _systemPrompt = PromptBuilder.chat(
      catalog: catalog,
      systemPromptFragments: [
        '你是一个音乐播放器里的 AI 歌单助手。用户用中文提出想要的歌单，你从用户的歌库里挑歌，'
            '用 A2UI 界面回复一张歌单卡。说明文字也放进卡片顶部的 Text 组件里，简短即可。',
        '歌单卡的要求：顶部一个"全部播放" Button，它的 action 必须是 '
            '{"event": {"name": "playAll", "context": {"songIds": [按歌单顺序列出全部歌曲id]}}}；'
            '每首歌一行，包含歌名、歌手和一个"播放" Button，按钮的 action 必须是 '
            '{"event": {"name": "playSong", "context": {"songId": 这首歌的id}}}。'
            '只能使用歌库中存在的 id，绝不编造歌曲。歌单一般 8 到 15 首。',
        _libraryFragment(),
      ],
    ).systemPromptJoined();
    _loadKey();
  }

  String _libraryFragment() {
    final songs = widget.library.take(300);
    final lines = songs.map(
      (s) =>
          'id=${s.id} 《${s.title}》 - ${s.artist}（${formatDuration(s.duration)}）',
    );
    return '用户的歌库（共 ${widget.library.length} 首）：\n${lines.join('\n')}';
  }

  Future<void> _loadKey() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _apiKey = prefs.getString(_keyPref));
  }

  Future<void> _saveKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPref, key);
    if (!mounted) return;
    setState(() {
      _apiKey = key;
      _error = null;
    });
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _conversation.dispose();
    _adapter.dispose();
    _input.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Transport: model calls + local action interception
  // ---------------------------------------------------------------------------

  Future<void> _handleSend(ChatMessage message) async {
    String text = '';
    for (final part in message.parts) {
      if (part.isUiInteractionPart) {
        final interaction = part.asUiInteractionPart!.interaction;
        if (await _tryHandleInteraction(interaction)) return;
        text = '（界面操作）$interaction';
      } else if (part is TextPart) {
        text += part.text;
      }
    }
    if (text.trim().isEmpty) return;
    await _callGemini(text);
  }

  /// Returns true when the interaction was a local playback action.
  Future<bool> _tryHandleInteraction(String interactionJson) async {
    Object? decoded;
    try {
      decoded = jsonDecode(interactionJson);
    } catch (_) {
      return false;
    }
    final (name, context) = _extractAction(decoded);
    if (name == null || context == null) return false;

    if (name == 'playAll') {
      final ids = _parseIdList(context['songIds']);
      final songs = ids.map((id) => _byId[id]).whereType<Song>().toList();
      if (songs.isEmpty) return false;
      _lastPlaylistIds = ids;
      await controller.playQueue(songs, 0);
      _toast('开始播放歌单（${songs.length} 首）');
      return true;
    }
    if (name == 'playSong') {
      final id = _parseId(context['songId']);
      final song = id == null ? null : _byId[id];
      if (song == null) return false;
      List<Song> queue;
      int start;
      if (_lastPlaylistIds.contains(id)) {
        queue = _lastPlaylistIds
            .map((i) => _byId[i])
            .whereType<Song>()
            .toList();
        start = queue.indexWhere((s) => s.id == id);
      } else {
        queue = widget.library;
        start = queue.indexWhere((s) => s.id == id);
      }
      if (start < 0) return false;
      await controller.playQueue(queue, start);
      _toast('播放：${song.title}');
      return true;
    }
    return false;
  }

  (String?, Map<String, Object?>?) _extractAction(Object? node) {
    if (node is Map) {
      final name = node['name'];
      final context = node['context'];
      if (name is String && context is Map) {
        return (name, Map<String, Object?>.from(context));
      }
      for (final value in node.values) {
        final found = _extractAction(value);
        if (found.$1 != null) return found;
      }
    } else if (node is List) {
      for (final value in node) {
        final found = _extractAction(value);
        if (found.$1 != null) return found;
      }
    }
    return (null, null);
  }

  int? _parseId(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  List<int> _parseIdList(Object? value) {
    if (value is! List) return const [];
    return value.map(_parseId).whereType<int>().toList();
  }

  Future<void> _callGemini(String userText) async {
    final key = _apiKey;
    if (key == null || key.isEmpty) {
      throw Exception('还没有填 Gemini API Key，点右上角的钥匙图标填一下。');
    }
    final userTurn = <String, Object>{
      'role': 'user',
      'parts': [
        {'text': userText},
      ],
    };
    final contents = [..._history, userTurn];
    Object? lastError;
    for (final model in _modelOrder()) {
      try {
        final responseText = await _generate(model, key, contents);
        _workingModel = model;
        _history
          ..add(userTurn)
          ..add(<String, Object>{
            'role': 'model',
            'parts': [
              {'text': responseText},
            ],
          });
        if (mounted) setState(() => _error = null);
        _adapter.addChunk(responseText);
        return;
      } catch (e) {
        lastError = e;
      }
    }
    throw Exception('Gemini 调用失败：$lastError');
  }

  List<String> _modelOrder() {
    final working = _workingModel;
    if (working == null) return _models;
    return [working, ..._models.where((m) => m != working)];
  }

  Future<String> _generate(
    String model,
    String key,
    List<Map<String, Object>> contents,
  ) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
    );
    final response = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': key,
          },
          body: jsonEncode({
            'systemInstruction': {
              'parts': [
                {'text': _systemPrompt},
              ],
            },
            'contents': contents,
            'generationConfig': {'temperature': 0.6, 'maxOutputTokens': 8192},
          }),
        )
        .timeout(const Duration(seconds: 90));
    final decoded = jsonDecode(response.body);
    if (response.statusCode != 200) {
      final message = decoded is Map && decoded['error'] is Map
          ? decoded['error']['message']
          : response.body;
      throw Exception('HTTP ${response.statusCode}: $message');
    }
    final candidates = (decoded as Map)['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('模型没有返回内容（可能被安全策略拦截）');
    }
    final parts =
        ((candidates.first as Map)['content'] as Map)['parts'] as List;
    final text = parts
        .map((p) => (p as Map)['text'] as String? ?? '')
        .join('\n');
    if (text.trim().isEmpty) throw Exception('模型返回了空内容');
    return text;
  }

  String _friendlyError(Object exception) {
    final raw = exception.toString();
    return raw.replaceFirst('Exception: ', '');
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  Future<void> _send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _input.clear();
    setState(() => _error = null);
    await _conversation.sendRequest(ChatMessage.user(trimmed));
  }

  Future<void> _showKeyDialog() async {
    final controller = TextEditingController(text: _apiKey ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Gemini API Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '在 aistudio.google.com 免费申请，粘贴到这里。只保存在这台手机上，不会上传到别处。',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'AIza…',
              ),
              autocorrect: false,
              enableSuggestions: false,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null && result.isNotEmpty) {
      await _saveKey(result);
      _toast('Key 已保存');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 歌单'),
        actions: [
          IconButton(
            icon: const Icon(Icons.key_outlined),
            tooltip: '设置 Gemini API Key',
            onPressed: _showKeyDialog,
          ),
        ],
      ),
      body: _apiKey == null ? _buildSetup(scheme) : _buildMain(scheme),
    );
  }

  Widget _buildSetup(ColorScheme scheme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_awesome, size: 64, color: scheme.primary),
            const SizedBox(height: 16),
            const Text(
              '说一句话，AI 从你的歌库里挑歌，生成一张能直接点的歌单卡。',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              '需要一个免费的 Gemini API Key（用你自己的 Google 账号申请）。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _showKeyDialog,
              icon: const Icon(Icons.key_outlined),
              label: const Text('填入 API Key'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMain(ColorScheme scheme) {
    if (widget.library.isEmpty) {
      return const Center(child: Text('歌库是空的，先扫描到歌曲再来试。'));
    }
    return Column(
      children: [
        Expanded(
          child: ValueListenableBuilder<ConversationState>(
            valueListenable: _conversation.state,
            builder: (context, state, _) {
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (state.isWaiting)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 12),
                          Text('AI 正在排歌单…'),
                        ],
                      ),
                    ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Material(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            _error!,
                            style: TextStyle(color: scheme.onErrorContainer),
                          ),
                        ),
                      ),
                    ),
                  if (state.surfaces.isEmpty && !state.isWaiting)
                    _buildHint(scheme),
                  for (final id in state.surfaces.reversed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Surface(
                        surfaceContext: _surfaceController.contextFor(id),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    decoration: InputDecoration(
                      hintText: '想要什么样的歌单？',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    textInputAction: TextInputAction.send,
                    onSubmitted: _send,
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  icon: const Icon(Icons.send),
                  onPressed: () => _send(_input.text),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHint(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '试试这样说：',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final example in _examples)
              ActionChip(
                label: Text(example),
                onPressed: () => _send(example),
              ),
          ],
        ),
      ],
    );
  }
}
