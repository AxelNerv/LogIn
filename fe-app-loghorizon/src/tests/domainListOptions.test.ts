import { describe, expect, it } from 'vitest';

import { DOMAIN_LIST_OPTIONS } from '../constants';

describe('DOMAIN_LIST_OPTIONS', () => {
  it('preserves all legacy community list identifiers', () => {
    for (const key of [
      'russia_inside',
      'russia_outside',
      'ukraine_inside',
      'geoblock',
      'block',
      'youtube',
      'discord',
      'meta',
      'twitter',
      'telegram',
      'cloudflare',
      'cloudfront',
      'roblox',
      'ads_hagezi_pro',
      'supercell',
      'github',
    ]) {
      expect(DOMAIN_LIST_OPTIONS).toHaveProperty(key);
    }
  });

  it('includes curated tachyon-lists categories with readable labels', () => {
    expect(DOMAIN_LIST_OPTIONS).toMatchObject({
      ai_all: expect.stringContaining('AI'),
      openai: expect.stringContaining('OpenAI'),
      anthropic: expect.stringContaining('Anthropic'),
      crypto: expect.stringContaining('Crypto'),
      captcha_auth: expect.stringContaining('Captcha'),
      aws: expect.stringContaining('AWS'),
      gcp: expect.stringContaining('Google Cloud'),
      discord_voice: expect.stringContaining('Discord Voice'),
      games_all: expect.stringContaining('Games'),
      steam: expect.stringContaining('Steam'),
      ru_banks_gov: expect.stringContaining('Banks'),
      ru_whitelist: expect.stringContaining('Whitelist'),
    });
  });

  it('uses valid safe identifiers and non-empty labels for every entry', () => {
    const entries = Object.entries(DOMAIN_LIST_OPTIONS);
    expect(entries.length).toBeGreaterThanOrEqual(90);
    for (const [key, label] of entries) {
      expect(key).toMatch(/^[a-z0-9_]+$/);
      expect(label.trim().length).toBeGreaterThan(0);
    }
  });
});
