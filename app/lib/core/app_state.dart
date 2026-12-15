// Application state: the open project, presets, hardware info, background jobs,
// and undo/redo.
//
// The project is kept as the raw JSON map the engine returns. That way fields a
// newer app version or a plugin added are carried through untouched when we
// save, which is what makes projects portable between devices and versions.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:windows_taskbar/windows_taskbar.dart';

import 'ai_service.dart';
import 'engine.dart';
import 'updater.dart';

typedef Json = Map<String, dynamic>;

Json _clone(Json j) => jsonDecode(jsonEncode(j)) as Json;

class AppSettings {
  AppSettings({this.ffmpegPath, this.ffprobePath, this.recent = const [], this.autoUpdate = true});
  String? ffmpegPath;
  String? ffprobePath;
  List<String> recent;
  bool autoUpdate;

  Json toJson() => {'ffmpeg': ffmpegPath, 'ffprobe': ffprobePath, 'recent': recent, 'auto_update': autoUpdate};
  static AppSettings fromJson(Json j) => AppSettings(
        ffmpegPath: j['ffmpeg'] as String?,
        ffprobePath: j['ffprobe'] as String?,
        recent: ((j['recent'] as List?) ?? const []).cast<String>(),
        autoUpdate: j['auto_update'] as bool? ?? true,
      );
}

/// Live state of a long-running engine job, for progress meters.
class JobProgress {
  JobProgress({required this.title, this.jobId});
  final String title;
  int? jobId;
  double fraction = 0;
  String stage = 'Starting';
  String detail = '';
  Duration elapsed = Duration.zero;
  Duration? eta;
}

class AppState extends ChangeNotifier {
  AppState({Engine? engine, AiService? ai})
      : engine = engine ?? Engine.instance,
        ai = ai ?? AiService();

  final Engine engine;
  final AiService ai;

  bool ready = false;
  bool engineOk = false;
  String? engineError;
  Json? engineInfo;
  Json? hw;
  List<Json> presets = [];
  AppSettings settings = AppSettings();
  late Directory _supportDir;
  Future<void> _settingsWrite = Future.value();

  Json? project;
  String? projectPath;
  bool dirty = false;
  String? selectedClipId;
  String? selectedBlurId;

  // Background job.
  JobProgress? job;
  bool get busy => job != null;
  String? lastError;

  /// One-line notices (update installed, export finished...) shown as toasts.
  final notices = StreamController<String>.broadcast();

  // Updates.
  UpdateService? updater;
  int appBuild = 0;
  String appVersion = '';
  bool checkingUpdates = false;
  DownloadProgress? download;
  AppUpdateInfo? appUpdate;
  String? engineStaged;
  DateTime? lastUpdateCheck;

  final List<Json> _undo = [];
  final List<Json> _redo = [];

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  List<Json> get media => ((project?['media'] as List?) ?? const []).cast<Json>();
  List<Json> get timeline => ((project?['timeline'] as List?) ?? const []).cast<Json>();
  List<Json> get blurRegions => ((project?['blur_regions'] as List?) ?? const []).cast<Json>();
  Json get exportSettings => (project?['export'] as Json?) ?? {};

  List<Json> get moments {
    final analyses = (project?['analyses'] as Json?) ?? {};
    final out = <Json>[];
    analyses.forEach((mediaId, a) {
      for (final m in ((a as Json)['moments'] as List? ?? const [])) {
        out.add({...(m as Json), 'media_id': mediaId});
      }
    });
    out.sort((a, b) => (b['score'] as num).compareTo(a['score'] as num));
    return out;
  }

  double get timelineDuration => timeline.fold(0.0, (s, c) {
        final len = ((c['out_s'] as num) - (c['in_s'] as num)).toDouble();
        // Same floor as the engine, so a 0 speed can't produce Infinity.
        final speed = ((c['speed'] as num?)?.toDouble() ?? 1.0).clamp(0.01, double.infinity);
        return s + (len < 0 ? 0.0 : len) / speed;
      });

  Future<void> init() async {
    _supportDir = await getApplicationSupportDirectory();
    final settingsFile = File(p.join(_supportDir.path, 'settings.json'));
    if (await settingsFile.exists()) {
      try {
        settings = AppSettings.fromJson(jsonDecode(await settingsFile.readAsString()) as Json);
      } catch (_) {}
    }
    try {
      final info = await PackageInfo.fromPlatform();
      appBuild = int.tryParse(info.buildNumber) ?? 0;
      appVersion = info.version;
    } catch (_) {}
    // Load a hot-updated engine if one was downloaded; fall back to the
    // bundled engine if it does not start.
    engine.libraryPath = await UpdateService.prepareEngine(_supportDir.path);
    engineOk = await engine.available;
    if (!engineOk && engine.libraryPath != null) {
      await UpdateService.discardCurrentEngine(_supportDir.path);
      engine.libraryPath = null;
      engine.resetAvailability();
      engineOk = await engine.available;
    }
    engineError = engine.loadError;
    if (engineOk) {
      await engine.call('init', {
        'presets_dir': p.join(_supportDir.path, 'presets'),
        if (settings.ffmpegPath != null) 'ffmpeg': settings.ffmpegPath,
        if (settings.ffprobePath != null) 'ffprobe': settings.ffprobePath,
        ...await _bundledFfmpeg(),
      });
      engineInfo = await engine.call('engine_info') as Json;
      await refreshPresets();
      // Hardware probing runs FFmpeg test encodes; don't block startup on it.
      refreshHardware();
      updater = UpdateService(engine: engine, supportDir: _supportDir.path, appBuild: appBuild);
      updater!.progress.listen((d) {
        download = d;
        notifyListeners();
      });
      if (settings.autoUpdate) {
        // Give startup a moment, then update quietly in the background.
        Future<void>.delayed(const Duration(seconds: 3), checkForUpdates);
      }
    }
    ready = true;
    notifyListeners();
  }

  /// Check the update feeds and apply what can be applied right away.
  Future<void> checkForUpdates({bool userInitiated = false}) async {
    if (updater == null || checkingUpdates) return;
    checkingUpdates = true;
    notifyListeners();
    try {
      final r = await updater!.checkAndApply(currentEngineVersion: engineInfo?['engine_version'] as String?);
      lastUpdateCheck = DateTime.now();
      if (r.presetsUpdated.isNotEmpty) {
        await refreshPresets();
        notices.add('Updated ${r.presetsUpdated.join(', ')}');
      }
      if (r.engineStaged != null) {
        engineStaged = r.engineStaged;
        notices.add('Engine ${r.engineStaged} downloaded. It will be used next time you open the app.');
      }
      appUpdate = r.app;
      if (userInitiated && !r.anything) {
        notices.add(r.warnings.isEmpty ? 'You are up to date.' : r.warnings.first);
      }
    } catch (e) {
      if (userInitiated) notices.add('Update check failed: $e');
    } finally {
      checkingUpdates = false;
      notifyListeners();
    }
  }

  /// Prefer an FFmpeg shipped next to the app executable.
  Future<Json> _bundledFfmpeg() async {
    if (settings.ffmpegPath != null) return {};
    final File ff, fp;
    if (Platform.isAndroid) {
      // Shipped inside the APK as native libraries (see build_ffmpeg_android.sh).
      final dir = await const MethodChannel('gmm/platform').invokeMethod<String>('nativeLibraryDir');
      if (dir == null) return {};
      ff = File(p.join(dir, 'libffmpeg.so'));
      fp = File(p.join(dir, 'libffprobe.so'));
    } else {
      final dir = p.dirname(Platform.resolvedExecutable);
      final exe = Platform.isWindows ? '.exe' : '';
      ff = File(p.join(dir, 'ffmpeg$exe'));
      fp = File(p.join(dir, 'ffprobe$exe'));
    }
    return {
      if (await ff.exists()) 'ffmpeg': ff.path,
      if (await fp.exists()) 'ffprobe': fp.path,
    };
  }

  /// Persist settings. With [reconfigure], also hand new FFmpeg paths to the
  /// engine and re-run the hardware probe.
  Future<void> saveSettings({bool reconfigure = false}) async {
    // Write to a temp file and rename over the old one, so a crash or power
    // loss mid-write can't leave an empty settings file (and lose the recent
    // projects list).
    // Writes are chained so two quick saves can't race on the temp file.
    final text = jsonEncode(settings.toJson());
    final f = File(p.join(_supportDir.path, 'settings.json'));
    _settingsWrite = _settingsWrite.then((_) async {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(f.path);
    }).catchError((Object e) {
      lastError = 'Could not save settings: $e';
    });
    await _settingsWrite;
    if (reconfigure && engineOk) {
      await engine.call('init', {'ffmpeg': settings.ffmpegPath, 'ffprobe': settings.ffprobePath});
      await refreshHardware(refresh: true);
    }
  }

  Future<void> refreshPresets() async {
    presets = ((await engine.call('presets_list')) as List).cast<Json>();
    notifyListeners();
  }

  Future<void> refreshHardware({bool refresh = false}) async {
    try {
      hw = await engine.call('hw_probe', {'refresh': refresh}) as Json;
    } catch (e) {
      lastError = 'Hardware probe failed: $e';
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------- projects

  Future<void> newProject({required String path, required String presetId, List<String> mediaPaths = const []}) async {
    final name = p.basenameWithoutExtension(path);
    var proj = await engine.call('project_new', {'name': name, 'preset_id': presetId}) as Json;
    if (mediaPaths.isNotEmpty) {
      proj = await engine.call('project_add_media',
          {'project': proj, 'project_path': path, 'media_paths': mediaPaths}) as Json;
    }
    project = proj;
    projectPath = path;
    _undo.clear();
    _redo.clear();
    await save();
  }

  Future<void> openProject(String path) async {
    project = await engine.call('project_load', {'path': path}) as Json;
    projectPath = path;
    // Selections from the previous project must not carry over to clips or
    // blurs that merely share an id in this one.
    selectedClipId = null;
    selectedBlurId = null;
    _ensureSelection(project!);
    dirty = false;
    _undo.clear();
    _redo.clear();
    _remember(path);
    notifyListeners();
  }

  void closeProject() {
    project = null;
    projectPath = null;
    selectedClipId = null;
    selectedBlurId = null;
    notifyListeners();
  }

  Future<void> save() async {
    if (project == null || projectPath == null) return;
    project = await engine.call('project_save', {'path': projectPath, 'project': project}) as Json;
    dirty = false;
    _remember(projectPath!);
    notifyListeners();
  }

  void _remember(String path) {
    settings.recent = [path, ...settings.recent.where((r) => r != path)].take(12).toList();
    saveSettings();
  }

  Future<List<String>> missingMedia() async {
    if (project == null) return [];
    return ((await engine.call('project_missing_media',
            {'project': project, 'project_path': projectPath})) as List)
        .cast<String>();
  }

  Future<int> relink(String searchDir) async {
    final r = await engine.call('project_relink',
        {'project': project, 'project_path': projectPath, 'search_dir': searchDir}) as Json;
    _commit(r['project'] as Json);
    return (r['relinked'] as List).length;
  }

  String? resolveMediaPath(String mediaId) {
    final m = media.where((m) => m['id'] == mediaId).firstOrNull;
    if (m == null || projectPath == null) return null;
    final rel = m['path'] as String;
    // Mirrors the engine's from_portable: POSIX, UNC (\\server\share) and drive paths.
    final isAbs = rel.startsWith('/') || rel.startsWith(r'\') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(rel);
    final candidate = isAbs ? rel : p.joinAll([p.dirname(projectPath!), ...rel.split('/')]);
    if (File(candidate).existsSync()) return candidate;
    final orig = m['original_path'] as String?;
    if (orig != null && File(orig).existsSync()) return orig;
    return null;
  }

  // ------------------------------------------------------------------ edits

  void _commit(Json next) {
    _ensureSelection(next);
    if (project != null) {
      _undo.add(_clone(project!));
      if (_undo.length > 200) _undo.removeAt(0);
    }
    _redo.clear();
    project = next;
    dirty = true;
    notifyListeners();
  }

  /// Keep a clip selected so the preview always has something to show, and
  /// drop a blur selection whose region no longer exists.
  void _ensureSelection(Json proj) {
    final clips = ((proj['timeline'] as List?) ?? const []).cast<Json>();
    if (clips.isEmpty) {
      selectedClipId = null;
    } else if (!clips.any((c) => c['id'] == selectedClipId)) {
      selectedClipId = clips.first['id'] as String;
    }
    final blurs = ((proj['blur_regions'] as List?) ?? const []).cast<Json>();
    if (selectedBlurId != null && !blurs.any((b) => b['id'] == selectedBlurId)) {
      selectedBlurId = null;
    }
  }

  /// Apply a local mutation with undo support.
  void edit(void Function(Json project) mutate) {
    if (project == null) return;
    final next = _clone(project!);
    mutate(next);
    _commit(next);
  }

  void undo() {
    if (_undo.isEmpty || project == null) return;
    _redo.add(project!);
    project = _undo.removeLast();
    // The restored project may not contain the selected clip or blur.
    _ensureSelection(project!);
    dirty = true;
    notifyListeners();
  }

  void redo() {
    if (_redo.isEmpty || project == null) return;
    _undo.add(project!);
    project = _redo.removeLast();
    // The restored project may not contain the selected clip or blur.
    _ensureSelection(project!);
    dirty = true;
    notifyListeners();
  }

  /// Apply engine edit commands (the same ones the AI produces).
  Future<List<String>> applyCommands(List<Json> commands) async {
    final r = await engine.call('edit_apply', {'project': project, 'commands': commands}) as Json;
    _commit(r['project'] as Json);
    return ((r['report'] as Json)['messages'] as List).cast<String>();
  }

  Future<void> addMedia(List<String> paths) async {
    final r = await engine.call('project_add_media',
        {'project': project, 'project_path': projectPath, 'media_paths': paths}) as Json;
    _commit(r);
  }

  void selectClip(String? id) {
    selectedClipId = id;
    notifyListeners();
  }

  void selectBlur(String? id) {
    selectedBlurId = id;
    notifyListeners();
  }

  void reorderClip(int from, int to) => edit((pj) {
        final list = (pj['timeline'] as List);
        // Ids are renumbered by position, so remember which clip was selected
        // and point the selection at its new id afterwards.
        final selected = list.cast<Json>().where((c) => c['id'] == selectedClipId).firstOrNull;
        final c = list.removeAt(from);
        list.insert(to > from ? to - 1 : to, c);
        for (var i = 0; i < list.length; i++) {
          (list[i] as Json)['id'] = 'c${i + 1}';
        }
        if (selected != null) selectedClipId = selected['id'] as String;
      });

  /// Shortest clip a trim can leave, in seconds of source footage.
  static const minClipLength = 0.1;

  void updateClip(String id, Json changes) {
    // A typed "NaN" or "Infinity" parses as a double; never store it.
    final safe = Json.of(changes)..removeWhere((_, v) => v is double && !v.isFinite);
    if (safe.isEmpty) return;
    edit((pj) {
      for (final c in (pj['timeline'] as List).cast<Json>()) {
        if (c['id'] != id) continue;
        c.addAll(safe);
        if (safe.containsKey('in_s') || safe.containsKey('out_s')) {
          _clampTrim(pj, c, startEdited: safe.containsKey('in_s'));
        }
      }
    });
  }

  /// Keeps a clip's trim inside its footage with start before end. A start
  /// typed past the end (or an end typed before the start) would otherwise
  /// leave a negative-length clip that breaks the preview and the export.
  void _clampTrim(Json pj, Json clip, {required bool startEdited}) {
    final media = ((pj['media'] as List?) ?? const []).cast<Json>();
    final info = media.where((m) => m['id'] == clip['media_id']).firstOrNull?['info'] as Json?;
    final duration = (info?['duration_s'] as num?)?.toDouble();
    var inS = math.max(0.0, (clip['in_s'] as num).toDouble());
    var outS = (clip['out_s'] as num).toDouble();
    if (duration != null && duration > minClipLength) {
      outS = math.min(outS, duration);
      inS = math.min(inS, duration - minClipLength);
    }
    if (outS - inS < minClipLength) {
      if (startEdited) inS = math.max(0.0, outS - minClipLength);
      if (outS - inS < minClipLength) outS = inS + minClipLength;
    }
    clip['in_s'] = inS;
    clip['out_s'] = outS;
  }

  void removeClip(String id) => edit((pj) {
        final list = (pj['timeline'] as List);
        final at = list.indexWhere((c) => (c as Json)['id'] == id);
        if (at < 0) return;
        final wasSelected = selectedClipId == id;
        list.removeAt(at);
        for (var i = 0; i < list.length; i++) {
          (list[i] as Json)['id'] = 'c${i + 1}';
        }
        // Select the clip that slid into the removed one's place (or the new
        // last clip) so deleting several clips in a row doesn't jump the
        // preview back to the start of the montage.
        if (list.isEmpty) {
          selectedClipId = null;
        } else if (wasSelected || selectedClipId == null) {
          selectedClipId = (list[at.clamp(0, list.length - 1)] as Json)['id'] as String;
        } else {
          final sel = int.tryParse(selectedClipId!.replaceFirst('c', '')) ?? 0;
          // Ids were renumbered by position; clips after the removed one moved up.
          if (sel > at + 1) selectedClipId = 'c${sel - 1}';
        }
      });

  void addMomentAsClip(Json moment, {double pre = 4, double post = 2.5}) => edit((pj) {
        final list = (pj['timeline'] as List);
        var n = list.length + 1;
        while (list.any((c) => (c as Json)['id'] == 'c$n')) {
          n++;
        }
        // Don't run the clip past the end of the footage (a moment near the
        // end would otherwise export a short black/frozen tail).
        final media = ((pj['media'] as List?) ?? const []).cast<Json>();
        final info = media.where((m) => m['id'] == moment['media_id']).firstOrNull?['info'] as Json?;
        final duration = (info?['duration_s'] as num?)?.toDouble();
        var out = (moment['end_s'] as num).toDouble() + post;
        if (duration != null && duration > 0 && out > duration) out = duration;
        list.add({
          'id': 'c$n',
          'media_id': moment['media_id'],
          'in_s': ((moment['start_s'] as num) - pre).clamp(0, double.infinity),
          'out_s': out,
          'speed': 1.0,
          'title': moment['title'],
          'score': moment['score'],
          'moment_ids': [moment['id']],
          'locked': false,
        });
      });

  String addBlur({required String mediaId, required double start, required double end, required Json rect, String label = 'Blur'}) {
    var id = '';
    edit((pj) {
      final list = (pj['blur_regions'] as List);
      var n = list.length + 1;
      while (list.any((b) => (b as Json)['id'] == 'b$n')) {
        n++;
      }
      id = 'b$n';
      list.add({
        'id': id,
        'label': label,
        'media_id': mediaId,
        'start_s': start,
        'end_s': end,
        'keyframes': [
          {'t': start, 'rect': rect}
        ],
        'style': 'gaussian',
        'strength': 40,
        'enabled': true,
      });
    });
    selectedBlurId = id;
    return id;
  }

  void updateBlur(String id, Json changes) => edit((pj) {
        for (final b in (pj['blur_regions'] as List).cast<Json>()) {
          if (b['id'] == id) b.addAll(changes);
        }
      });

  /// Move/resize a static blur rectangle (updates the first keyframe).
  void setBlurRect(String id, Json rect) => edit((pj) {
        for (final b in (pj['blur_regions'] as List).cast<Json>()) {
          if (b['id'] == id) {
            final kfs = (b['keyframes'] as List).cast<Json>();
            if (kfs.isEmpty) {
              kfs.add({'t': b['start_s'], 'rect': rect});
            } else {
              kfs.first['rect'] = rect;
            }
          }
        }
      });

  void removeBlur(String id) => edit((pj) {
        (pj['blur_regions'] as List).removeWhere((b) => (b as Json)['id'] == id);
        selectedBlurId = null;
      });

  void updateExport(Json changes) => edit((pj) {
        pj['export'] = {...((pj['export'] as Json?) ?? {}), ...changes};
      });

  // ------------------------------------------------------------------- jobs

  Future<bool> _job(String title, String method, Json params, void Function(dynamic result) onDone) async {
    final j = JobProgress(title: title);
    job = j;
    lastError = null;
    _taskbar(0);
    notifyListeners();
    var ok = false;
    try {
      await for (final u in engine.runJob(method, params)) {
        j
          ..jobId = u.jobId
          ..fraction = u.progress
          ..stage = u.stage.isEmpty ? j.stage : u.stage
          ..detail = u.detail
          ..elapsed = u.elapsed
          ..eta = u.eta;
        _taskbar(u.progress);
        if (u.done) {
          if (u.error != null) throw EngineException(u.error!);
          onDone(u.result);
          ok = true;
        }
        notifyListeners();
      }
    } catch (e) {
      lastError = e.toString() == 'cancelled' ? null : e.toString();
    } finally {
      job = null;
      _taskbar(null);
      notifyListeners();
    }
    return ok;
  }

  void clearError() {
    lastError = null;
    notifyListeners();
  }

  Future<void> cancelJob() async {
    final id = job?.jobId;
    if (id != null) await engine.cancelJob(id);
  }

  /// Mirror job progress on the Windows taskbar button.
  void _taskbar(double? fraction) {
    if (!Platform.isWindows) return;
    try {
      if (fraction == null) {
        WindowsTaskbar.setProgressMode(TaskbarProgressMode.noProgress);
      } else {
        WindowsTaskbar.setProgressMode(TaskbarProgressMode.normal);
        WindowsTaskbar.setProgress((fraction * 1000).round(), 1000);
      }
    } catch (_) {}
  }

  Future<void> analyze({String? mediaId}) => _job('Detecting highlights', 'job_analyze', {
        'project': project,
        'project_path': projectPath,
        'media_id': ?mediaId,
      }, (r) => _commit(r as Json));

  Future<String?> export(String output) async {
    String? out;
    await _job('Exporting montage', 'job_export', {'project': project, 'project_path': projectPath, 'output': output},
        (r) => out = (r as Json)['output'] as String?);
    if (out != null) notices.add('Montage exported to $out');
    return out;
  }

  // --------------------------------------------------------------------- AI

  /// Ask the AI to edit the project. Returns the assistant's reply.
  Future<String> askAi(String prompt) async {
    final ctx = await engine.call('ai_prompt', {'project': project}) as Json;
    final user = 'Project state:\n${jsonEncode(ctx['context'])}\n\nRequest: $prompt';
    final text = await ai.complete(system: ctx['system'] as String, user: user);
    final parsed = await engine.call('ai_parse', {'text': text}) as Json;
    final commands = ((parsed['commands'] as List?) ?? const []).cast<Json>();
    if (commands.isNotEmpty) await applyCommands(commands);
    final reply = parsed['reply'] as String? ?? '';
    return reply.isEmpty ? 'Applied ${commands.length} change(s).' : reply;
  }
}
