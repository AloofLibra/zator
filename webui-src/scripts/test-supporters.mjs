import assert from 'node:assert/strict'
import { createServer } from 'vite'

const server = await createServer({ server: { middlewareMode: true } })
const originalFetch = globalThis.fetch
try {
  const { parseSupporters, fetchSupporters, bundledSupporters } = await server.ssrLoadModule('/src/api/supporters.ts')
  assert.ok(bundledSupporters.development.includes('DarkMaz'))
  assert.ok(bundledSupporters.donations.includes('Я!'))
  const text = '# comment\r\n[development]\r\nDev\r\n\r\n[donations]\r\nИмя\r\n[note]\r\nСпасибо'
  assert.deepEqual(parseSupporters(text), { development: ['Dev'], donations: ['Имя'], note: ['Спасибо'] })
  assert.deepEqual(parseSupporters('[development]\nA\n[donations]\nB').note, [])
  for (const invalid of ['', '<html>404</html>', '[development]\nA', '[unknown]\nA', text + '\n[other]', 'x'.repeat(65537)]) {
    assert.throws(() => parseSupporters(invalid))
  }
  // Remote names are plain text; Vue interpolation must keep HTML inert.
  assert.deepEqual(parseSupporters('[development]\n<script>alert(1)</script>\n[donations]\nB').development, ['<script>alert(1)</script>'])
  globalThis.fetch = async (url, options) => {
    assert.equal(url, 'https://raw.githubusercontent.com/AloofLibra/zator/zator/data/supporters.txt')
    assert.equal(options.cache, 'no-store')
    assert.equal(options.credentials, 'omit')
    assert.ok(options.signal instanceof AbortSignal)
    return new Response(text)
  }
  assert.deepEqual(await fetchSupporters(), parseSupporters(text))
  globalThis.fetch = async () => new Response('Not found', { status: 404 })
  await assert.rejects(fetchSupporters(), /HTTP 404/)
  globalThis.fetch = async () => new Response('invalid')
  await assert.rejects(fetchSupporters())
  globalThis.fetch = async () => { throw new TypeError('Network unavailable') }
  await assert.rejects(fetchSupporters(), /Network unavailable/)
  const originalSetTimeout = globalThis.setTimeout
  try {
    globalThis.setTimeout = (callback, delay) => {
      assert.equal(delay, 8000)
      return originalSetTimeout(callback, 0)
    }
    globalThis.fetch = (_, { signal }) => new Promise((_, reject) => {
      signal.addEventListener('abort', () => reject(new DOMException('Timed out', 'AbortError')), { once: true })
    })
    await assert.rejects(fetchSupporters(), { name: 'AbortError' })
  } finally {
    globalThis.setTimeout = originalSetTimeout
  }
  console.log('supporters smoke ok')
} finally {
  globalThis.fetch = originalFetch
  await server.close()
}
