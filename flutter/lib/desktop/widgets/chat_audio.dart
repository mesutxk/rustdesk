import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

// Sohbetin sesli mesajları için kayıt ve çalma (16 kHz, tek kanal WAV).
// Ek eklenti gerektirmez: Windows'ta winmm (MCI), Linux'ta arecord / aplay.

typedef _MciNative = Uint32 Function(
    Pointer<Utf16> command, Pointer<Utf16> result, Uint32 length, IntPtr hwnd);
typedef _MciDart = int Function(
    Pointer<Utf16> command, Pointer<Utf16> result, int length, int hwnd);

class ChatAudio {
  static _MciDart? _send;
  static Process? _recorder;
  static Process? _player;
  static String _recordPath = '';

  static String _mci(String command) {
    _send ??= DynamicLibrary.open('winmm.dll')
        .lookupFunction<_MciNative, _MciDart>('mciSendStringW');
    final cmd = command.toNativeUtf16();
    final out = calloc<Uint16>(256);
    try {
      final code = _send!(cmd, out.cast<Utf16>(), 256, 0);
      if (code != 0) throw Exception('ses aygıtı hatası ($code)');
      return out.cast<Utf16>().toDartString();
    } finally {
      calloc.free(cmd);
      calloc.free(out);
    }
  }

  static void _mciQuietly(String command) {
    try {
      _mci(command);
    } catch (_) {}
  }

  static Future<void> startRecording(String path) async {
    _recordPath = path;
    if (Platform.isWindows) {
      _mciQuietly('close bzrec');
      _mci('open new type waveaudio alias bzrec');
      try {
        _mci('set bzrec time format ms bitspersample 16 channels 1 '
            'samplespersec 16000 bytespersec 32000 alignment 2');
        _mci('record bzrec');
      } catch (_) {
        _mciQuietly('close bzrec');
        rethrow;
      }
    } else {
      _recorder = await Process.start('arecord',
          ['-q', '-f', 'S16_LE', '-r', '16000', '-c', '1', '-t', 'wav', path]);
    }
  }

  /// Kaydı bitirip dosyayı yazar.
  static Future<void> stopRecording() async {
    if (Platform.isWindows) {
      try {
        _mci('stop bzrec');
        _mci('save bzrec "$_recordPath"');
      } finally {
        _mciQuietly('close bzrec');
      }
    } else {
      final process = _recorder;
      _recorder = null;
      process?.kill(ProcessSignal.sigint);
      await process?.exitCode.timeout(const Duration(seconds: 3),
          onTimeout: () => -1);
    }
  }

  static void cancelRecording() {
    if (Platform.isWindows) {
      _mciQuietly('close bzrec');
    } else {
      _recorder?.kill();
      _recorder = null;
    }
  }

  static Future<void> play(String path) async {
    stopPlaying();
    if (Platform.isWindows) {
      _mci('open "$path" type waveaudio alias bzplay');
      try {
        _mci('play bzplay');
      } catch (_) {
        _mciQuietly('close bzplay');
        rethrow;
      }
    } else {
      final process = await Process.start('aplay', ['-q', path]);
      _player = process;
      process.exitCode.then((_) {
        if (identical(_player, process)) _player = null;
      });
    }
  }

  static bool isPlaying() {
    if (Platform.isWindows) {
      try {
        return _mci('status bzplay mode') == 'playing';
      } catch (_) {
        return false;
      }
    }
    return _player != null;
  }

  // Sağ altta sistem bildirimi ve bildirim sesi. Windows'ta PowerShell'e ya da
  // eklentiye bağlı değil: Shell_NotifyIcon balonu + PlaySound (winmm).
  static const _nimAdd = 0, _nimModify = 1, _nimDelete = 2;
  static const _sizeofNid = 976;
  static Pointer<Uint8>? _nid;
  static int _nidWindow = 0;
  static bool _nidAdded = false;
  static Timer? _nidTimer;
  static void Function()? _onClick;
  static Timer? _clickPoll;
  static Pointer<Uint8>? _msg;

  // Balona tıklanınca simge, pencerenin kuyruğuna 0x8001 iletisi bırakır
  // (lParam'ın düşük kelimesi 0x405 = NIN_BALLOONUSERCLICK). Pencere bu
  // iş parçacığında oluştuğu için kuyruğu burada yoklarız.
  static void _pollClicks() {
    final window = _nidWindow;
    if (window == 0) return;
    final peek = DynamicLibrary.open('user32.dll').lookupFunction<
        Int32 Function(Pointer<Uint8>, IntPtr, Uint32, Uint32, Uint32),
        int Function(Pointer<Uint8>, int, int, int, int)>('PeekMessageW');
    final msg = _msg ??= calloc<Uint8>(64);
    while (peek(msg, window, 0x8001, 0x8001, 1) != 0) {
      final lParam = ByteData.view(msg.asTypedList(64).buffer,
              msg.asTypedList(64).offsetInBytes, 64)
          .getInt64(24, Endian.little);
      if ((lParam & 0xFFFF) == 0x405) {
        final click = _onClick;
        _onClick = null;
        click?.call();
      }
    }
  }

  static void _windowsNotify(String title, String body, bool sound) {
    final user32 = DynamicLibrary.open('user32.dll');
    final shell32 = DynamicLibrary.open('shell32.dll');
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final winmm = DynamicLibrary.open('winmm.dll');

    final shellNotify = shell32.lookupFunction<
        Int32 Function(Uint32, Pointer<Uint8>),
        int Function(int, Pointer<Uint8>)>('Shell_NotifyIconW');

    if (_nid == null) {
      final createWindow = user32.lookupFunction<
          IntPtr Function(Int32, Pointer<Utf16>, Pointer<Utf16>, Int32, Int32,
              Int32, Int32, Int32, IntPtr, IntPtr, IntPtr, IntPtr),
          int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, int, int, int,
              int, int, int, int, int)>('CreateWindowExW');
      final loadIcon = user32.lookupFunction<IntPtr Function(IntPtr, IntPtr),
          int Function(int, int)>('LoadIconW');
      final getModule = kernel32.lookupFunction<
          IntPtr Function(Pointer<Utf16>),
          int Function(Pointer<Utf16>)>('GetModuleHandleW');

      // Mesaj penceresi: yalnızca bildirim simgesine sahiplik eder, görünmez.
      final cls = 'STATIC'.toNativeUtf16();
      final empty = ''.toNativeUtf16();
      _nidWindow = createWindow(0, cls, empty, 0, 0, 0, 0, 0, -3, 0, 0, 0);
      calloc.free(cls);
      calloc.free(empty);
      if (_nidWindow == 0) return;
      var icon = loadIcon(getModule(nullptr), 101);
      if (icon == 0) icon = loadIcon(0, 32512);
      _nid = calloc<Uint8>(_sizeofNid);
      final d = _nidData();
      d.setUint32(0, _sizeofNid, Endian.little);
      d.setInt64(8, _nidWindow, Endian.little);
      d.setUint32(16, 1, Endian.little);
      d.setInt64(32, icon, Endian.little);
    }

    final d = _nidData();
    // NIF_MESSAGE | NIF_ICON | NIF_INFO
    d.setUint32(20, 0x1 | 0x2 | 0x10, Endian.little);
    d.setUint32(24, 0x8001, Endian.little);
    _writeWide(d, 304, body, 256);
    _writeWide(d, 820, title, 64);
    // NIIF_INFO | NIIF_NOSOUND (sesi aşağıda biz çalıyoruz)
    d.setUint32(948, 0x1 | 0x10, Endian.little);
    shellNotify(_nidAdded ? _nimModify : _nimAdd, _nid!);
    if (!_nidAdded) {
      _nidAdded = true;
      shellNotify(_nimModify, _nid!);
    }

    if (sound) {
      final playSound = winmm.lookupFunction<
          Int32 Function(Pointer<Utf16>, IntPtr, Uint32),
          int Function(Pointer<Utf16>, int, int)>('PlaySoundW');
      final alias = 'SystemNotification'.toNativeUtf16();
      playSound(alias, 0, 0x10000 | 0x1); // SND_ALIAS | SND_ASYNC
      calloc.free(alias);
    }

    _clickPoll ??=
        Timer.periodic(const Duration(milliseconds: 200), (_) => _pollClicks());
    _nidTimer?.cancel();
    _nidTimer = Timer(const Duration(seconds: 25), () {
      if (_nidAdded && _nid != null) {
        shellNotify(_nimDelete, _nid!);
        _nidAdded = false;
      }
      _clickPoll?.cancel();
      _clickPoll = null;
    });
  }

  static ByteData _nidData() {
    final list = _nid!.asTypedList(_sizeofNid);
    return ByteData.view(list.buffer, list.offsetInBytes, _sizeofNid);
  }

  static void _writeWide(ByteData d, int offset, String text, int maxChars) {
    for (var i = 0; i < maxChars; i++) {
      final unit = i < text.length && i < maxChars - 1 ? text.codeUnitAt(i) : 0;
      d.setUint16(offset + i * 2, unit, Endian.little);
    }
  }

  /// [onClick]: bildirime tıklanınca çalışır (yalnızca Windows balonunda).
  static Future<void> notify(String title, String body,
      {bool sound = true, void Function()? onClick}) async {
    try {
      if (Platform.isWindows) {
        _onClick = onClick;
        _windowsNotify(title, body, sound);
      } else if (Platform.isLinux) {
        await Process.start('notify-send', ['-a', 'Bizmed Destek', title, body],
            mode: ProcessStartMode.detached);
      }
    } catch (_) {}
  }

  static void stopPlaying() {
    if (Platform.isWindows) {
      _mciQuietly('close bzplay');
    } else {
      _player?.kill();
      _player = null;
    }
  }
}
