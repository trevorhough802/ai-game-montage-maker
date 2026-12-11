import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:montage_maker/core/updater.dart';

void main() {
  test('version comparison', () {
    expect(UpdateService.isNewer('2026.12.1', '2026.12.0'), isTrue);
    expect(UpdateService.isNewer('0.2.0', '0.10.0'), isFalse);
    expect(UpdateService.isNewer('v1.0', '1.0.0'), isFalse);
  });

  test('accepts a valid Ed25519 signature and rejects tampering', () async {
    final algo = Ed25519();
    final kp = await algo.newKeyPair();
    final pub = await kp.extractPublicKey();
    final data = utf8.encode('{"schema":1}');
    final sig = await algo.sign(data, keyPair: kp);
    final pubB64 = base64Encode(pub.bytes);
    final sigB64 = base64Encode(sig.bytes);
    expect(await UpdateService.verifySignature(data, sigB64, pubB64), isTrue);
    expect(await UpdateService.verifySignature(utf8.encode('{"schema":2}'), sigB64, pubB64), isFalse);
    expect(await UpdateService.verifySignature(data, 'garbage', pubB64), isFalse);
  });

  test('verifies a manifest signed by scripts/make_manifest.py', () async {
    final data = await File('test/fixtures/signed_manifest.json').readAsBytes();
    final sig = (await File('test/fixtures/signed_manifest.json.sig').readAsString()).trim();
    final pub = (await File('test/fixtures/signed_manifest.pub').readAsString()).trim();
    expect(await UpdateService.verifySignature(data, sig, pub), isTrue);
  });
}
