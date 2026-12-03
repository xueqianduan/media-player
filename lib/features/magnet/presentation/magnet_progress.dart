// -------------------------------------------------------------------------
// 功能：磁力任务进度文案与格式化
//
// 主要内容：
// - 上传子阶段（hashing / uploading / verifying）文案
// - 速率、剩余时间与整体进度
// -------------------------------------------------------------------------

import '../../../core/utils/formatters.dart';
import '../data/magnet_api.dart';

/// 上传速率：`12.4 MB/s`。
String magnetSpeed(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return '0 B/s';
  return '${formatBytes(bytesPerSecond)}/s';
}

/// 预计剩余时间：`约 14 分钟` / `约 1 小时 5 分钟`。
String magnetEta(int? seconds) {
  if (seconds == null || seconds <= 0) return '--';
  if (seconds < 60) return '约 $seconds 秒';
  final int minutes = (seconds / 60).ceil();
  if (minutes < 60) return '约 $minutes 分钟';
  final int hours = minutes ~/ 60;
  final int rest = minutes % 60;
  return rest == 0 ? '约 $hours 小时' : '约 $hours 小时 $rest 分钟';
}

/// 任务整体进度（0~1）。
///
/// 上传阶段优先用字节进度；旧服务端没有 `upload_progress` 时回退到文件数。
double magnetProgress(MagnetJson job) {
  final String state = job['state'] as String? ?? '';
  if (state == 'uploading') {
    final num? upload = job['upload_progress'] as num?;
    if (upload != null) return upload.toDouble().clamp(0.0, 1.0);
    final int total = (job['files'] as List<dynamic>?)?.length ?? 0;
    final int done = (job['uploaded_files'] as num?)?.toInt() ?? 0;
    if (total <= 0) return 0;
    return (done / total).clamp(0.0, 1.0);
  }
  final num? download = job['download_progress'] as num?;
  return download?.toDouble().clamp(0.0, 1.0) ?? 0;
}

/// 上传阶段文案；不是上传中或服务端未提供子阶段时返回 null。
String? magnetUploadLabel(MagnetJson job) {
  if (job['state'] != 'uploading') return null;
  final String? stage = job['upload_stage'] as String?;
  if (stage == null || stage.isEmpty) return null;
  final int done = (job['uploaded_files'] as num?)?.toInt() ?? 0;
  final int total = (job['files'] as List<dynamic>?)?.length ?? 0;
  final int current = total <= 0 ? done + 1 : (done + 1).clamp(1, total);
  switch (stage) {
    case 'hashing':
      final num? progress = job['upload_progress'] as num?;
      final int pct = progress == null
          ? ((done / (total <= 0 ? 1 : total)) * 100).round()
          : (progress.toDouble() * 100).round();
      return '正在校验本地文件（$current/$total）· $pct%';
    case 'uploading':
      final num? progress = job['upload_progress'] as num?;
      final int pct = ((progress?.toDouble() ?? 0) * 100).clamp(0, 100).round();
      final int uploaded = (job['uploaded_bytes'] as num?)?.toInt() ?? 0;
      final int totalBytes = (job['total_bytes'] as num?)?.toInt() ?? 0;
      final int speed = (job['upload_speed'] as num?)?.toInt() ?? 0;
      final int? eta = (job['upload_eta'] as num?)?.toInt();
      final StringBuffer buffer = StringBuffer('正在上传 Drive $pct%');
      if (totalBytes > 0) {
        buffer.write(
          ' · ${formatBytes(uploaded)} / ${formatBytes(totalBytes)}',
        );
      }
      if (speed > 0) buffer.write(' · ${magnetSpeed(speed)}');
      if (eta != null && eta > 0) buffer.write(' · 剩 ${magnetEta(eta)}');
      return buffer.toString();
    case 'verifying':
      return '正在核验 Drive 文件（$current/$total）…';
  }
  return null;
}

/// 任务卡片的状态文案。
String magnetStateLabel(
  MagnetJson job, {
  required int saved,
  required bool saving,
}) {
  final String state = job['state'] as String? ?? '';
  final List<dynamic> files = job['files'] as List<dynamic>? ?? <dynamic>[];
  final int total = files.length;
  final bool phone = job['destination'] == 'phone';
  final double progress = magnetProgress(job);
  switch (state) {
    case 'queued':
      return '排队中';
    case 'downloading':
      return 'VPS 下载 ${(progress * 100).toStringAsFixed(0)}%';
    case 'uploading':
      return magnetUploadLabel(job) ??
          '正在上传并校验 ${(job['uploaded_files'] as num?)?.toInt() ?? 0}/$total';
    case 'failed':
      return '任务失败';
    case 'completed' when !phone:
      return total == 0 ? 'Drive 上传完成' : 'Drive 上传完成 · 已校验 $total 个文件';
    case 'completed' when total > 0 && saved == total:
      return '已保存到手机 · $total 个文件';
    case 'completed' when saving:
      return '正在保存到手机 · $saved/$total';
    case 'completed':
      return 'VPS 下载完成 · 等待保存到手机';
  }
  return state;
}

/// 单文件可播状态。
String magnetFileStatus(MagnetJson file, {required bool driveReady}) {
  final double progress = ((file['progress'] as num?) ?? 1).toDouble();
  if (progress >= 1) return driveReady ? '云端已就绪' : '已下载到 VPS';
  return 'VPS 下载中 ${(progress * 100).round()}%';
}
