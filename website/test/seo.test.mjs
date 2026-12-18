import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
const read = (path) => readFileSync('dist/' + path, 'utf8')
const urls = [...read('sitemap.xml').matchAll(/<loc>([^<]+)<\/loc>/g)].map((match) => new URL(match[1]))
test('사이트맵의 모든 페이지와 링크, 공유 정보, 구조화 데이터 검사', () => {
  const titles = new Set(),
    descriptions = new Set()
  assert.equal(urls.length, 7)
  for (const url of urls) {
    const page = read(url.pathname + 'index.html')
    const meta = (name) =>
      page.match(new RegExp('<meta (?:property|name)="' + name + '" content="([^"]+)"'))?.[1]
    assert.equal(page.match(/<h1\b/g)?.length, 1)
    assert.ok(page.includes('rel="canonical" href="' + url.href + '"'))
    assert.equal(meta('og:url'), url.href)
    assert.equal(meta('og:title'), page.match(/<title>([^<]+)<\/title>/)[1])
    assert.ok(meta('description')?.length > 25)
    assert.ok(existsSync('dist' + new URL(meta('og:image')).pathname))
    titles.add(meta('og:title'))
    descriptions.add(meta('description'))
    const data = JSON.parse(page.match(/<script type="application\/ld\+json">([^<]+)<\/script>/)[1])
    assert.equal(data['@graph'][0].url, url.href)
    assert.equal(data['@graph'][1]['@type'], url.pathname === '/' ? 'SoftwareApplication' : 'BreadcrumbList')
    assert.ok(page.includes('https://apps.apple.com/kr/app/id6747009759'))
    for (const [, path] of page.matchAll(/(?:href|src)="(\/[^"#]*)/g)) {
      assert.ok(existsSync('dist' + path + (path.endsWith('/') ? 'index.html' : '')), path)
    }
    if (url.protocol === 'http:') assert.equal(meta('robots'), 'noindex,follow')
    if (meta('robots').startsWith('index')) {
      assert.ok(read('robots.txt').includes(url.origin + '/sitemap.xml'))
      assert.equal(url.protocol, 'https:')
    }
  }
  assert.equal(titles.size, 7)
  assert.equal(descriptions.size, 7)
})
test('홈페이지에 스크린샷 8장, 질문 10개 및 모든 하위 페이지 연결', () => {
  const home = read('index.html')
  assert.equal(home.match(/<details\b/g)?.length, 10)
  assert.equal(home.match(/<img [^>]*src="\/images\/store-/g)?.length, 8)
  for (const url of urls) assert.ok(home.includes('href="' + url.pathname + '"'))
})
