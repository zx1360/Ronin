// 随笔本机草稿 IndexedDB 存储封装：维护单连接缓存与事务提交级落盘确认。

// 单例连接 Promise：在打开失败、被阻塞、连接关闭或版本变更时置空，使后续操作自动重建连接。
let database = null;

function open() {
  if (!database) {
    database = new Promise((resolve, reject) => {
      const request = indexedDB.open('northstar-essay-drafts', 1);
      request.onupgradeneeded = () => request.result.createObjectStore('drafts', { keyPath: 'id' });
      request.onsuccess = () => {
        const db = request.result;
        db.onclose = () => { database = null; };
        db.onversionchange = () => { db.close(); database = null; };
        resolve(db);
      };
      request.onerror = () => {
        database = null;
        reject(request.error);
      };
      request.onblocked = () => {
        database = null;
        reject(new Error('草稿库被其他页面占用，请关闭旧页面后重试'));
      };
    });
  }
  return database;
}

/** 通过 getAll 读取全部草稿，put 写入带 ID 的草稿，delete 按 ID 删除。 */
export async function draftStore(action, value) {
  const db = await open();
  return new Promise((resolve, reject) => {
    const tx = db.transaction('drafts', action === 'getAll' ? 'readonly' : 'readwrite');
    const request = tx.objectStore('drafts')[action](value);
    // 等 tx.oncomplete 而非 request.onsuccess 才兑现，确保事务已真正提交落盘后才通知离开守卫或发布流程。
    tx.oncomplete = () => resolve(request.result);
    tx.onerror = () => reject(tx.error);
    tx.onabort = () => reject(tx.error || new Error('草稿保存已中断'));
  });
}
