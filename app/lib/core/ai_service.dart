// Natural-language editing through the user's own AI provider.
//
// The user signs in with an API key (stored in the OS keychain / Android
// Keystore via flutter_secure_storage). The engine builds the system prompt
// and validates the model's JSON commands, so every provider goes through the
// same safe edit path.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

enum AiProviderKind { anthropic, openAiCompatible }

class AiProviderConfig {
  AiProviderConfig({
    required this.kind,
    required this.model,
    this.baseUrl,
  });

  final AiProviderKind kind;
  final String model;

  /// For OpenAI-compatible servers (OpenAI, OpenRouter, Ollama, LM Studio...).
  final String? baseUrl;

  Map<String, dynamic> toJson() => {'kind': kind.name, 'model': model, 'baseUrl': baseUrl};

  static AiProviderConfig fromJson(Map<String, dynamic> j) => AiProviderConfig(
        kind: AiProviderKind.values.firstWhere((k) => k.name == j['kind'],
            orElse: () => AiProviderKind.anthropic),
        model: j['model'] as String? ?? defaultAnthropicModel,
        baseUrl: j['baseUrl'] as String?,
      );

  static const defaultAnthropicModel = 'claude-opus-5-5';
}

class AiException implements Exception {
  AiException(this.message);
  final String message;
  @override
  String toString() => message;
}

class AiService {
  AiService({FlutterSecureStorage? storage, http.Client? client, this.timeout = const Duration(minutes: 3)})
    : _storage = storage ?? const FlutterSecureStorage(),
      _client = client ?? http.Client();

  final FlutterSecureStorage _storage;
  final http.Client _client;

  /// A provider that never answers must not leave the AI panel spinning forever.
  final Duration timeout;
  static const _keyKey = 'ai.api_key';
  static const _cfgKey = 'ai.config';

  Future<AiProviderConfig?> loadConfig() async {
    final raw = await _storage.read(key: _cfgKey);
    if (raw == null) return null;
    // A damaged stored config must not break the AI panel; treat it as
    // signed out so the user can simply sign in again.
    try {
      final v = jsonDecode(raw);
      return v is Map<String, dynamic> ? AiProviderConfig.fromJson(v) : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<bool> get isSignedIn async => (await _storage.read(key: _keyKey))?.isNotEmpty ?? false;

  Future<void> signIn(AiProviderConfig config, String apiKey) async {
    await _storage.write(key: _keyKey, value: apiKey.trim());
    await _storage.write(key: _cfgKey, value: jsonEncode(config.toJson()));
  }

  Future<void> signOut() async {
    await _storage.delete(key: _keyKey);
  }

  /// Send [system] + [user] and return the model's text reply.
  Future<String> complete({required String system, required String user}) async {
    final config = await loadConfig();
    final key = await _storage.read(key: _keyKey);
    if (config == null || key == null || key.isEmpty) {
      throw AiException('Sign in to an AI provider first (Settings > AI).');
    }
    switch (config.kind) {
      case AiProviderKind.anthropic:
        return _anthropic(config, key, system, user);
      case AiProviderKind.openAiCompatible:
        return _openAi(config, key, system, user);
    }
  }

  Future<String> _anthropic(AiProviderConfig c, String key, String system, String user) async {
    final res = await _post(
      Uri.parse('https://api.anthropic.com/v1/messages'),
      headers: {
        'content-type': 'application/json',
        'x-api-key': key,
        'anthropic-version': '2026-10-21',
        // Re-run on a fallback model if a safety classifier declines.
        'anthropic-beta': 'server-side-fallback-2026-07-01',
      },
      body: jsonEncode({
        'model': c.model,
        'max_tokens': 16000,
        'system': system,
        'output_config': {'effort': 'medium'},
        'fallbacks': 'default',
        'messages': [
          {'role': 'user', 'content': user},
        ],
      }),
    );
    final body = _decode(res);
    if (res.statusCode != 200) {
      final err = body?['error'];
      throw AiException('Claude API error ${res.statusCode}: ${err is Map ? err['message'] : _snippet(res)}');
    }
    if (body == null) throw AiException('Claude API returned an unreadable response.');
    if (body['stop_reason'] == 'refusal') {
      throw AiException('The model declined this request.');
    }
    if (body['stop_reason'] == 'max_tokens') {
      // A cut-off reply is half a JSON edit plan; say so instead of failing
      // later with a confusing parse error.
      throw AiException('The reply was too long and got cut off. Try a shorter or more specific request.');
    }
    final content = ((body['content'] as List?) ?? const []).cast<Map<String, dynamic>>();
    return content.where((b) => b['type'] == 'text').map((b) => b['text'] as String).join();
  }

  Future<String> _openAi(AiProviderConfig c, String key, String system, String user) async {
    final base = (c.baseUrl?.isNotEmpty ?? false) ? c.baseUrl! : 'https://api.openai.com/v1';
    final res = await _post(
      Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/chat/completions'),
      headers: {'content-type': 'application/json', 'authorization': 'Bearer $key'},
      body: jsonEncode({
        'model': c.model,
        'messages': [
          {'role': 'system', 'content': system},
          {'role': 'user', 'content': user},
        ],
      }),
    );
    final body = _decode(res);
    if (res.statusCode != 200) {
      final err = body?['error'];
      throw AiException(
        'Provider error ${res.statusCode}: ${err is Map ? err['message'] ?? err : err ?? _snippet(res)}',
      );
    }
    final choices = body?['choices'];
    if (choices is! List || choices.isEmpty) throw AiException('The provider returned no answer.');
    final message = (choices.first as Map)['message'];
    return (message is Map ? message['content'] as String? : null) ?? '';
  }

  Future<http.Response> _post(Uri url, {required Map<String, String> headers, required String body}) async {
    try {
      return await _client.post(url, headers: headers, body: body).timeout(timeout);
    } on TimeoutException {
      throw AiException('The AI provider did not answer within ${timeout.inSeconds}s. Try again.');
    } on http.ClientException catch (e) {
      throw AiException('Could not reach the AI provider: ${e.message}');
    }
  }

  /// The JSON body, or null when the server sent something else (proxy or
  /// gateway error pages are often HTML).
  static Map<String, dynamic>? _decode(http.Response res) {
    try {
      final v = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
      return v is Map<String, dynamic> ? v : null;
    } on FormatException {
      return null;
    }
  }

  static String _snippet(http.Response res) {
    final text = utf8.decode(res.bodyBytes, allowMalformed: true).trim();
    if (text.isEmpty) return res.reasonPhrase ?? 'no details';
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }
}
