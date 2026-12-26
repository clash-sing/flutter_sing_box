// 调用系统的 bcrypt.dll，只在 Windows 上跑。
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_sing_box/src/windows/cng_sha256.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('标准测试向量', () async {
    // FIPS 180-2 附录 B
    const vectors = {
      '': 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      'abc': 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq':
          '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    };
    for (final MapEntry(key: text, value: digest) in vectors.entries) {
      expect(await cngSha256(Stream.value(utf8.encode(text))), digest, reason: '「$text」');
    }
  });

  test('比一次交给系统的量大、分几段给、给空段：和整段算的一样', () async {
    final bytes = Uint8List.fromList(List.generate((5 << 20) + 7, (i) => i * 31 % 251));
    final digest = sha256.convert(bytes).toString();
    expect(await cngSha256(Stream.value(bytes)), digest);
    expect(
      await cngSha256(
        Stream.fromIterable([
          Uint8List.sublistView(bytes, 0, 3),
          Uint8List(0),
          Uint8List.sublistView(bytes, 3, 3 << 20),
          Uint8List.sublistView(bytes, 3 << 20),
        ]),
      ),
      digest,
    );
  });
}
