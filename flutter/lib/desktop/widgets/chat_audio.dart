import 'dart:ffi';
import 'dart:io';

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

  static void stopPlaying() {
    if (Platform.isWindows) {
      _mciQuietly('close bzplay');
    } else {
      _player?.kill();
      _player = null;
    }
  }
}
