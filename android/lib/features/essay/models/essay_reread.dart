// 随笔随机重读抽选器：过滤隐藏标签子树与当日及之后条目，优先抽选往年同月同日。
import 'dart:math';

import 'package:torrid/features/essay/models/essay.dart';
import 'package:torrid/features/essay/models/label.dart';
import 'package:torrid/features/essay/models/label_tree.dart';

/// 有状态的随机重读抽选器，同一轮内不重复抽选，轮尽重置时避免与上一篇连续重复。
class EssayRereadPicker {
  final Random _random;
  final Set<String> _seen = {};
  String? _last;

  EssayRereadPicker({Random? random}) : _random = random ?? Random();

  /// 从 [now] 当日之前的可见随笔中抽取一篇；若存在未读过的往年同月同日条目则优先从中抽取。
  Essay? pick(Iterable<Essay> essays, Iterable<Label> labels, {DateTime? now}) {
    final today = now ?? DateTime.now();
    final day = DateTime(today.year, today.month, today.day);
    final pool = visibleEssays(essays, labels)
        .where(
          (essay) =>
              DateTime(essay.year, essay.month, essay.date.day).isBefore(day),
        )
        .toList();
    if (pool.isEmpty) return null;
    if (pool.every((essay) => _seen.contains(essay.id))) {
      _seen.clear();
      if (pool.length > 1 && _last != null) _seen.add(_last!);
    }
    final available = pool.where((essay) => !_seen.contains(essay.id)).toList();
    final anniversary = available
        .where(
          (essay) => essay.month == today.month && essay.date.day == today.day,
        )
        .toList();
    final candidates = anniversary.isNotEmpty ? anniversary : available;
    final essay = candidates[_random.nextInt(candidates.length)];
    _seen.add(essay.id);
    _last = essay.id;
    return essay;
  }
}
