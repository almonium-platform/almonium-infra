// One fresh browser per run. Do not turn probe traffic into visitor analytics.
import { browser } from 'k6/browser';
import { check } from 'k6';

export const options = {
  scenarios: {
    frontend: {
      executor: 'shared-iterations',
      iterations: 1,
      options: { browser: { type: 'chromium' } },
    },
  },
};

export default async function () {
  const context = await browser.newContext({ viewport: { width: 1360, height: 850 } });
  await context.addInitScript(() => {
    Object.defineProperty(navigator, 'globalPrivacyControl', { value: true });
  });
  const page = await context.newPage();
  let passed = false;
  try {
    await page.route(/^https:\/\/almonium\.com\/(?:_rum\?|assets\/analytics\.html)|^https:\/\/(?:[\w-]+\.)*(?:posthog\.com|googletagmanager\.com|google-analytics\.com)\//,
      async route => { await route.fulfill({ status: 204 }); });

    const response = await page.goto('https://almonium.com/', { waitUntil: 'domcontentloaded', timeout: 15000 });
    if (response.status() !== 200) throw new Error('Homepage returned HTTP ' + response.status());
    // The prerendered preview lives outside app-root. It cannot satisfy this check.
    await page.locator('app-root app-landing .hero h1').waitFor({ state: 'visible', timeout: 15000 });
    await page.evaluate(() => { window.almoniumProbe = true; });
    await page.locator('app-root app-public-navbar a[href="/pricing"]').click({ timeout: 5000 });
    await page.locator('app-root app-pricing h1').waitFor({ state: 'visible', timeout: 10000 });
    if (!await page.evaluate(() => window.almoniumProbe && location.pathname === '/pricing')) {
      throw new Error('Pricing did not open in the running Angular application');
    }
    passed = true;
  } finally {
    check(passed, { 'Angular started and opened Pricing': ok => ok });
    await page.close();
    await context.close();
  }
}
