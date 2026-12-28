// End-to-end tests of the whole site against a local, temporary database. Nothing here reaches Neon, Railway or real users.
import { defineConfig } from '@playwright/test';

export const PAGE = `http://127.0.0.1:${process.env.E2E_PORT || 5290}`;

export default defineConfig({
  testDir: 'tests',
  timeout: 120000,
  expect: { timeout: 10000 }, // the chat polls every 4 seconds
  fullyParallel: true,
  workers: 3,
  reporter: [['list'], ['html', { open: 'never' }]],
  use: {
    baseURL: PAGE,
    // The Chrome that is already installed. Without Chrome: `npx playwright install chromium`, then E2E_CHANNEL=chromium.
    channel: process.env.E2E_CHANNEL || 'chrome',
    locale: 'he-IL', timezoneId: 'Asia/Jerusalem',
    contextOptions: { reducedMotion: 'reduce' },
    launchOptions: { slowMo: Number(process.env.SLOWMO) || 0 },
    trace: 'retain-on-failure', screenshot: 'only-on-failure',
  },
  webServer: { command: 'node env/server.mjs', url: PAGE + '/health', reuseExistingServer: false, timeout: 60000 },
});
