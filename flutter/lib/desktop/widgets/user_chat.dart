import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as direct;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../../utils/http_service.dart' as http;
import 'chat_audio.dart';

const _maxFileBytes = 20 * 1024 * 1024;
const _maxVoiceSeconds = 180;

const _fontSizeKey = 'bizdesk-chat-font-size';
const _fontFamilyKey = 'bizdesk-chat-font';
const _fontSizes = <double>[12, 14, 16, 18, 20, 24];
const _fontFamilies = <String>[
  '',
  'Segoe UI',
  'Arial',
  'Calibri',
  'Verdana',
  'Times New Roman',
  'Consolas',
  'Comic Sans MS',
];
const _emojiFallback = ['Segoe UI Emoji', 'Noto Color Emoji'];

// Klavye kısa yolları: ":)" yazınca 🙂 olur.
const _emoticons = <String, String>{
  ':)': '🙂',
  ':-)': '🙂',
  '=)': '🙂',
  ':(': '🙁',
  ':-(': '🙁',
  ":'(": '😢',
  ':D': '😃',
  ':-D': '😃',
  ';)': '😉',
  ';-)': '😉',
  ':P': '😛',
  ':p': '😛',
  ':-P': '😛',
  ':O': '😮',
  ':o': '😮',
  ':*': '😘',
  ':|': '😐',
  '<3': '❤️',
  'B)': '😎',
  '(y)': '👍',
  '(Y)': '👍',
  '(n)': '👎',
  '(N)': '👎',
};

final _emoticonKeys = (_emoticons.keys.toList()
  ..sort((a, b) => b.length.compareTo(a.length)));
final _emoticonPattern = RegExp(
    '(?<=^|\\s)(${_emoticonKeys.map(RegExp.escape).join('|')})(?=\\s|\$)');

String _replaceEmoticons(String text) =>
    text.replaceAllMapped(_emoticonPattern, (m) => _emoticons[m[0]!]!);

/// Metnin sonu bir kısa yolsa onu emojiyle değiştirilmiş hâli, değilse `null`.
String? _liveEmoticon(String text) {
  for (final key in _emoticonKeys) {
    if (!text.endsWith(key)) continue;
    final before = text.length - key.length;
    if (before == 0 || RegExp(r'\s').hasMatch(text[before - 1])) {
      return text.substring(0, before) + _emoticons[key]!;
    }
  }
  return null;
}

const _emojis = [
  '😀', '😃', '😄', '😁', '😅', '😂', '🤣', '😊', '🙂', '😉', //
  '😍', '😘', '😎', '🤩', '🥳', '🤔', '🤨', '😐', '🙄', '😏',
  '😴', '😮', '😯', '😲', '😳', '🥺', '😢', '😭', '😤', '😠',
  '😡', '🤯', '😱', '😨', '😓', '🤗', '🤭', '🤫', '😬', '🤒',
  '👍', '👎', '👌', '✌️', '🤞', '👏', '🙌', '🙏', '🤝', '💪',
  '👋', '☝️', '👇', '👉', '👈', '❤️', '💔', '🔥', '✨', '🎉',
  '✅', '❌', '⚠️', '❓', '❗', '⏳', '⏰', '☕', '🚀', '🐞',
  '💻', '🖥️', '🖨️', '📱', '📞', '📧', '📎', '📁', '🔒', '🔑',
];

// Çalıştırılabilir olmayan türler doğrudan açılabilir; diğerleri yalnızca klasörde gösterilir.
const _openableExtensions = {
  '.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp', //
  '.pdf', '.txt', '.log', '.docx', '.xlsx', '.pptx', '.odt', '.ods', '.odp',
  '.mp4', '.mp3', '.wav', '.zip',
};

String _safeFileName(String raw) {
  var name = raw
      .split(RegExp(r'[\\/]'))
      .last
      .replaceAll(
          RegExp(r'[\x00-\x1f<>:"|?*‪-‮⁦-⁩]'), '_')
      .replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
  if (name.isEmpty) name = 'dosya';
  if (RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\.|$)', caseSensitive: false)
      .hasMatch(name)) {
    name = '_$name';
  }
  if (name.length > 150) name = name.substring(name.length - 150);
  return name;
}

String _sizeText(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _clock(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

// Personel arası doğrudan sohbet (panel üzerinden, uzak oturum gerekmez).
class UserChat {
  static final RxMap<String, int> unread = <String, int>{}.obs;
  static String? openWith;

  static Future<Uri> _uri(String path, [Map<String, String>? q]) async {
    final base = Uri.parse("${await bind.mainGetApiServer()}$path");
    return Uri(
        scheme: base.scheme,
        host: base.host,
        port: base.port,
        path: base.path,
        queryParameters: q);
  }

  static Map<String, String> _jsonHeaders() =>
      {...getHttpHeaders(), 'Content-Type': 'application/json'};

  static Future<void> pollUnread() async {
    try {
      final resp = await http.get(await _uri('/api/chat/unread'),
          headers: getHttpHeaders());
      if (resp.statusCode != 200) return;
      final json = jsonDecode(decode_http_response(resp));
      final counts = <String, int>{};
      if (json is Map && json['counts'] is Map) {
        (json['counts'] as Map)
            .forEach((k, v) => counts[k.toString()] = (v as num).toInt());
      }
      final nudges = json is Map && json['nudges'] is List
          ? (json['nudges'] as List).map((e) => e.toString()).toSet()
          : <String>{};
      final senders = counts.entries
          .where((e) => e.value > (unread[e.key] ?? 0) && e.key != openWith)
          .map((e) => e.key)
          .toList();
      unread.value = counts;
      if (senders.isNotEmpty) {
        final nudgedBy = senders.where(nudges.contains).toList();
        if (nudgedBy.isNotEmpty) {
          showToast('${nudgedBy.join(', ')} size titreşim gönderdi');
          ChatAudio.notify(
              'Bizmed Destek', '${nudgedBy.join(', ')} size titreşim gönderdi!',
              sound: !muted, onClick: () => requestOpen(nudgedBy.first));
          shakeWindow();
        } else {
          showToast('Yeni mesajınız var');
          ChatAudio.notify('Bizmed Destek',
              '${senders.join(', ')}: yeni mesaj gönderdi',
              sound: !muted, onClick: () => requestOpen(senders.first));
        }
      }
    } catch (e) {
      debugPrint('chat unread: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> fetch(String peer,
      {int after = 0, void Function(int readUpto, bool typing)? onMeta}) async {
    try {
      final resp = await http.get(
          await _uri('/api/chat',
              {'peer': peer, if (after > 0) 'after': '$after'}),
          headers: getHttpHeaders());
      if (resp.statusCode != 200) return [];
      final json = jsonDecode(decode_http_response(resp));
      if (json is Map && onMeta != null) {
        onMeta(((json['read_upto'] ?? 0) as num).toInt(),
            json['typing'] == true);
      }
      if (json is Map && json['data'] is List) {
        return (json['data'] as List).cast<Map<String, dynamic>>();
      }
    } catch (e) {
      debugPrint('chat fetch: $e');
    }
    return [];
  }

  /// Başarılıysa `null`, değilse gösterilecek hata.
  static Future<String?> sendNudge(String peer) async {
    try {
      final resp = await http.post(await _uri('/api/chat'),
          headers: _jsonHeaders(),
          body: jsonEncode({'to': peer, 'kind': 'nudge'}));
      if (resp.statusCode == 200) return null;
      if (resp.statusCode == 429) return 'Çok sık titreşim gönderiyorsunuz, biraz bekleyin';
      return 'Titreşim gönderilemedi';
    } catch (e) {
      debugPrint('chat nudge: $e');
      return 'Titreşim gönderilemedi';
    }
  }

  /// Bildirime tıklanınca sohbeti açması istenen kullanıcı (UsersPanel dinler).
  static final Rxn<String> openRequest = Rxn<String>();

  static Future<void> requestOpen(String name) async {
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      debugPrint('bring to front: $e');
    }
    openRequest.value = null;
    openRequest.value = name;
  }

  static bool _shaking = false;

  /// Uygulama penceresini kısa süre titretir ve öne getirir.
  static Future<void> shakeWindow() async {
    if (_shaking) return;
    _shaking = true;
    try {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      final origin = await windowManager.getPosition();
      for (var i = 0; i < 14; i++) {
        final dx = i.isEven ? 12.0 : -12.0;
        final dy = (i % 4 < 2) ? 5.0 : -5.0;
        await windowManager.setPosition(origin + Offset(dx, dy));
        await Future.delayed(const Duration(milliseconds: 40));
      }
      await windowManager.setPosition(origin);
    } catch (e) {
      debugPrint('shake window: $e');
    } finally {
      _shaking = false;
    }
  }

  static Future<bool> send(String peer, String text, {String? replyTo}) async {
    try {
      final resp = await http.post(await _uri('/api/chat'),
          headers: _jsonHeaders(),
          body: jsonEncode({
            'to': peer,
            'text': text,
            if (replyTo != null) 'reply_to': replyTo,
          }));
      return resp.statusCode == 200;
    } catch (e) {
      debugPrint('chat send: $e');
      return false;
    }
  }

  /// "Yazıyor…" bilgisi; hata olursa sessizce geçilir.
  static Future<void> sendTyping(String peer) async {
    try {
      await http.post(await _uri('/api/chat/typing'),
          headers: _jsonHeaders(), body: jsonEncode({'to': peer}));
    } catch (_) {}
  }

  static const _muteKey = 'bizdesk-chat-mute';
  static bool get muted => bind.mainGetLocalOption(key: _muteKey) == 'Y';
  static void setMuted(bool value) =>
      bind.mainSetLocalOption(key: _muteKey, value: value ? 'Y' : '');

  // Dosya aktarımı olağan 30 saniyelik istek sınırını aşabilir. Vekil sunucu
  // ayarlıysa uygulamanın kendi HTTP yolu kullanılır.
  static Future<http.Response> _transfer(Uri uri, {String? body}) async {
    if (await bind.mainGetProxyStatus()) {
      return body == null
          ? await http.get(uri, headers: getHttpHeaders())
          : await http.post(uri, headers: _jsonHeaders(), body: body);
    }
    final request = body == null
        ? direct.get(uri, headers: getHttpHeaders())
        : direct.post(uri, headers: _jsonHeaders(), body: body);
    return await request.timeout(const Duration(minutes: 5));
  }

  /// Başarılıysa `null`, değilse gösterilecek hata.
  static Future<String?> sendFile(String peer, String name, List<int> bytes,
      {String kind = 'file', int durationMs = 0}) async {
    try {
      final resp = await _transfer(await _uri('/api/chat/file'),
          body: jsonEncode({
            'to': peer,
            'kind': kind,
            'name': name,
            'duration': durationMs,
            'data': base64Encode(bytes),
          }));
      if (resp.statusCode == 200) return null;
      if (resp.statusCode == 413) return 'Dosya çok büyük';
      return 'HTTP ${resp.statusCode}';
    } catch (e) {
      debugPrint('chat send file: $e');
      return 'bağlantı hatası';
    }
  }

  static Future<List<int>?> download(String messageId) async {
    try {
      final resp =
          await _transfer(await _uri('/api/chat/file', {'id': messageId}));
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(decode_http_response(resp));
      return base64Decode(json['data'] as String);
    } catch (e) {
      debugPrint('chat download: $e');
      return null;
    }
  }

  static void open(BuildContext context, UserPayload user) {
    openWith = user.name;
    unread.remove(user.name);
    showDialog(
      context: context,
      builder: (_) => _ChatDialog(user: user),
    ).whenComplete(() => openWith = null);
  }
}

class _ChatDialog extends StatefulWidget {
  final UserPayload user;
  const _ChatDialog({required this.user});

  @override
  State<_ChatDialog> createState() => _ChatDialogState();
}

class _ChatDialogState extends State<_ChatDialog> {
  final _msgs = <Map<String, dynamic>>[];
  final _saved = <String, String>{};
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  Timer? _timer;
  int _last = 0;
  bool _loading = false;
  bool _loadedOnce = false;
  int _readUpto = 0;
  bool _peerTyping = false;
  Map<String, dynamic>? _replyTo;
  DateTime _typingSent = DateTime.fromMillisecondsSinceEpoch(0);
  bool _sendingText = false;
  bool _showEmoji = false;
  bool _dragging = false;
  String _status = '';

  double _fontSize = 14;
  String _fontFamily = '';

  // Sesli mesaj: kaydediliyor ya da gönderilmeyi bekliyor.
  bool _recording = false;
  String _voicePath = '';
  int _voiceSeconds = 0;
  Timer? _voiceTimer;
  final Stopwatch _voiceClock = Stopwatch();

  String _playing = '';
  Timer? _playTimer;

  @override
  void initState() {
    super.initState();
    final size =
        double.tryParse(bind.mainGetLocalOption(key: _fontSizeKey)) ?? 14;
    _fontSize = _fontSizes.contains(size) ? size : 14;
    final family = bind.mainGetLocalOption(key: _fontFamilyKey);
    _fontFamily = _fontFamilies.contains(family) ? family : '';
    _load();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _voiceTimer?.cancel();
    _playTimer?.cancel();
    if (_recording) ChatAudio.cancelRecording();
    if (_playing.isNotEmpty) ChatAudio.stopPlaying();
    _deleteVoiceFile();
    _ctrl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      var readUpto = _readUpto;
      var typing = _peerTyping;
      final rows = await UserChat.fetch(widget.user.name,
          after: _last, onMeta: (r, t) {
        readUpto = r;
        typing = t;
      });
      if (!mounted) return;
      if (readUpto != _readUpto || typing != _peerTyping) {
        setState(() {
          _readUpto = readUpto;
          _peerTyping = typing;
        });
        if (typing) _toBottom();
      }
      if (rows.isEmpty) return;
      var added = false;
      var nudged = false;
      setState(() {
        for (final r in rows) {
          if (_msgs.any((m) => m['id'] == r['id'])) continue;
          _msgs.add(r);
          added = true;
          if (_loadedOnce && r['kind'] == 'nudge' && r['mine'] != true) {
            nudged = true;
          }
          final ts = (r['ts'] as num).toInt();
          if (ts > _last) _last = ts;
        }
      });
      UserChat.unread.remove(widget.user.name);
      if (added) _toBottom();
      if (nudged) {
        ChatAudio.notify(
            'Bizmed Destek', '${widget.user.name} size titreşim gönderdi!',
            sound: !UserChat.muted,
            onClick: () => UserChat.requestOpen(widget.user.name));
        UserChat.shakeWindow();
      }
    } finally {
      _loading = false;
      _loadedOnce = true;
    }
  }

  void _toBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  // Enter gönderir, Shift+Enter alt satıra geçer.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    if (pressed.contains(LogicalKeyboardKey.shiftLeft) ||
        pressed.contains(LogicalKeyboardKey.shiftRight)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _send();
    return KeyEventResult.handled;
  }

  Future<void> _send() async {
    final text = _replaceEmoticons(_ctrl.text.trim());
    if (text.isEmpty || _sendingText) return;
    _sendingText = true;
    final reply = _replyTo;
    _ctrl.clear();
    setState(() {
      _showEmoji = false;
      _replyTo = null;
    });
    _focus.requestFocus();
    try {
      if (!await UserChat.send(widget.user.name, text,
          replyTo: reply?['id']?.toString())) {
        showToast('Mesaj gönderilemedi');
        if (mounted && _ctrl.text.isEmpty) _ctrl.text = text;
        if (mounted) setState(() => _replyTo = reply);
        return;
      }
    } finally {
      _sendingText = false;
    }
    if (mounted) await _load();
  }

  // Yazarken kısa yollar (:) :D ...) emojiye dönüşür; karşı tarafa "yazıyor…" gider.
  void _onChanged(String text) {
    final converted = _liveEmoticon(text);
    if (converted != null) {
      _ctrl.value = TextEditingValue(
          text: converted,
          selection: TextSelection.collapsed(offset: converted.length));
    }
    if (text.isNotEmpty &&
        DateTime.now().difference(_typingSent) > const Duration(seconds: 3)) {
      _typingSent = DateTime.now();
      UserChat.sendTyping(widget.user.name);
    }
  }

  Future<void> _nudge() async {
    final error = await UserChat.sendNudge(widget.user.name);
    if (error != null) {
      showToast(error);
      return;
    }
    if (mounted) await _load();
  }

  void _insertEmoji(String emoji) {
    final value = _ctrl.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(selection.start, selection.end, emoji);
    if (text.length > 2000) return;
    _ctrl.value = TextEditingValue(
        text: text,
        selection:
            TextSelection.collapsed(offset: selection.start + emoji.length));
    _focus.requestFocus();
  }

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
        allowMultiple: true, dialogTitle: 'Gönderilecek dosyayı seçin');
    if (result == null) return;
    await _sendPaths(
        result.files.map((f) => f.path).whereType<String>().toList());
  }

  Future<void> _sendPaths(List<String> paths) async {
    if (_status.isNotEmpty) {
      showToast('Önceki gönderim sürüyor');
      return;
    }
    for (final path in paths) {
      if (!mounted) return;
      final name = p.basename(path);
      try {
        if (await FileSystemEntity.isDirectory(path)) {
          showToast('Klasör gönderilemez: $name');
          continue;
        }
        final file = File(path);
        final length = await file.length();
        if (length == 0) {
          showToast('Boş dosya gönderilemez: $name');
          continue;
        }
        if (length > _maxFileBytes) {
          showToast('$name 20 MB sınırını aşıyor');
          continue;
        }
        if (!mounted) return;
        setState(() => _status = 'Gönderiliyor: $name');
        final error = await UserChat.sendFile(
            widget.user.name, name, await file.readAsBytes());
        if (error != null) showToast('$name gönderilemedi: $error');
      } catch (e) {
        showToast('$name okunamadı');
        debugPrint('chat file: $e');
      }
    }
    if (!mounted) return;
    setState(() => _status = '');
    await _load();
  }

  Future<void> _startVoice() async {
    _stopPlayback();
    final path = p.join(Directory.systemTemp.path,
        'bizdesk-ses-${DateTime.now().millisecondsSinceEpoch}.wav');
    try {
      await ChatAudio.startRecording(path);
    } catch (e) {
      debugPrint('chat record: $e');
      showToast('Ses kaydı başlatılamadı. Mikrofonu ve mikrofon iznini denetleyin.');
      return;
    }
    if (!mounted) {
      ChatAudio.cancelRecording();
      return;
    }
    _voiceClock
      ..reset()
      ..start();
    setState(() {
      _recording = true;
      _voicePath = path;
      _voiceSeconds = 0;
      _showEmoji = false;
    });
    _voiceTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      setState(() => _voiceSeconds = _voiceClock.elapsed.inSeconds);
      // Süre dolunca kayıt durur; gönderme yine kullanıcının onayıyla olur.
      if (_voiceSeconds >= _maxVoiceSeconds) _finishRecording();
    });
  }

  Future<bool> _finishRecording() async {
    if (!_recording) return true;
    _voiceTimer?.cancel();
    _voiceClock.stop();
    setState(() => _recording = false);
    try {
      await ChatAudio.stopRecording();
      return true;
    } catch (e) {
      debugPrint('chat record stop: $e');
      showToast('Ses kaydı kaydedilemedi');
      _discardVoice();
      return false;
    }
  }

  void _deleteVoiceFile() {
    if (_voicePath.isEmpty) return;
    try {
      File(_voicePath).deleteSync();
    } catch (_) {}
  }

  void _discardVoice() {
    _voiceTimer?.cancel();
    if (_recording) ChatAudio.cancelRecording();
    _deleteVoiceFile();
    if (!mounted) return;
    setState(() {
      _recording = false;
      _voicePath = '';
    });
  }

  Future<void> _sendVoice() async {
    if (_status.isNotEmpty) return;
    if (!await _finishRecording() || !mounted) return;
    List<int> bytes;
    try {
      bytes = await File(_voicePath).readAsBytes();
    } catch (_) {
      bytes = const [];
    }
    if (bytes.length < 1024) {
      showToast('Ses kaydı boş. Mikrofonu denetleyin.');
      _discardVoice();
      return;
    }
    if (!mounted) return;
    setState(() => _status = 'Sesli mesaj gönderiliyor');
    final error = await UserChat.sendFile(
        widget.user.name, 'sesli-mesaj.wav', bytes,
        kind: 'voice', durationMs: _voiceClock.elapsedMilliseconds);
    if (!mounted) return;
    setState(() => _status = '');
    if (error != null) {
      // Kayıt silinmez; yeniden gönderilebilir.
      showToast('Sesli mesaj gönderilemedi: $error');
      return;
    }
    _discardVoice();
    await _load();
  }

  void _stopPlayback() {
    _playTimer?.cancel();
    if (_playing.isEmpty) return;
    ChatAudio.stopPlaying();
    if (mounted) setState(() => _playing = '');
  }

  Future<void> _togglePlay(String id) async {
    if (_recording) return;
    if (_playing == id) {
      _stopPlayback();
      return;
    }
    _stopPlayback();
    setState(() => _playing = id);
    try {
      final path = p.join(
          Directory.systemTemp.path, 'bizdesk-dinle-${_safeFileName(id)}.wav');
      if (!await File(path).exists()) {
        final bytes = await UserChat.download(id);
        if (bytes == null) throw Exception('indirilemedi');
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (!mounted || _playing != id) return;
      await ChatAudio.play(path);
      _playTimer = Timer.periodic(const Duration(milliseconds: 400), (_) {
        if (!ChatAudio.isPlaying()) _stopPlayback();
      });
    } catch (e) {
      debugPrint('chat play: $e');
      showToast('Sesli mesaj çalınamadı');
      _stopPlayback();
    }
  }

  Future<void> _saveFile(Map<String, dynamic> m) async {
    final id = m['id'].toString();
    if (_status.isNotEmpty) return;
    final name = _safeFileName((m['name'] ?? 'dosya').toString());
    setState(() => _status = 'İndiriliyor: $name');
    try {
      final bytes = await UserChat.download(id);
      if (bytes == null) throw Exception('indirilemedi');
      final base = await getDownloadsDirectory() ?? Directory.systemTemp;
      final folder = Directory(p.join(base.path, 'BizmedDestek'));
      await folder.create(recursive: true);
      var path = p.join(folder.path, name);
      for (var i = 1; await File(path).exists(); i++) {
        path = p.join(folder.path,
            '${p.basenameWithoutExtension(name)} ($i)${p.extension(name)}');
      }
      await File(path).writeAsBytes(bytes, flush: true);
      if (isWindows) {
        // Windows'un "internetten indirildi" işareti: Office korumalı görünümde açar.
        try {
          await File('$path:Zone.Identifier')
              .writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
        } catch (_) {}
      }
      _saved[id] = path;
      showToast('İndirildi: $path');
    } catch (e) {
      debugPrint('chat save: $e');
      showToast('Dosya indirilemedi');
    }
    if (mounted) setState(() => _status = '');
  }

  Future<void> _showInFolder(String path) async {
    try {
      if (isWindows) {
        await Process.start('explorer.exe', ['/select,', path]);
      } else {
        await launchUrl(Uri.file(p.dirname(path)));
      }
    } catch (e) {
      debugPrint('chat folder: $e');
    }
  }

  TextStyle _messageStyle(Color? color) => TextStyle(
        color: color,
        fontSize: _fontSize,
        fontFamily: _fontFamily.isEmpty ? null : _fontFamily,
        fontFamilyFallback: _emojiFallback,
      );

  Widget _link(String label, Color? color, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(right: 12, top: 4),
          child: Text(label,
              style: TextStyle(
                  color: color,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline)),
        ),
      );

  Widget _content(Map<String, dynamic> m, Color? textColor) {
    final id = m['id'].toString();
    final kind = (m['kind'] ?? 'text').toString();
    if (kind == 'nudge') {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.vibration, size: 20, color: textColor),
        const SizedBox(width: 6),
        Text(m['mine'] == true ? 'Titreşim gönderildi' : 'Size titreşim gönderdi',
            style: _messageStyle(textColor)
                .copyWith(fontStyle: FontStyle.italic)),
      ]);
    }
    if (kind == 'voice') {
      final seconds = (((m['duration'] ?? 0) as num) / 1000).round();
      return Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: _playing == id ? 'Durdur' : 'Dinle',
          onPressed: () => _togglePlay(id),
          icon: Icon(
              _playing == id ? Icons.stop_circle : Icons.play_circle_fill,
              size: 28,
              color: textColor),
        ),
        Text('Sesli mesaj  ${_clock(seconds)}',
            style: _messageStyle(textColor)),
      ]);
    }
    if (kind == 'file') {
      final name = (m['name'] ?? 'dosya').toString();
      final path = _saved[id];
      final openable = path != null &&
          _openableExtensions.contains(p.extension(path).toLowerCase());
      return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.insert_drive_file_outlined,
                  size: 20, color: textColor),
              const SizedBox(width: 6),
              Flexible(child: Text(name, style: _messageStyle(textColor))),
            ]),
            Text(_sizeText(((m['size'] ?? 0) as num).toInt()),
                style: TextStyle(fontSize: 11, color: textColor)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (path == null) _link('İndir', textColor, () => _saveFile(m)),
              if (openable)
                _link('Aç', textColor, () => launchUrl(Uri.file(path!))),
              if (path != null)
                _link('Klasörde göster', textColor, () => _showInFolder(path)),
            ]),
          ]);
    }
    return SelectableText(m['text'].toString(),
        style: _messageStyle(textColor));
  }

  Widget _bubble(Map<String, dynamic> m) {
    final color = Theme.of(context).colorScheme;
    final mine = m['mine'] == true;
    final time =
        DateTime.fromMillisecondsSinceEpoch((m['ts'] as num).toInt()).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final now = DateTime.now();
    final today = time.year == now.year &&
        time.month == now.month &&
        time.day == now.day;
    final stamp =
        '${today ? '' : '${two(time.day)}.${two(time.month)} '}${two(time.hour)}:${two(time.minute)}';
    final read = mine && (m['ts'] as num).toInt() <= _readUpto;
    final subtle = mine ? Colors.white70 : Theme.of(context).hintColor;
    final reply = m['reply'];
    final bubble = Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      constraints: const BoxConstraints(maxWidth: 400),
      decoration: BoxDecoration(
        color:
            mine ? MyTheme.accent.withOpacity(0.85) : color.surfaceVariant,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (reply is Map)
            _quote(reply.cast<String, dynamic>(),
                mine ? Colors.white : null, subtle),
          _content(m, mine ? Colors.white : null),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Text(stamp, style: TextStyle(fontSize: 10, color: subtle)),
            if (mine) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: read ? 'Okundu' : 'Gönderildi',
                child: Icon(read ? Icons.done_all : Icons.done,
                    size: 13, color: read ? Colors.lightBlueAccent : subtle),
              ),
            ],
          ]),
        ],
      ),
    );
    final replyButton = IconButton(
      tooltip: 'Yanıtla',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      onPressed: () {
        setState(() => _replyTo = m);
        _focus.requestFocus();
      },
      icon: Icon(Icons.reply, size: 16, color: Theme.of(context).hintColor),
    );
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: mine
            ? [replyButton, Flexible(child: bubble)]
            : [Flexible(child: bubble), replyButton],
      ),
    );
  }

  /// Yanıtlanan mesajın kısa özeti.
  String _snippet(Map<String, dynamic> m) {
    switch ((m['kind'] ?? 'text').toString()) {
      case 'voice':
        return 'Sesli mesaj';
      case 'file':
        return 'Dosya: ${(m['name'] ?? '').toString()}';
      case 'nudge':
        return 'Titreşim';
      default:
        return (m['text'] ?? '').toString();
    }
  }

  Widget _quote(Map<String, dynamic> reply, Color? textColor, Color bar) {
    final who = reply['mine'] == true
        ? 'Siz'
        : widget.user.displayNameOrName;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.only(left: 8),
      decoration:
          BoxDecoration(border: Border(left: BorderSide(color: bar, width: 3))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(who,
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w600, color: textColor)),
          Text(_snippet(reply),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12,
                  color: textColor?.withOpacity(0.85),
                  fontFamilyFallback: _emojiFallback)),
        ],
      ),
    );
  }

  Widget _fontMenu() {
    return PopupMenuButton<String>(
      tooltip: 'Yazı tipi ve boyutu',
      icon: const Icon(Icons.text_fields, size: 20),
      onSelected: (value) {
        final choice = value.substring(2);
        if (value.startsWith('s:')) {
          setState(() => _fontSize = double.parse(choice));
          bind.mainSetLocalOption(key: _fontSizeKey, value: choice);
        } else {
          setState(() => _fontFamily = choice);
          bind.mainSetLocalOption(key: _fontFamilyKey, value: choice);
        }
        _toBottom();
      },
      itemBuilder: (_) => [
        const PopupMenuItem<String>(
            enabled: false, height: 28, child: Text('Yazı boyutu')),
        for (final size in _fontSizes)
          CheckedPopupMenuItem<String>(
              value: 's:${size.toInt()}',
              checked: size == _fontSize,
              height: 32,
              child: Text('${size.toInt()}')),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(
            enabled: false, height: 28, child: Text('Yazı tipi')),
        for (final family in _fontFamilies)
          CheckedPopupMenuItem<String>(
              value: 'f:$family',
              checked: family == _fontFamily,
              height: 32,
              child: Text(family.isEmpty ? 'Varsayılan' : family,
                  style:
                      TextStyle(fontFamily: family.isEmpty ? null : family))),
      ],
    );
  }

  Widget _emojiPanel() {
    return Container(
      height: 150,
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).dividerColor),
          borderRadius: BorderRadius.circular(8)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(4),
        child: Wrap(
          children: [
            for (final emoji in _emojis)
              InkWell(
                canRequestFocus: false,
                onTap: () => _insertEmoji(emoji),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Text(emoji,
                      style: const TextStyle(
                          fontSize: 20, fontFamilyFallback: _emojiFallback)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _voiceBar() {
    return Row(children: [
      Icon(_recording ? Icons.fiber_manual_record : Icons.mic,
          color: _recording ? Colors.red : null, size: 18),
      const SizedBox(width: 8),
      Expanded(
          child: Text(_recording
              ? 'Kaydediliyor  ${_clock(_voiceSeconds)}'
              : 'Kayıt hazır  ${_clock(_voiceSeconds)}')),
      TextButton(
          onPressed: _status.isEmpty ? _discardVoice : null,
          child: const Text('İptal')),
      const SizedBox(width: 8),
      ElevatedButton(
          onPressed: _status.isEmpty ? _sendVoice : null,
          child: const Text('Gönder')),
    ]);
  }

  Widget _inputBar() {
    final replying = _replyTo;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (replying != null)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.only(left: 8),
          decoration: BoxDecoration(
              border: Border(
                  left: BorderSide(color: MyTheme.accent, width: 3))),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      replying['mine'] == true
                          ? 'Kendinize yanıt'
                          : '${widget.user.displayNameOrName} kişisine yanıt',
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w600)),
                  Text(_snippet(replying),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).hintColor,
                          fontFamilyFallback: _emojiFallback)),
                ],
              ),
            ),
            IconButton(
                tooltip: 'Yanıtı iptal et',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _replyTo = null),
                icon: const Icon(Icons.close, size: 16)),
          ]),
        ),
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: TextField(
            controller: _ctrl,
            focusNode: _focus,
            autofocus: true,
            maxLength: 2000,
            minLines: 1,
            maxLines: 5,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            style: _messageStyle(null),
            onChanged: _onChanged,
            decoration: const InputDecoration(
                hintText: 'Mesaj yazın…',
                counterText: '',
                isDense: true,
                border: OutlineInputBorder()),
          ),
        ),
        const SizedBox(width: 8),
        ElevatedButton(onPressed: _send, child: const Text('Gönder')),
      ]),
      Row(children: [
        IconButton(
            tooltip: 'Emoji',
            onPressed: () => setState(() => _showEmoji = !_showEmoji),
            icon: const Icon(Icons.emoji_emotions_outlined, size: 20)),
        IconButton(
            tooltip: 'Dosya veya belge gönder (en çok 20 MB)',
            onPressed: _status.isEmpty ? _pickFiles : null,
            icon: const Icon(Icons.attach_file, size: 20)),
        IconButton(
            tooltip: 'Sesli mesaj kaydet',
            onPressed: _status.isEmpty ? _startVoice : null,
            icon: const Icon(Icons.mic_none, size: 20)),
        IconButton(
            tooltip: 'Titreşim gönder (karşı tarafın ekranını titretir)',
            onPressed: _nudge,
            icon: const Icon(Icons.vibration, size: 20)),
        IconButton(
            tooltip: UserChat.muted
                ? 'Bildirim sesi kapalı (açmak için tıklayın)'
                : 'Bildirim sesi açık (kapatmak için tıklayın)',
            onPressed: () =>
                setState(() => UserChat.setMuted(!UserChat.muted)),
            icon: Icon(
                UserChat.muted
                    ? Icons.notifications_off_outlined
                    : Icons.notifications_active_outlined,
                size: 20)),
        _fontMenu(),
        const Spacer(),
        Flexible(
          flex: 6,
          child: Text('Enter: gönder · Shift+Enter: yeni satır',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11, color: Theme.of(context).hintColor)),
        ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    return AlertDialog(
      title: Row(children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
              color: widget.user.online ? Colors.green : Colors.grey,
              shape: BoxShape.circle),
        ).marginOnly(right: 8),
        Expanded(
            child: Text(widget.user.displayNameOrName,
                overflow: TextOverflow.ellipsis)),
        IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close, size: 18)),
      ]),
      content: SizedBox(
        width: 540,
        height: (screen.height - 200).clamp(280.0, 560.0).toDouble(),
        child: DropTarget(
          onDragDone: (detail) {
            setState(() => _dragging = false);
            _sendPaths(detail.files.map((f) => f.path).toList());
          },
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          child: Container(
            decoration: BoxDecoration(
                border: Border.all(
                    color: _dragging ? MyTheme.accent : Colors.transparent,
                    width: 2),
                borderRadius: BorderRadius.circular(8)),
            child: Column(children: [
              Expanded(
                child: _msgs.isEmpty
                    ? Center(
                        child: Text(
                            'Henüz mesaj yok\nDosyayı buraya sürükleyerek de gönderebilirsiniz',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: Theme.of(context).hintColor)))
                    : ListView.builder(
                        controller: _scroll,
                        itemCount: _msgs.length,
                        itemBuilder: (_, i) => _bubble(_msgs[i])),
              ),
              if (_peerTyping)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 2, left: 4),
                    child: Text('${widget.user.displayNameOrName} yazıyor…',
                        style: TextStyle(
                            fontSize: 12,
                            fontStyle: FontStyle.italic,
                            color: Theme.of(context).hintColor)),
                  ),
                ),
              if (_status.isNotEmpty) ...[
                const LinearProgressIndicator(),
                Text(_status,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12)),
              ],
              const SizedBox(height: 8),
              if (_showEmoji) _emojiPanel(),
              _voicePath.isNotEmpty ? _voiceBar() : _inputBar(),
            ]),
          ),
        ),
      ),
    );
  }
}
