// Bridge to the Rust engine (core/crates/montage-ffi).
//
// The engine exposes one C function, `gmm_call(json) -> json`. Every call runs
// on a background isolate so the UI never blocks, and long work (analysis,
// export) runs as engine jobs that we poll for progress.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _CallNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

class EngineException implements Exception {
  EngineException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Engine library file name on this platform.
String get engineLibraryName {
  if (Platform.isWindows) return 'montage_ffi.dll';
  if (Platform.isMacOS || Platform.isIOS) return 'libmontage_ffi.dylib';
  return 'libmontage_ffi.so';
}

/// Open the engine: a hot-updated copy at [overridePath] if given, else the
/// one bundled with the app.
DynamicLibrary _open(String? overridePath) {
  if (overridePath != null) return DynamicLibrary.open(overridePath);
  if (Platform.isWindows) return DynamicLibrary.open('montage_ffi.dll');
  if (Platform.isAndroid || Platform.isLinux) {
    return DynamicLibrary.open('libmontage_ffi.so');
  }
  if (Platform.isMacOS || Platform.isIOS) {
    return DynamicLibrary.open('libmontage_ffi.dylib');
  }
  throw UnsupportedError('Unsupported platform');
}

/// Synchronous call; only used inside background isolates.
String _callSync(String? libPath, String request) {
  final lib = _open(libPath);
  final call = lib.lookupFunction<_CallNative, _CallNative>('gmm_call');
  final free = lib.lookupFunction<_FreeNative, _FreeDart>('gmm_free_string');
  final req = request.toNativeUtf8();
  try {
    final res = call(req);
    try {
      return res.toDartString();
    } finally {
      free(res);
    }
  } finally {
    calloc.free(req);
  }
}

/// Progress of a background engine job.
class JobUpdate {
  JobUpdate(
    this.jobId,
    this.progress,
    this.message, {
    this.stage = '',
    this.detail = '',
    this.elapsed = Duration.zero,
    this.eta,
    this.result,
    this.error,
    this.done = false,
  });
  final int jobId;
  final double progress;
  final String message;

  /// "Analyzing video (1/2)", "Rendering"...
  final String stage;

  /// Extra live info such as "12.4x realtime".
  final String detail;
  final Duration elapsed;
  final Duration? eta;
  final dynamic result;
  final String? error;
  final bool done;
}

class Engine {
  Engine._();
  static final Engine instance = Engine._();

  bool? _available;
  String? loadError;

  /// Path of a hot-updated engine library, or null for the bundled one.
  /// Must be set before the first call.
  String? libraryPath;

  /// Whether the native library could be loaded.
  Future<bool> get available async {
    if (_available != null) return _available!;
    try {
      await call('engine_info');
      _available = true;
    } catch (e) {
      loadError = e.toString();
      _available = false;
    }
    return _available!;
  }

  /// Forget the cached availability check (after switching libraries).
  void resetAvailability() {
    _available = null;
    loadError = null;
  }

  Future<dynamic> call(String method, [Map<String, dynamic> params = const {}]) async {
    final request = jsonEncode({'method': method, 'params': params});
    final path = libraryPath;
    final reply = await Isolate.run(() => _callSync(path, request));
    final decoded = jsonDecode(reply) as Map<String, dynamic>;
    if (decoded['ok'] != true) {
      throw EngineException(decoded['error']?.toString() ?? 'Unknown engine error');
    }
    return decoded['result'];
  }

  /// Start a job (`job_analyze`, `job_export`) and stream its progress.
  Stream<JobUpdate> runJob(String method, Map<String, dynamic> params,
      {Duration interval = const Duration(milliseconds: 250)}) async* {
    final started = await call(method, params) as Map<String, dynamic>;
    final id = (started['job'] as num).toInt();
    while (true) {
      final s = await call('job_status', {'job': id}) as Map<String, dynamic>;
      final eta = (s['eta_s'] as num?)?.toDouble();
      final update = JobUpdate(
        id,
        (s['progress'] as num?)?.toDouble() ?? 0,
        s['message']?.toString() ?? '',
        stage: s['stage']?.toString() ?? '',
        detail: s['detail']?.toString() ?? '',
        elapsed: Duration(milliseconds: (((s['elapsed_s'] as num?) ?? 0) * 1000).round()),
        eta: eta == null ? null : Duration(milliseconds: (eta * 1000).round()),
        result: s['result'],
        error: s['error']?.toString(),
        done: s['done'] == true,
      );
      yield update;
      if (update.done) return;
      await Future<void>.delayed(interval);
    }
  }

  Future<void> cancelJob(int id) => call('job_cancel', {'job': id});
}
