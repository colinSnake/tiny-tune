import { verifyLibrary } from '../src/verify-library';

const [staging, original, ...extra] = process.argv.slice(2);
if (!staging || extra.length) {
  console.error('pnpm verify:library 暂存目录 [简体转换前的同结构目录]');
  process.exitCode = 2;
} else {
  try {
    console.log(JSON.stringify(await verifyLibrary(staging, original), null, 2));
  } catch (error) {
    console.error((error as Error).message);
    process.exitCode = 1;
  }
}
