import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { chromium } from 'playwright-core';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import Workbench from '../../app/workbench';
import { WorkbenchPlayer } from '../../app/workbench-player';
import type { WorkbenchDetail } from '../../app/workbench-state';

const track = { id: 'fixture', title: 'Sample', artist: 'Artist', duration: 10, albums: [] };
const detail: WorkbenchDetail = { key: track.id, track, local: { ...track, file: 'test.wav', hasLyrics: false }, result: { status: 'running' } };
const player = renderToStaticMarkup(createElement(WorkbenchPlayer, { detail, result: detail.result }));
const shell = renderToStaticMarkup(createElement(Workbench));

test('keyboard focus stays visible without outer rings on workbench controls', async t => {
  const browser = await chromium.launch(process.env.CHROME_PATH
    ? { executablePath: process.env.CHROME_PATH } : { channel: 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  page.setDefaultTimeout(10_000);
  await page.route('**/*', route => route.abort());
  await page.setContent(shell + '<div class="wb-shell"><label class="wb-version"><select><option>1</option></select></label>'
    + player + '<button id="other">Other</button></div>');
  for (const name of ['styles', 'workbench', 'toast']) {
    await page.addStyleTag({ content: await readFile(new URL('../../app/' + name + '.css', import.meta.url), 'utf8') });
  }
  // Simulate metadata readiness without loading media in a static render.
  await page.locator('.wb-player input[type=range]').evaluate(el => el.removeAttribute('disabled'));
  await page.addStyleTag({ content: '* { transition: none !important; }' });
  for (const [theme, forcedColors] of [['light', 'none'], ['dark', 'none'], ['light', 'active']] as const) {
    await page.emulateMedia({ forcedColors });
    await page.evaluate(value => document.documentElement.dataset.wbTheme = value, theme);
    const controls = ['.wb-search input', '.wb-source-select', '.wb-lyric-script select',
      '.wb-version select', '.wb-player-toggle', '.wb-player input[type=range]', '#other'];
    for (const selector of controls) {
      const matches = await page.locator(selector).all();
      assert.ok(matches.length, selector);
      for (const control of matches) {
        // Tab into the actual element. A preceding sentinel makes the check independent of order.
        await control.evaluate(el => {
          const before = document.createElement('button');
          el.before(before);
          (document.activeElement as HTMLElement)?.blur();
        });
        const read = () => control.evaluate(el => {
          const s = getComputedStyle(el);
          const border = getComputedStyle(el.closest('.search-input')?.closest('form') ?? el);
          return { outline: s.outlineStyle, shadow: s.boxShadow, frame: border.outlineStyle,
            glow: border.boxShadow, filter: s.filter, color: border.borderColor, fill: s.backgroundColor,
            thumb: parseFloat(s.getPropertyValue('--wb-seek-thumb-size')) || 11 };
        });
        const before = await read();
        await control.evaluate(el => (el.previousElementSibling as HTMLElement).focus());
        await page.keyboard.press('Tab');
        const label = [theme, forcedColors, selector].join(' ');
        assert.ok(await control.evaluate(el => el.matches(':focus-visible')), label);
        const after = await read();
        await control.evaluate(el => el.previousElementSibling!.remove());
        if (selector === '#other') {
          assert.notEqual(after.outline, 'none', label);
          continue;
        }
        for (const value of [after.outline, after.shadow, after.frame, after.glow]) assert.equal(value, 'none', label);
        assert.doesNotMatch(after.filter, /drop-shadow/, label);
        if (selector.endsWith('range]')) assert.ok(after.thumb > before.thumb, label);
        else if (selector === '.wb-player-toggle') assert.notEqual(after.fill, before.fill, label);
        else assert.notEqual(after.color, before.color, label);
      }
    }
  }
});
