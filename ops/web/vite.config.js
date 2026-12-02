// Northstar Vite 构建配置：产物以 /ops/ 为根路径交由 Monarch 静态托管。

import { defineConfig } from 'vite';
import vue from '@vitejs/plugin-vue';

export default defineConfig({
  base: '/ops/',
  plugins: [vue()],
});
