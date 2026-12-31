import 'dart:io';

import 'package:flutter_sing_box/src/windows/verified_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File file;
  late int hashed;
  late VerifiedFile verified;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fsb_verified_file');
    file = await File('${dir.path}/kernel').writeAsString('good');
    hashed = 0;
    verified = VerifiedFile(
      hasDigest: (file, digest) async {
        hashed++;
        return file.existsSync() && await file.readAsString() == digest;
      },
    );
  });
  tearDown(() => dir.delete(recursive: true));

  test('核对过、文件没变：不再读一遍', () async {
    expect(await verified.matches(file, 'good'), isTrue);
    expect(await verified.matches(file, 'good'), isTrue);
    expect(hashed, 1);
  });

  test('刚释放的文件：记下以后第一次也不读', () async {
    await verified.remember(file, 'good');
    expect(await verified.matches(file, 'good'), isTrue);
    expect(hashed, 0);
  });

  test('大小变了：重新核对，不符', () async {
    await verified.remember(file, 'good');
    await file.writeAsString('changed');
    expect(await verified.matches(file, 'good'), isFalse);
  });

  test('大小一样、修改时间变了：重新核对，不符', () async {
    await verified.remember(file, 'good');
    await file.writeAsString('evil');
    await file.setLastModified(DateTime(2001));
    expect(await verified.matches(file, 'good'), isFalse);
  });

  test('要的摘要变了：重新核对', () async {
    await verified.remember(file, 'good');
    expect(await verified.matches(file, 'other'), isFalse);
  });

  test('不符的结果不记：换回来以后认得', () async {
    await file.writeAsString('evil');
    expect(await verified.matches(file, 'good'), isFalse);
    await file.writeAsString('good');
    expect(await verified.matches(file, 'good'), isTrue);
  });

  test('文件没了：不符', () async {
    await verified.remember(file, 'good');
    await file.delete();
    expect(await verified.matches(file, 'good'), isFalse);
  });
}
