// -------------------------------------------------------------------------
// 功能：磁力 Android 通道
//
// 主要内容：
// - 与 MainActivity 的 MagnetBridge 通信（保存进度、已保存文件路径）
// -------------------------------------------------------------------------

import 'package:flutter/services.dart';

const MethodChannel magnetChannel = MethodChannel('lumiplayer/magnet');
