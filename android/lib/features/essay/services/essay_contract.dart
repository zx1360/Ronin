// 随笔跨端同步数据结构版本契约校验。

/// 当前客户端要求的随笔同步协议版本（v3 支持正文与标签双版本独立合并）。
const essaySchemaVersion = 3;

/// 校验服务端响应携带的 `essay_schema_version` 与客户端一致，否则阻断同步。
void requireEssaySchema(dynamic data) {
  if (data is! Map || data['essay_schema_version'] != essaySchemaVersion) {
    throw StateError('请先更新后端，以支持随笔编辑与标签独立同步');
  }
}
