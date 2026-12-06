// 随笔全文搜索索引 Provider：在后台 isolate 中按当前浏览筛选结果构建内存索引。
import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/features/essay/models/essay_search.dart';
import 'package:torrid/features/essay/providers/essay_derived_providers.dart';

part 'search_provider.g.dart';

@riverpod
Future<EssaySearchIndex> essaySearchIndex(Ref ref) async {
  final essays = await ref.watch(filteredEssaysProvider.future);
  return compute(EssaySearchIndex.new, essays);
}
