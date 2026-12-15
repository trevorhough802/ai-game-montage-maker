import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:montage_maker/core/ai_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<AiService> _signedIn(MockClient client, {Duration timeout = const Duration(seconds: 5)}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final ai = AiService(client: client, timeout: timeout);
  await ai.signIn(AiProviderConfig(kind: AiProviderKind.openAiCompatible, model: 'm'), 'key');
  return ai;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('returns the first choice text', () async {
    final ai = await _signedIn(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'hi'},
              },
            ],
          }),
          200,
        ),
      ),
    );
    expect(await ai.complete(system: 's', user: 'u'), 'hi');
  });

  test('HTML error pages become a readable error', () async {
    final ai = await _signedIn(MockClient((_) async => http.Response('<html>Bad gateway</html>', 502)));
    expect(
      () => ai.complete(system: 's', user: 'u'),
      throwsA(isA<AiException>().having((e) => e.message, 'message', contains('502'))),
    );
  });

  test('empty choices is an error, not a crash', () async {
    final ai = await _signedIn(MockClient((_) async => http.Response('{"choices":[]}', 200)));
    expect(() => ai.complete(system: 's', user: 'u'), throwsA(isA<AiException>()));
  });

  test('a provider that never answers times out', () async {
    final ai = await _signedIn(
      MockClient((_) => Future.delayed(const Duration(seconds: 2), () => http.Response('{}', 200))),
      timeout: const Duration(milliseconds: 50),
    );
    expect(
      () => ai.complete(system: 's', user: 'u'),
      throwsA(isA<AiException>().having((e) => e.message, 'message', contains('did not answer'))),
    );
  });

  test('a damaged stored config reads as signed out instead of throwing', () async {
    FlutterSecureStorage.setMockInitialValues({'ai.config': '{not json', 'ai.api_key': 'k'});
    final ai = AiService(client: MockClient((_) async => http.Response('{}', 200)));
    expect(await ai.loadConfig(), isNull);
    expect(() => ai.complete(system: 's', user: 'u'), throwsA(isA<AiException>()));
  });

  test('a Claude reply cut off at max_tokens is reported, not returned', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final ai = AiService(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'stop_reason': 'max_tokens',
            'content': [
              {'type': 'text', 'text': '{"ops": ['},
            ],
          }),
          200,
        ),
      ),
    );
    await ai.signIn(AiProviderConfig(kind: AiProviderKind.anthropic, model: 'claude-opus-5-5'), 'key');
    expect(
      () => ai.complete(system: 's', user: 'u'),
      throwsA(isA<AiException>().having((e) => e.message, 'message', contains('cut off'))),
    );
  });
}
