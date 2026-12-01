import 'package:torrid/core/utils/util.dart';

enum TransferType { sync, backup }

enum TransferTarget { all, booklet, essay, trace, preferences }

extension TransferTargetName on TransferTarget {
  String get displayName => switch (this) {
    TransferTarget.booklet => '打卡',
    TransferTarget.essay => '随笔',
    TransferTarget.trace => '时迹',
    TransferTarget.preferences => '偏好',
    TransferTarget.all => '所有',
  };
}

enum TransferStatus { idle, preparing, inProgress, success, failed }

class TransferProgress {
  final TransferType type;
  final TransferTarget target;
  final TransferStatus status;
  final int total;
  final int current;
  final String currentMessage;
  final String message;
  final List<FailedItem> failedItems;
  final String? errorMessage;
  final DateTime? startTime;
  final DateTime? endTime;

  const TransferProgress({
    required this.type,
    required this.target,
    this.status = TransferStatus.idle,
    this.total = 0,
    this.current = 0,
    this.currentMessage = '',
    this.message = '',
    this.failedItems = const [],
    this.errorMessage,
    this.startTime,
    this.endTime,
  });

  factory TransferProgress.idle() => const TransferProgress(
    type: TransferType.sync,
    target: TransferTarget.booklet,
    status: TransferStatus.idle,
  );

  bool get isIdle => status == TransferStatus.idle;
  bool get isInProgress =>
      status == TransferStatus.inProgress || status == TransferStatus.preparing;
  bool get isCompleted =>
      status == TransferStatus.success || status == TransferStatus.failed;
  bool get hasFailedItems => failedItems.isNotEmpty;
  double get progress => progressFraction(current, total);
  int get progressPercent => (progress * 100).round();

  Duration? get elapsed {
    if (startTime == null) return null;
    return (endTime ?? DateTime.now()).difference(startTime!);
  }

  String get typeName => type == TransferType.sync ? '同步' : '备份';
  String get targetName => target.displayName;

  TransferProgress copyWith({
    TransferType? type,
    TransferTarget? target,
    TransferStatus? status,
    int? total,
    int? current,
    String? currentMessage,
    String? message,
    List<FailedItem>? failedItems,
    String? errorMessage,
    DateTime? startTime,
    DateTime? endTime,
  }) {
    return TransferProgress(
      type: type ?? this.type,
      target: target ?? this.target,
      status: status ?? this.status,
      total: total ?? this.total,
      current: current ?? this.current,
      currentMessage: currentMessage ?? this.currentMessage,
      message: message ?? this.message,
      failedItems: failedItems ?? this.failedItems,
      errorMessage: errorMessage ?? this.errorMessage,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
    );
  }
}

class FailedItem {
  final String name;
  final String path;
  final String error;

  const FailedItem({
    required this.name,
    required this.path,
    required this.error,
  });
}

class TransferResult {
  final bool success;
  final String message;
  final int successCount;
  final int failedCount;
  final List<FailedItem> failedItems;
  final Duration? elapsed;

  const TransferResult({
    required this.success,
    required this.message,
    this.successCount = 0,
    this.failedCount = 0,
    this.failedItems = const [],
    this.elapsed,
  });

  factory TransferResult.success({
    required String message,
    int successCount = 0,
    Duration? elapsed,
  }) => TransferResult(
    success: true,
    message: message,
    successCount: successCount,
    elapsed: elapsed,
  );

  factory TransferResult.failed({
    required String message,
    int successCount = 0,
    int failedCount = 1,
    List<FailedItem> failedItems = const [],
    Duration? elapsed,
  }) => TransferResult(
    success: false,
    message: message,
    successCount: successCount,
    failedCount: failedCount,
    failedItems: failedItems,
    elapsed: elapsed,
  );
}

class TransferAction {
  final TransferType type;
  final TransferTarget target;
  final String label;
  final bool highlighted;

  const TransferAction({
    required this.type,
    required this.target,
    required this.label,
    this.highlighted = false,
  });
}
