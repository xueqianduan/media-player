# LumiPlayer 磁力服务器设置弹窗修改方案

调整「发现 → 磁力 → 服务器设置」弹窗，让用户使用系统默认输入法编辑访问令牌、查看完整令牌，并在真机上验证截图。弹窗由 `_ConnectionDialog` 实现。 [弹窗源码](../lib/features/magnet/presentation/magnet_page.dart)

## 令牌输入框

当前访问令牌输入框使用 `obscureText: true`。Flutter 在 Android 上会把这一配置映射为密码输入类型，有些手机会因此启用系统安全键盘。将令牌改为默认明文显示，重开设置时回填已保存的完整值。允许选择、复制和粘贴，长令牌可以在框内换行显示。 [Flutter Android 输入类型实现](https://github.com/flutter/flutter/blob/master/engine/src/flutter/shell/platform/android/io/flutter/plugin/editing/TextInputPlugin.java#L270-L280)

将 `_ConnectionDialogState.build()` 中的令牌输入框调整为以下配置。

```dart
TextField(
  controller: _token,
  keyboardType: TextInputType.text,
  obscureText: false,
  autocorrect: false,
  enableSuggestions: true,
  enableInteractiveSelection: true,
  textCapitalization: TextCapitalization.none,
  minLines: 1,
  maxLines: 2,
  decoration: InputDecoration(labelText: '访问令牌', errorText: _error),
)
```

`enableSuggestions` 使用 `true`，因为 Flutter Android 实现可能把 `false` 映射为可见密码类型。将 `autocorrect` 关闭，避免自动更正改变令牌字符。保存时调用现有 `MagnetConnection` 校验 HTTPS 地址及令牌，并用 `FlutterSecureStorage` 保存。若 HTTPS 地址框也会切换到系统安全键盘，可把它一并改为普通文本输入。 [连接配置源码](../lib/features/magnet/data/magnet_api.dart)

## 截图检查

完成输入框调整后，在真机分别测试键盘弹出和收起时的截图。若问题仍在，核对当前 Activity 的窗口标志、系统安全键盘和设备截图策略。若定位到窗口限制由该弹窗触发，将调整限制在该弹窗的作用范围。 [Android 窗口截图限制说明](https://developer.android.com/security/fraud-prevention/activities#flag-secure)

## 真机验收

1. 将搜狗输入法设为系统默认。进入服务器设置，点访问令牌输入框，确认能唤起搜狗并正常输入、粘贴。
2. 保存配置后关闭并重开弹窗，确认可以看到完整令牌。长按复制，再与原始令牌核对字符。
3. 分别在键盘弹出和收起时截图，检查弹窗显示是否完整。
4. 保存后提交一个磁力任务，确认访问令牌通过认证，任务进度可正常查询。
