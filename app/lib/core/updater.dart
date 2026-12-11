// Over-the-air updates in three tiers, smallest first:
//
// 1. Presets (data): downloaded and installed instantly, no restart. Published
//    from main by .github/workflows/presets.yml whenever a preset changes.
// 2. Engine (native library): on desktop, downloaded in the background and
//    swapped in on the next launch, no reinstall, when its ABI matches this
//    app. Only accepted from a manifest signed with the release key.
// 3. App: only offered as a full download when the UI changed or the engine
//    ABI moved past what this build supports.
//
// Feeds are the manifest.json files written by scripts/make_manifest.py.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as cg;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'engine.dart';

typedef Json = Map<String, dynamic>;

/// Build-time configuration (set with --dart-define in the release workflow).
class UpdateConfig {
  static const publicKey = String.fromEnvironment('UPDATE_PUBLIC_KEY');
  static const abi = int.fromEnvironment('ENGINE_ABI', defaultValue: 1);
  static const repo = String.fromEnvironment('UPDATE_REPO', defaultValue: 'trevorhough802/ai-game-montage-maker');

  static String get releaseFeed => 'https://github.com/$repo/releases/latest/download/manifest.json';
  static String get presetsFeed => 'https://github.com/$repo/releases/download/presets/presets-manifest.json';
}

/// Platform key used in manifests.
String? get updatePlatformKey {
  if (Platform.isWindows) return 'windows-x64';
  if (Platform.isAndroid) return 'android-arm64';
  if (Platform.isLinux) return 'linux-x64';
  if (Platform.isMacOS) return 'macos-arm64';
  return null;
}

class DownloadProgress {
  DownloadProgress(this.label, this.received, this.total);
  final String label;
  final int received;
  final int? total;
  double? get fraction => total == null || total == 0 ? null : received / total!;
}

class AppUpdateInfo {
  AppUpdateInfo({required this.version, required this.required, this.url, this.notes = ''});
  final String version;
  final bool required;
  final String? url;
  final String notes;
}

class UpdateResult {
  final List<String> presetsUpdated = [];
  String? engineStaged;
  AppUpdateInfo? app;
  final List<String> warnings = [];

  bool get anything => presetsUpdated.isNotEmpty || engineStaged != null || app != null;
}

class UpdateService {
  UpdateService({
    required this.engine,
    required this.supportDir,
    required this.appBuild,
    http.Client? client,
    List<String>? feeds,
  })  : _client = client ?? http.Client(),
        feeds = feeds ?? [UpdateConfig.releaseFeed, UpdateConfig.presetsFeed];

  final Engine engine;
  final String supportDir;
  final int appBuild;
  final List<String> feeds;
  final http.Client _client;

  final _progress = StreamController<DownloadProgress?>.broadcast();

  /// Download progress for the UI; null when idle.
  Stream<DownloadProgress?> get progress => _progress.stream;

  String get _engineDir => p.join(supportDir, 'engine');

  // ----------------------------------------------------------- engine swap

  /// Call once at startup, before the first engine call. Promotes a staged
  /// engine to current and returns the library path to load, or null to use
  /// the engine bundled with the app.
  static Future<String?> prepareEngine(String supportDir) async {
    final root = p.join(supportDir, 'engine');
    final staged = Directory(p.join(root, 'staged'));
    final current = Directory(p.join(root, 'current'));
    if (await staged.exists()) {
      if (await current.exists()) await current.delete(recursive: true);
      await staged.rename(current.path);
    }
    final meta = File(p.join(current.path, 'engine.json'));
    final lib = File(p.join(current.path, engineLibraryName));
    if (!await meta.exists() || !await lib.exists()) return null;
    try {
      final m = jsonDecode(await meta.readAsString()) as Json;
      if (m['abi'] != UpdateConfig.abi) return null;
      return lib.path;
    } catch (_) {
      return null;
    }
  }

  /// If a hot-updated engine fails to load, drop it and fall back.
  static Future<void> discardCurrentEngine(String supportDir) async {
    final current = Directory(p.join(supportDir, 'engine', 'current'));
    if (await current.exists()) await current.delete(recursive: true);
  }

  // ---------------------------------------------------------------- checks

  Future<(Json, bool)?> _fetchManifest(String url) async {
    final res = await _client.get(Uri.parse(url));
    if (res.statusCode != 200) return null;
    final bytes = res.bodyBytes;
    var signed = false;
    if (UpdateConfig.publicKey.isNotEmpty) {
      final sig = await _client.get(Uri.parse('$url.sig'));
      if (sig.statusCode == 200) {
        signed = await verifySignature(bytes, sig.body.trim(), UpdateConfig.publicKey);
      }
    }
    return (jsonDecode(utf8.decode(bytes)) as Json, signed);
  }

  static Future<bool> verifySignature(List<int> data, String signatureB64, String publicKeyB64) async {
    try {
      final algo = cg.Ed25519();
      final sig = cg.Signature(
        base64Decode(signatureB64),
        publicKey: cg.SimplePublicKey(base64Decode(publicKeyB64), type: cg.KeyPairType.ed25519),
      );
      return await algo.verify(data, signature: sig);
    } catch (_) {
      return false;
    }
  }

  Future<Uint8List> _download(String url, String label, String expectedSha256) async {
    final req = await _client.send(http.Request('GET', Uri.parse(url)));
    if (req.statusCode != 200) throw HttpException('HTTP ${req.statusCode} for $url');
    final total = req.contentLength;
    final builder = BytesBuilder(copy: false);
    var received = 0;
    await for (final chunk in req.stream) {
      builder.add(chunk);
      received += chunk.length;
      _progress.add(DownloadProgress(label, received, total));
    }
    final bytes = builder.takeBytes();
    if (sha256.convert(bytes).toString() != expectedSha256.toLowerCase()) {
      throw StateError('Checksum mismatch for $label');
    }
    return bytes;
  }

  /// Check every feed and apply what can be applied without a reinstall.
  Future<UpdateResult> checkAndApply({String? currentEngineVersion}) async {
    final result = UpdateResult();
    try {
      final installed = {
        for (final pr in ((await engine.call('presets_list')) as List).cast<Json>()) pr['id'] as String: pr['version'] as String
      };

      for (final url in feeds) {
        (Json, bool)? fetched;
        try {
          fetched = await _fetchManifest(url);
        } catch (e) {
          result.warnings.add('Could not reach update feed: $e');
          continue;
        }
        if (fetched == null) continue;
        final (manifest, signed) = fetched;

        // 1. Presets: data only, validated by the engine before install.
        for (final pr in ((manifest['presets'] as List?) ?? const []).cast<Json>()) {
          final id = pr['id'] as String;
          final have = installed[id];
          if (have != null && !_newer(pr['version'] as String, have)) continue;
          try {
            final bytes = await _download(pr['url'] as String, '${pr['name'] ?? id} preset', pr['sha256'] as String);
            await engine.call('preset_install', {'json': utf8.decode(bytes)});
            installed[id] = pr['version'] as String;
            result.presetsUpdated.add('${pr['name'] ?? id} ${pr['version']}');
          } catch (e) {
            result.warnings.add('Preset $id not updated: $e');
          }
        }

        // 2. Engine: desktop only, signed manifests only, matching ABI only.
        final eng = manifest['engine'] as Json?;
        final file = (eng?['files'] as Json?)?[updatePlatformKey] as Json?;
        if (eng != null && file != null && !Platform.isAndroid && !Platform.isIOS) {
          final version = eng['version'] as String;
          final newer = currentEngineVersion == null || _newer(version, currentEngineVersion);
          if (newer && eng['abi'] == UpdateConfig.abi) {
            if (!signed) {
              result.warnings.add('Engine $version skipped: update feed is not signed.');
            } else {
              try {
                final bytes = await _download(file['url'] as String, 'Engine $version', file['sha256'] as String);
                final staged = Directory(p.join(_engineDir, 'staged'));
                if (await staged.exists()) await staged.delete(recursive: true);
                await staged.create(recursive: true);
                await File(p.join(staged.path, engineLibraryName)).writeAsBytes(bytes, flush: true);
                await File(p.join(staged.path, 'engine.json'))
                    .writeAsString(jsonEncode({'version': version, 'abi': eng['abi'], 'sha256': file['sha256']}));
                result.engineStaged = version;
              } catch (e) {
                result.warnings.add('Engine update failed: $e');
              }
            }
          }
        }

        // 3. Full app: only when needed or clearly newer.
        final app = manifest['app'] as Json?;
        final build = (app?['build'] as num?)?.toInt() ?? 0;
        if (app != null && build > appBuild) {
          final minBuild = (app['min_supported_build'] as num?)?.toInt() ?? 0;
          final abiMoved = eng != null && eng['abi'] != UpdateConfig.abi;
          final dl = (app['downloads'] as Json?)?[updatePlatformKey] as Json?;
          result.app = AppUpdateInfo(
            version: app['version'] as String,
            required: appBuild < minBuild || abiMoved,
            url: dl?['url'] as String?,
            notes: app['notes'] as String? ?? '',
          );
        }
      }
    } finally {
      _progress.add(null);
    }
    return result;
  }

  static bool _newer(String a, String b) {
    List<int> parts(String v) => v.replaceFirst('v', '').split(RegExp(r'[.\-+]')).map((x) => int.tryParse(x) ?? 0).toList();
    final pa = parts(a), pb = parts(b);
    for (var i = 0; i < (pa.length > pb.length ? pa.length : pb.length); i++) {
      final x = i < pa.length ? pa[i] : 0, y = i < pb.length ? pb[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  static bool isNewer(String a, String b) => _newer(a, b);
}
