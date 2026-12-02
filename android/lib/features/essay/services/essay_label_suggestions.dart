// 随笔 AI 标题与标签整理接口封装，通过 ApiClient.guard 统一映射网络错误。
import 'package:dio/dio.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/essay/models/essay.dart';

/// 单篇随笔的 AI 整理建议结果：推荐标题、待增标签、待移标签与理由说明。
typedef EssaySuggestions = ({
  String title,
  List<String> labels,
  List<String> removeLabels,
  String reason,
});

/// 调用 `/API/ai/essay/suggestions` 为单篇随笔生成标题与标签建议；传入 [branch] 时限定在该标签子树内细化。
Future<EssaySuggestions> suggestEssay({
  required ApiClient api,
  required String model,
  required Essay essay,
  required Map<String, String> labelPaths,
  required CancelToken cancelToken,
  String? branch,
}) => ApiClient.guard(() async {
  final response = await api.postJson(
    '/API/ai/essay/suggestions',
    cancelToken: cancelToken,
    receiveTimeout: const Duration(minutes: 5),
    data: {
      'model': model,
      'title': essay.title,
      'content': essay.content,
      'current_labels': essay.labels,
      'candidates': [
        for (final entry in labelPaths.entries)
          {'id': entry.key, 'path': entry.value},
      ],
      if (branch != null) 'branch': branch,
    },
  );
  final json = response.data as Map<String, dynamic>;
  return (
    title: json['title'] as String,
    labels: (json['labels'] as List).cast<String>(),
    removeLabels: (json['remove_labels'] as List).cast<String>(),
    reason: json['reason'] as String,
  );
});
