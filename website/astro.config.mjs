import { defineConfig } from 'astro/config'
import { loadEnv } from 'vite'

const env = loadEnv(process.env.NODE_ENV || 'production', process.cwd(), '')
const site = env.SITE_URL || 'http://localhost:4321'
const url = new URL(site)
if (
  env.SITE_URL &&
  (url.protocol !== 'https:' ||
    url.pathname !== '/' ||
    url.search ||
    url.hash ||
    url.username ||
    url.password)
) {
  throw new Error('SITE_URL에는 https로 시작하는 공식 도메인만 입력하세요.')
}
export default defineConfig({
  site,
  output: 'static',
  trailingSlash: 'always',
  vite: {
    define: {
      'import.meta.env.INDEXABLE': JSON.stringify(Boolean(env.SITE_URL) && env.PREVIEW_ONLY !== '1'),
    },
  },
})
