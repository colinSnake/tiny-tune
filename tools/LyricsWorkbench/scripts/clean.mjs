import { lstat, rm } from 'node:fs/promises';
import { dirname } from 'node:path';

const targets = {
  dev: [['.build-output/vite-dev', 'directory']],
  build: [
    ['dist/public', 'directory'],
    ['dist/server', 'directory'],
    ['.build-output/vite-build', 'directory'],
    ['.build-output/bundle-analysis.html', 'file'],
  ],
};
const target = process.argv[2];
if (target !== 'dev' && target !== 'build') throw new Error('请选择清理目标：build 或 dev。');

async function inspect(path, type) {
  const url = new URL(`../${path}`, import.meta.url);
  try {
    const stat = await lstat(url);
    if (type === 'directory' ? !stat.isDirectory() : !stat.isFile()) {
      throw new Error(`拒绝清理类型不符的路径：${path}`);
    }
    return url;
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
    return null;
  }
}

// Validate parents and targets before removing anything. lstat does not follow the final symlink.
const paths = targets[target];
for (const parent of new Set(paths.map(([path]) => dirname(path)))) {
  await inspect(parent, 'directory');
}
const entries = await Promise.all(paths.map(async ([path, type]) => [await inspect(path, type), type]));
for (const [url, type] of entries) {
  if (url) await rm(url, { recursive: type === 'directory', force: true });
}
console.log(`已清理 Web ${target === 'dev' ? '开发缓存' : '构建产物与缓存'}。`);
