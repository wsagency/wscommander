// @ts-check
import { defineConfig } from 'astro/config';

export default defineConfig({
  site: 'https://wscommander.com',
  output: 'static',
  trailingSlash: 'ignore',
  build: { inlineStylesheets: 'auto' },
  compressHTML: true,
});
