import bundledText from '../../../data/supporters.txt?raw'

export function parseSupporters(text: string) {
  if (text.length > 65536) throw new Error('Список слишком большой')
  const groups = { development: [] as string[], donations: [] as string[], note: [] as string[] }
  let section: keyof typeof groups | undefined
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim()
    if (!line || line.startsWith('#')) continue
    if (line === '[development]') section = 'development'
    else if (line === '[donations]') section = 'donations'
    else if (line === '[note]') section = 'note'
    else {
      if (!section || line.startsWith('[') || line.length > 300) {
        throw new Error('Неверный формат списка')
      }
      groups[section].push(line)
    }
  }
  if (!groups.development.length || !groups.donations.length) {
    throw new Error('В списке отсутствуют группы')
  }
  return groups
}

export const bundledSupporters = parseSupporters(bundledText)

export async function fetchSupporters() {
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), 8000)
  try {
    const response = await fetch('https://raw.githubusercontent.com/AloofLibra/zator/zator/data/supporters.txt', {
      cache: 'no-store', credentials: 'omit', signal: controller.signal,
    })
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    return parseSupporters(await response.text())
  } finally {
    clearTimeout(timeout)
  }
}
