import 'dart:ffi';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

/// 用系统自带的 bcrypt.dll 计算 [chunks] 的 SHA-256，返回小写十六进制，与 `package:crypto` 的写法一致。
///
/// 系统的实现会用处理器的 SHA 指令，几十 MB 的内核文件比 `package:crypto` 快一个数量级。
Future<String> cngSha256(Stream<List<int>> chunks) async {
  final bcrypt = DynamicLibrary.open('bcrypt.dll');
  final createHash = bcrypt.lookupFunction<_CreateHashNative, _CreateHash>('BCryptCreateHash');
  final hashData = bcrypt.lookupFunction<_HashDataNative, _HashData>('BCryptHashData');
  final finishHash = bcrypt.lookupFunction<_HashDataNative, _HashData>('BCryptFinishHash');
  final destroyHash = bcrypt.lookupFunction<_DestroyHashNative, _DestroyHash>('BCryptDestroyHash');

  void check(int status, String function) {
    if (status != 0) {
      throw StateError('$function 失败: 0x${status.toUnsigned(32).toRadixString(16)}');
    }
  }

  final arena = Arena();
  try {
    final handle = arena<Pointer>();
    // 哈希对象的内存由系统分配，BCryptDestroyHash 时释放
    check(
      createHash(Pointer.fromAddress(_sha256AlgHandle), handle, nullptr, 0, nullptr, 0, 0),
      'BCryptCreateHash',
    );
    arena.onReleaseAll(() => destroyHash(handle.value));

    final buffer = arena<Uint8>(_bufferSize);
    final view = buffer.asTypedList(_bufferSize);
    await for (final chunk in chunks) {
      for (var start = 0; start < chunk.length; start += _bufferSize) {
        final length = math.min(_bufferSize, chunk.length - start);
        view.setRange(0, length, chunk, start);
        check(hashData(handle.value, buffer, length, 0), 'BCryptHashData');
      }
    }
    check(finishHash(handle.value, buffer, _digestSize, 0), 'BCryptFinishHash');
    return [
      for (final byte in view.take(_digestSize)) byte.toRadixString(16).padLeft(2, '0'),
    ].join();
  } finally {
    arena.releaseAll();
  }
}

/// `BCRYPT_SHA256_ALG_HANDLE`（bcrypt.h），Windows 10 起。
const int _sha256AlgHandle = 0x41;

/// 每次交给系统的字节数。
const int _bufferSize = 1 << 20;

/// SHA-256 摘要的字节数。
const int _digestSize = 32;

typedef _CreateHashNative =
    Int32 Function(
      Pointer,
      Pointer<Pointer>,
      Pointer<Uint8>,
      Uint32,
      Pointer<Uint8>,
      Uint32,
      Uint32,
    );
typedef _CreateHash =
    int Function(Pointer, Pointer<Pointer>, Pointer<Uint8>, int, Pointer<Uint8>, int, int);
typedef _HashDataNative = Int32 Function(Pointer, Pointer<Uint8>, Uint32, Uint32);
typedef _HashData = int Function(Pointer, Pointer<Uint8>, int, int);
typedef _DestroyHashNative = Int32 Function(Pointer);
typedef _DestroyHash = int Function(Pointer);
