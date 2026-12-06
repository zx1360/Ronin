// 随笔标签的层级路径、后代与隐藏范围。

// 跨端契约（Monarch / Torrid / Northstar）内置「隐藏」根标签的固定 UUID，受保护不可编辑或删除。
const HIDDEN_LABEL_ID = '00000000-0000-4000-8000-000000000001';

export function labelTree(labels) {
  const byID = new Map(labels.map((l) => [l.id, l]));
  const path = (label) => {
    const names = [];
    // 父链遇到已访问的 ID 即停止，避免循环引用卡住路径生成。
    const seen = new Set();
    for (let row = label; row && !seen.has(row.id); row = byID.get(row.parent_id)) {
      seen.add(row.id);
      names.unshift(row.name);
    }
    return names.join(' / ');
  };
  return [...labels].map((l) => ({ ...l, path: path(l) })).sort((a, b) => a.path.localeCompare(b.path, 'zh-CN'));
}

export function descendants(labels, root) {
  if (!root) return new Set();
  const children = new Map();
  for (const label of labels) {
    const siblings = children.get(label.parent_id);
    if (siblings) siblings.push(label.id);
    else children.set(label.parent_id, [label.id]);
  }
  // Set 迭代会访问新加入的子节点，按广度展开并自动去重防环。
  const ids = new Set([root]);
  for (const id of ids) {
    for (const child of children.get(id) || []) ids.add(child);
  }
  return ids;
}

/** 优先按固定 ID 识别隐藏根，并兼容名为「隐藏」且无父节点的根标签。 */
export const isHiddenRoot = (label) => label.id === HIDDEN_LABEL_ID || (label.name === '隐藏' && !label.parent_id);

export const hiddenLabels = (labels) => new Set(
  labels.filter(isHiddenRoot).flatMap((l) => [...descendants(labels, l.id)]),
);
