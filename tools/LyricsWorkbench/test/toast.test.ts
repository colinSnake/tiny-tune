import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

const css = await readFile(new URL('../app/toast.css', import.meta.url), 'utf8');
const source = await readFile(new URL('../app/toast.tsx', import.meta.url), 'utf8');

test('global toasts are centered at the top and stay inside narrow viewports', () => {
  const stack = css.match(/\.wb-toast-stack\s*\{([^}]+)\}/)?.[1] ?? '';
  assert.match(stack, /position:\s*fixed/);
  assert.match(stack, /inset-block-start:\s*max\(/);
  assert.match(stack, /inset-inline-start:\s*50%/);
  assert.match(stack, /transform:\s*translateX\(-50%\)/);
  assert.match(stack, /inline-size:\s*min\(390px,calc\(100vw - 32px\)\)/);
  assert.doesNotMatch(stack, /inset-inline-end/);
});

test('all toast states expire after five seconds without resetting on interactions or retry countdowns', () => {
  assert.match(source, /const toastDuration = 5000;/);
  assert.match(source, /const exitDuration = 180;/);
  assert.match(source, /setTimeout\(\(\) => setExiting\(true\), toastDuration - exitDuration\)/);
  assert.match(source, /setTimeout\(\(\) => onDismiss\(id\), exitDuration\)/);
  assert.doesNotMatch(source, /setHovered|setFocused|9000|5500/);
});

test('toasts animate on entrance and dismissal and respect reduced motion', () => {
  assert.match(source, /data-exiting=\{exiting \|\| undefined\}/);
  assert.match(css, /animation:\s*wb-toast-enter 220ms/);
  assert.match(css, /\.wb-toast\[data-exiting="true"\][^{]*\{[^}]*animation:\s*wb-toast-exit 180ms/);
  assert.match(css, /@keyframes wb-toast-enter\s*\{\s*from\s*\{[^}]*opacity:\s*0;[^}]*translateY\(-/);
  assert.match(css, /@keyframes wb-toast-exit\s*\{/);
  assert.match(css, /@media\s*\(prefers-reduced-motion:\s*reduce\)\s*\{[^}]*animation:\s*none/);
});
