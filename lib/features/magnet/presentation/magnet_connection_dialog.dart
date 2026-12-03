// -------------------------------------------------------------------------
// 功能：磁力服务器连接设置
//
// 主要内容：
// - 公共的服务器地址与访问令牌弹窗
// - 供磁力页、云库页、全局添加任务面板复用
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';

import '../data/magnet_api.dart';

/// 打开服务器设置弹窗；保存时返回已校验的 [MagnetConnection]。
Future<MagnetConnection?> showMagnetConnectionDialog(
  BuildContext context, {
  MagnetConnection? current,
}) {
  return showDialog<MagnetConnection>(
    context: context,
    builder: (_) => _ConnectionDialog(current: current),
  );
}

class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog({this.current});

  final MagnetConnection? current;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  late final TextEditingController _address;
  late final TextEditingController _token;
  String? _error;

  @override
  void initState() {
    super.initState();
    _address = TextEditingController(
      text: widget.current?.origin.toString() ?? defaultMagnetServer,
    );
    _token = TextEditingController(text: widget.current?.token);
  }

  @override
  void dispose() {
    _address.dispose();
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('磁力服务器'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'HTTPS 地址'),
          ),
          const SizedBox(height: 8),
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
          ),
        ],
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          try {
            Navigator.pop(
              context,
              MagnetConnection(_address.text, _token.text),
            );
          } catch (error) {
            setState(() => _error = error.toString());
          }
        },
        child: const Text('保存'),
      ),
    ],
  );
}
