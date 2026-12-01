export const taskSources = {
  gallery: { label: '媒体库', path: '/API/ops/local/tasks' },
  comix: { label: '漫画', path: '/API/comix/tasks' },
};

export function taskPath(source, id) {
  return `${taskSources[source].path}/${encodeURIComponent(id)}`;
}

export async function fetchTasks(api, source, signal) {
  const response = await api.get(taskSources[source].path, { signal });
  return Array.isArray(response?.data?.tasks) ? response.data.tasks : [];
}
