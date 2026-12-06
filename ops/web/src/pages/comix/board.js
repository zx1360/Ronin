// 漫画管理页状态编排：负责 comix 环境与站点查询、网址批量提交追踪、漫画库筛选、追更/增量下载与章节详情。

import { ref, computed, onMounted } from 'vue';
import { useApi, assetUrl } from '../../api.js';
import { state, toast, confirmAction } from '../../store.js';
import { useAction, useLatest, usePolling } from '../../composables.js';
import { fetchTasks } from '../../tasks.js';
import { encodeStaticPath, progressPercent, taskActive } from '../../utils.js';
import {
  chapterStatusKind,
  chapterStatusText,
  normalizeSubmit,
  submitResultView,
  validateLatest,
  validateRange,
} from './helpers.js';

export function useComixBoard() {
  const api = useApi();
  const { busy, run: runAction } = useAction(api);
  const chaptersReq = useLatest();
  const comicsReq = useLatest();
  const unwrap = (payload) => payload.data;

  const config = ref(null);
  const configError = ref('');

  const loadConfig = async () => {
    try {
      config.value = unwrap(await api.get('/API/comix/config'));
      configError.value = '';
    } catch (err) {
      if (api.signal.aborted) return;
      config.value = null;
      configError.value = err.message;
    }
  };

  // 优先使用 config.value，缺失时回退到 state.cli.comix。配置明确不可用时保留 false。
  const comixAvailable = computed(() => (config.value ? config.value.available === true : state.cli.comix.available === true));
  const comixMessage = computed(() => config.value?.message || state.cli.comix.message || '');
  const comixPython = computed(() => config.value?.python || config.value?.configured_python || state.cli.comix.python || '—');
  const comixRoot = computed(() => config.value?.root || state.cli.comix.root || '—');

  const sites = ref([]);
  const sitesError = ref('');
  const loadSites = async () => {
    try {
      const data = unwrap(await api.get('/API/comix/sites'));
      sites.value = Array.isArray(data.sites) ? data.sites : [];
      sitesError.value = '';
    } catch (err) {
      if (api.signal.aborted) return;
      sites.value = [];
      sitesError.value = err.message;
    }
  };

  const runInit = async () => {
    const ok = await confirmAction('执行 comix init：建表并注册站点（幂等，可重复执行）。', {
      title: '确认初始化 comix',
    });
    if (!ok) return;
    await runAction(async () => {
      const data = unwrap(await api.post('/API/comix/init', {}, { timeoutMs: 120000 }));
      const message = typeof data?.message === 'string' ? data.message : '';
      toast(`初始化完成${message ? `：${message}` : ''}`, 'success');
      await Promise.all([loadSites(), loadConfig()]);
    }, '初始化失败');
  };

  const tasks = ref([]);
  const tasksError = ref('');
  // 新提交的 task_id 在任务列表接口短暂可见前先暂存，避免轮询器因尚未看到活动任务而过早停转；
  // 最多等待 15 轮（约 30 秒）后清空兜底，防止异常任务永不出现导致持续空转。
  const pendingIds = ref([]);
  let pendingRounds = 0;

  const loadTasks = async (signal) => {
    try {
      const list = await fetchTasks(api, 'comix', signal);
      if (signal.aborted) return;
      tasks.value = list;
      tasksError.value = '';
      const ids = new Set(list.map((item) => item.id));
      pendingIds.value = pendingIds.value.filter((id) => !ids.has(id));
    } catch (err) {
      if (api.signal.aborted) return;
      if (!signal.aborted) tasksError.value = err.message;
    }
  };

  const hasWork = computed(() => pendingIds.value.length > 0 || tasks.value.some((item) => taskActive(item.status)));

  const poller = usePolling(async (signal) => {
    await loadTasks(signal);
    if (signal.aborted) return;
    if (pendingIds.value.length) {
      pendingRounds += 1;
      if (pendingRounds > 15) {
        pendingIds.value = [];
        pendingRounds = 0;
      }
    } else {
      pendingRounds = 0;
    }
  }, { interval: () => 2, enabled: () => hasWork.value });

  const trackSubmitted = async (ids) => {
    const list = (ids || []).filter(Boolean);
    if (list.length) {
      pendingIds.value = [...new Set([...pendingIds.value, ...list])];
      pendingRounds = 0;
    }
    await poller.trigger();
  };

  const startTask = async (endpoint, body, label) => {
    const data = unwrap(await api.post(`/API/comix/${endpoint}`, body, { timeoutMs: 60000 }));
    const taskId = typeof data?.task_id === 'string' ? data.task_id : '';
    if (!taskId) throw new Error(`${label}未返回 task_id`);
    toast(`${label}已提交: ${taskId}`, 'success');
    await trackSubmitted([taskId]);
    return taskId;
  };

  const urlInput = ref('');
  const latestInput = ref('');
  const submitItems = ref([]);

  const submitResults = computed(() => {
    const byId = new Map(tasks.value.map((item) => [item.id, item]));
    return submitItems.value.map((item) => submitResultView(item, byId.get(item.taskId)));
  });

  const submitUrls = async () => {
    const urls = urlInput.value.split('\n').map((line) => line.trim()).filter(Boolean);
    if (!urls.length) {
      toast('请先粘贴至少一个漫画详情页网址', 'error');
      return;
    }
    const latestText = latestInput.value.trim();
    const latestError = validateLatest(latestText);
    if (latestError) {
      toast(latestError, 'error');
      return;
    }
    await runAction(async () => {
      submitItems.value = [];
      const body = { urls };
      if (latestText) body.latest = Number(latestText);
      const data = unwrap(await api.post('/API/comix/download-url', body, { timeoutMs: 60000 }));
      submitItems.value = (Array.isArray(data.tasks) ? data.tasks : []).map(normalizeSubmit);
      const ids = submitItems.value.map((item) => item.taskId).filter(Boolean);
      const failCount = submitItems.value.length - ids.length;
      if (!submitItems.value.length) toast('服务端未返回任何提交结果', 'error');
      else if (!ids.length) toast(`提交失败：${failCount} 个网址均未能启动任务`, 'error');
      else toast(`已启动 ${ids.length} 个下载任务${failCount ? `，${failCount} 个提交失败` : ''}`, 'success');
      await trackSubmitted(ids);
    }, '提交失败');
  };

  const comics = ref([]);
  const comicsError = ref('');
  const comicsLoading = ref(false);
  const keyword = ref('');
  const statusFilter = ref('all');
  const checkDownload = ref(false);
  const checkLatest = ref('');
  const downloadTarget = ref(null);
  const downloadForm = ref({ latest: '', range: '', noRetryFailed: false });
  const downloadError = ref('');
  const chaptersComic = ref(null);
  const chapters = ref([]);
  const chaptersLoading = ref(false);
  const chaptersError = ref('');
  const chapterKeyword = ref('');

  const loadComics = async () => {
    if (api.signal.aborted) return;
    const { signal } = comicsReq.next();
    comicsLoading.value = true;
    try {
      const data = unwrap(await api.get('/API/comix/list', { signal }));
      if (signal.aborted) return;
      comics.value = Array.isArray(data.comics) ? data.comics : [];
      comicsError.value = '';
    } catch (err) {
      if (api.signal.aborted || signal.aborted) return;
      comicsError.value = err.message;
    } finally {
      if (!signal.aborted) comicsLoading.value = false;
    }
  };

  const filteredComics = computed(() => {
    const word = keyword.value.trim().toLowerCase();
    const filter = statusFilter.value;
    return comics.value
      .filter((comic) => {
        if (word) {
          const hit = String(comic.title || '').toLowerCase().includes(word)
            || String(comic.site_name || '').toLowerCase().includes(word)
            || String(comic.comic_id) === word;
          if (!hit) return false;
        }
        if (filter === 'public') return comic.is_public === true;
        if (filter === 'hidden') return comic.is_public !== true;
        if (filter === 'readed') return comic.readed === true;
        if (filter === 'unread') return comic.readed !== true;
        if (filter === 'pending') return Number(comic.pending) > 0;
        if (filter === 'failed') return Number(comic.failed) > 0;
        if (filter === 'legacy') return comic.is_legacy === true;
        return true;
      })
      .map((comic) => ({
        ...comic,
        coverPath: comic.cover_image ? assetUrl(`/static/${encodeStaticPath(comic.cover_image)}`) : '',
        percent: progressPercent(comic.downloaded, comic.total_chapters),
      }));
  });

  const openDownload = (comic) => {
    downloadTarget.value = comic;
    downloadForm.value = { latest: '', range: '', noRetryFailed: false };
    downloadError.value = '';
  };

  const submitDownload = async () => {
    const comic = downloadTarget.value;
    if (!comic) return;
    const latestText = downloadForm.value.latest.trim();
    const rangeText = downloadForm.value.range.trim();
    const latestError = validateLatest(latestText);
    const rangeError = validateRange(rangeText);
    if (latestError || rangeError) {
      downloadError.value = latestError || rangeError;
      return;
    }
    if (latestText && rangeText) {
      downloadError.value = '「最新 N 章」与「章节区间」不能同时填写';
      return;
    }
    const body = { comic_id: comic.comic_id };
    if (latestText) body.latest = Number(latestText);
    if (rangeText) body.range = rangeText;
    if (downloadForm.value.noRetryFailed) body.no_retry_failed = true;

    await runAction(async () => {
      try {
        await startTask('download', body, '增量下载');
        downloadTarget.value = null;
        await loadComics();
      } catch (err) {
        // 弹窗保留提交错误，继续抛出由 runAction 显示全局提示。
        downloadError.value = err.message;
        throw err;
      }
    }, '提交下载失败');
  };

  const runUpdateCheck = async (comic, all) => {
    const latestText = checkLatest.value.trim();
    if (checkDownload.value) {
      const latestError = validateLatest(latestText);
      if (latestError) {
        toast(latestError, 'error');
        return;
      }
    }
    const body = all ? { all: true } : { comic_id: comic.comic_id };
    if (checkDownload.value) {
      body.download = true;
      if (latestText) body.latest = Number(latestText);
    }
    const what = all ? '全部已登记漫画' : `「${comic.title}」`;
    const ok = await confirmAction(
      `对${what}执行追更检查${checkDownload.value ? '，并自动下载新章节' : ''}？`,
      { title: all ? '确认全站追更检查' : '确认追更检查' },
    );
    if (!ok) return;
    await runAction(() => startTask('update-check', body, all ? '全站追更检查' : '追更检查'), '提交追更检查失败');
  };

  const toggleComicFlag = async (comic, field) => {
    const next = comic[field] !== true;
    const action = field === 'is_public' ? `设为${next ? '公开' : '隐藏'}` : `标记为${next ? '已读' : '未读'}`;
    if (!await confirmAction(`将「${comic.title}」${action}？`, { title: '更新书库管理字段' })) return;
    await runAction(async () => {
      // 公开和已读字段由漫画记录接口写入，路径使用单数 /API/comic/comic-info/:id。
      await api.put(`/API/comic/comic-info/${comic.comic_id}`, { [field]: next });
      toast(`「${comic.title}」已${action}`, 'success');
    }, '更新失败');
    await loadComics();
  };

  const closeChapters = () => {
    chaptersReq.cancel();
    chaptersLoading.value = false;
    chaptersComic.value = null;
    chapters.value = [];
    chaptersError.value = '';
  };

  const removeComic = async (comic) => {
    const ok = await confirmAction(
      `确认删除「${comic.title}」吗？\n将同时删除数据库记录与本地文件（${comic.rel_dir || '未知目录'}），不可恢复。`,
      { title: '删除漫画', danger: true },
    );
    if (!ok) return;
    await runAction(async () => {
      const data = unwrap(
        await api.post('/API/comix/delete', { comic_id: comic.comic_id, keep_files: false }, { timeoutMs: 180000 }),
      );
      if (chaptersComic.value?.comic_id === comic.comic_id) closeChapters();
      if (downloadTarget.value?.comic_id === comic.comic_id) downloadTarget.value = null;
      // 记录已删除但磁盘清理失败时，提示残留目录供处理。
      if (data?.files_removed === false) {
        toast(`记录已删除，文件清理失败，残留目录：${data.leftover_path || '未知'}`, 'error');
      } else {
        toast(`「${comic.title}」已删除`, 'success');
      }
    }, '删除失败');
    await loadComics();
  };

  const runClean = async () => {
    const ok = await confirmAction('孤儿回收：清理数据库里中断残留的 running 任务与 .downloading 临时目录。', {
      title: '确认孤儿回收',
      danger: true,
    });
    if (!ok) return;
    await runAction(() => startTask('clean', {}, '孤儿回收'), '提交清理失败');
  };

  const openChapters = async (comic) => {
    const { signal } = chaptersReq.next();
    chaptersComic.value = comic;
    chapters.value = [];
    chaptersError.value = '';
    chapterKeyword.value = '';
    chaptersLoading.value = true;
    try {
      const data = unwrap(await api.get(`/API/comix/chapters/${comic.comic_id}`, { signal }));
      if (signal.aborted) return;
      chapters.value = Array.isArray(data.chapters) ? data.chapters : [];
    } catch (err) {
      if (api.signal.aborted || signal.aborted) return;
      chaptersError.value = err.message;
    } finally {
      if (!signal.aborted) chaptersLoading.value = false;
    }
  };

  const chapterDoneCount = computed(() => chapters.value.filter((item) => item.status === 'done').length);
  const chapterFailedCount = computed(() => chapters.value.filter((item) => item.status === 'failed').length);

  const filteredChapters = computed(() => {
    const word = chapterKeyword.value.trim().toLowerCase();
    return chapters.value
      .filter((chapter) => !word
        || String(chapter.title || '').toLowerCase().includes(word)
        || String(chapter.chapter_no).includes(word)
        || String(chapter.status || '').toLowerCase().includes(word))
      .map((chapter) => ({
        ...chapter,
        statusKind: chapterStatusKind(chapter.status),
        statusText: chapterStatusText(chapter.status),
      }));
  });

  // 漫画列表延后到进入 library 标签页时加载。
  const onTabChange = (name) => {
    if (name === 'library') loadComics();
  };

  onMounted(() => {
    loadConfig();
    loadSites();
    poller.trigger();
  });

  return {
    busy,
    onTabChange,
    configError, comixAvailable, comixMessage, comixPython, comixRoot,
    runInit,
    sites, sitesError, loadSites,
    tasksError,
    urlInput, latestInput, submitResults, submitUrls,
    comics, comicsError, comicsLoading, keyword, statusFilter, filteredComics, loadComics,
    checkDownload, checkLatest, runUpdateCheck, runClean,
    downloadTarget, downloadForm, downloadError, openDownload, submitDownload,
    toggleComicFlag, removeComic,
    chaptersComic, chapters, chaptersError, chaptersLoading, chapterKeyword,
    chapterDoneCount, chapterFailedCount, filteredChapters, openChapters, closeChapters,
  };
}
