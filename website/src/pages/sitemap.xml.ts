import type { APIRoute } from 'astro'
import { guides } from '../lib/guides'
import { tools } from '../lib/tools'
export const GET: APIRoute = ({ site }) => {
  const paths = [
    '/',
    ...guides.map((g) => '/guide/' + g.slug + '/'),
    ...tools.map((t) => '/calculator/' + t.slug + '/'),
  ]
  const body = paths.map((path) => '<url><loc>' + new URL(path, site).href + '</loc></url>').join('\n')
  return new Response(
    '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n' +
      body +
      '\n</urlset>',
    { headers: { 'Content-Type': 'application/xml; charset=utf-8' } },
  )
}
