package com.clashsing.flutter_sing_box.aidl;

import android.os.ParcelFileDescriptor;

interface IConfigCheckService {
  /** 从 [config] 读到末尾，用内核检查。返回 null 表示通过，否则是内核报错的开头一段。 */
  @nullable String check(in ParcelFileDescriptor config, long timeoutMillis);
}
