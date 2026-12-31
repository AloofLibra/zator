import { api, formBody } from './client'
import type {
  ApplyResult, BackupsPayload, CheckPayload, CustomImportResult, CustomListPayload,
  CustomBlobsPayload, DomainsImportResult, DomainsListPayload, FallbackSettings, H3CurlStatus,
  ModeSettingData, PortInfo, PortsSettings, ProfileInfo, ProviderSettings, ScopesPayload,
  StatePayload, StatusPayload, TlsBlobSettings, UdpGamesSettings, UpdateCheckResult,
  WgBlobSettings, WgStateSettings, Recommendations, SupersweepPayload, WssizeRampSettings,
} from './types'

export const fetchStatus = (scope: string) =>
  api<StatusPayload>(`/cgi-bin/status.cgi?scope=${encodeURIComponent(scope)}`)

export const fetchState = (scope: string) =>
  api<StatePayload>(`/cgi-bin/state.cgi?scope=${encodeURIComponent(scope)}`)

export const fetchRecommendations = (signal?: AbortSignal) =>
  api<Recommendations>('/cgi-bin/settings.cgi?setting=recommendations', { signal })

export const fetchSupersweep = (signal?: AbortSignal) =>
  api<SupersweepPayload>('/cgi-bin/settings.cgi?setting=supersweep', { signal })

export const fetchH3Curl = (signal?: AbortSignal) =>
  api<H3CurlStatus>('/cgi-bin/settings.cgi?setting=h3_curl', { signal })

export const fetchCustomStrats = (block: string, signal?: AbortSignal) =>
  api<CustomListPayload>(
    `/cgi-bin/custom.cgi${block ? `?block=${encodeURIComponent(block)}` : ''}`, { signal })

export const customStratsPost = (body: Record<string, string>) =>
  api<ApplyResult & CustomImportResult>('/cgi-bin/custom.cgi', formBody(body))

export const customStrats = {
  add: (block: string, value: string, comment: string) =>
    customStratsPost({ action: 'add', block, value, comment }),
  edit: (id: string, block: string, value: string, comment: string) =>
    customStratsPost({ action: 'edit', id, block, value, comment }),
  enable: (id: string, enabled: boolean) =>
    customStratsPost({ action: 'enable', id, value: enabled ? '1' : '0' }),
  remove: (id: string) => customStratsPost({ action: 'delete', id }),
  import: (block: string, text: string) => customStratsPost({ action: 'import', block, text }),
  apply: () => customStratsPost({ action: 'apply' }),
}

// Пользовательские блобы («Свои блобы»): CRUD деклараций --blob= + загрузка
// файлов в files/fake/custom_blob/ (бинарное тело запроса, без multipart).
export const fetchCustomBlobs = (signal?: AbortSignal) =>
  api<CustomBlobsPayload>('/cgi-bin/blobs.cgi', { signal })

export const customBlobsPost = (body: Record<string, string>) =>
  api<ApplyResult & { renamed?: boolean }>('/cgi-bin/blobs.cgi', formBody(body))

export const customBlobs = {
  add: (name: string, file: string, comment: string) =>
    customBlobsPost({ action: 'add', value: name, file, comment }),
  edit: (id: string, name: string, file: string, comment: string) =>
    customBlobsPost({ action: 'edit', id, value: name, file, comment }),
  remove: (id: string) => customBlobsPost({ action: 'delete', id }),
  apply: () => customBlobsPost({ action: 'apply' }),
}

export const customBlobsUpload = (name: string, data: ArrayBuffer) =>
  api<{ ok?: boolean; file?: string; created?: number | null }>(
    `/cgi-bin/blobs.cgi?action=upload&name=${encodeURIComponent(name)}`,
    { method: 'POST', body: data, headers: { 'Content-Type': 'application/octet-stream' } })

// SNI-пул вкладки «Блобы и SNI»: те же POST blobs.cgi, применяется на лету
// (TTL ~2 с), рестарт не нужен. list — домены через перевод строки/пробел.
export const sni = {
  pin: (profile: string, domain: string) =>
    customBlobsPost({ action: 'sni_pin', profile, value: domain }),
  assignSet: (profile: string, name: string) =>
    customBlobsPost({ action: 'sni_pool_assign', profile, value: name }),
  customList: (profile: string, list: string) =>
    customBlobsPost({ action: 'sni_pool_custom', profile, list }),
  clearPool: (profile: string) =>
    customBlobsPost({ action: 'sni_pool_clear', profile }),
  policy: (profile: string, value: string) =>
    customBlobsPost({ action: 'sni_pool_policy', profile, value }),
  writeSet: (name: string, list: string) =>
    customBlobsPost({ action: 'sni_set_write', name, list }),
  deleteSet: (name: string) =>
    customBlobsPost({ action: 'sni_set_delete', name }),
}

export const fetchScopes = () => api<ScopesPayload>('/cgi-bin/scopes.cgi')

export const setLock = (profile: string, strategy: number, scope: string) =>
  api<Record<string, never>>('/cgi-bin/set-lock.cgi',
    formBody({ profile, strategy, scope }))

export const clearLock = (profile: string, scope: string) =>
  api<Record<string, never>>('/cgi-bin/clear-lock.cgi',
    formBody({ profile, scope }))

export const serviceAction = (action: 'start' | 'stop' | 'restart') =>
  api<Record<string, never>>('/cgi-bin/service.cgi', formBody({ action }))

export const runCheck = () =>
  api<CheckPayload>('/cgi-bin/check.cgi', { method: 'POST' })

export const profileCheck = (profile: string, scope: string) =>
  api<CheckPayload>('/cgi-bin/check.cgi',
    formBody({ profile, scope }))

export const fetchTlsBlobSettings = () =>
  api<TlsBlobSettings>('/cgi-bin/settings.cgi')

export const fetchSetting = {
  wg_blob: () => api<WgBlobSettings>('/cgi-bin/settings.cgi?setting=wg_blob'),
  wg_state: () => api<WgStateSettings>('/cgi-bin/settings.cgi?setting=wg_state'),
  fallback: () => api<FallbackSettings>('/cgi-bin/settings.cgi?setting=fallback'),
  'udp-games': () => api<UdpGamesSettings>('/cgi-bin/settings.cgi?setting=udp-games'),
  auto_mode: () => api<ModeSettingData>('/cgi-bin/settings.cgi?setting=auto_mode'),
  hostlist: () => api<ModeSettingData>('/cgi-bin/settings.cgi?setting=hostlist'),
  rst_guard: () => api<ModeSettingData>('/cgi-bin/settings.cgi?setting=rst_guard'),
  reasm: () => api<ModeSettingData>('/cgi-bin/settings.cgi?setting=reasm'),
  quic443: () => api<ModeSettingData>('/cgi-bin/settings.cgi?setting=quic443'),
  dns_desync: () => api<ModeSettingData>('/cgi-bin/settings.cgi?setting=dns_desync'),
  ports: () => api<PortsSettings>('/cgi-bin/settings.cgi?setting=ports'),
  provider: () => api<ProviderSettings>('/cgi-bin/settings.cgi?setting=provider'),
  update_check: () => api<UpdateCheckResult>('/cgi-bin/settings.cgi?setting=update_check'),
  wssize_ramp: () => api<WssizeRampSettings>('/cgi-bin/settings.cgi?setting=wssize_ramp'),
}

export const applySetting = {
  tls_blob: (value: string) =>
    api<ApplyResult>('/cgi-bin/settings.cgi', formBody({ setting: 'tls_blob', value })),
  tls_blob_profile: (profile: string, value: string) =>
    api<ApplyResult>('/cgi-bin/settings.cgi', formBody({ setting: 'tls_blob_profile', profile, value })),
  fake_mode: (profile: string, value: string) =>
    api<ApplyResult>('/cgi-bin/settings.cgi', formBody({ setting: 'fake_mode', profile, value })),
  clone_size: (profile: string, value: string) =>
    api<ApplyResult>('/cgi-bin/settings.cgi', formBody({ setting: 'clone_size', profile, value })),
  tls_blob_ver: (profile: string, value: string) =>
    api<ApplyResult>('/cgi-bin/settings.cgi', formBody({ setting: 'tls_blob_ver', profile, value })),
  wg_blob: (value: string, restart: boolean) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody(restart ? { setting: 'wg_blob', value } : { setting: 'wg_blob', value, restart: '0' })),
  wg_repeats: (value: number, restart: boolean) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody(restart ? { setting: 'wg_repeats', value } : { setting: 'wg_repeats', value, restart: '0' })),
  wg_state: (enabled: boolean, restart: boolean) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody(restart
        ? { setting: 'wg_state', value: enabled ? '1' : '0' }
        : { setting: 'wg_state', value: enabled ? '1' : '0', restart: '0' })),
  fallback_state: (enabled: boolean) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody({ setting: 'fallback_state', value: enabled ? '1' : '0' })),
  udp_games_state: (enabled: boolean) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody({ setting: 'udp_games_state', value: enabled ? '1' : '0' })),
  mode_state: (postKey: string, enabled: boolean) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody({ setting: postKey, value: enabled ? '1' : '0' })),
  ports_add: (proto: string, value: string) =>
    api<ApplyResult & { added: number }>('/cgi-bin/settings.cgi',
      formBody({ setting: 'ports_add', proto, value })),
  ports_remove: (proto: string, value: string) =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody({ setting: 'ports_remove', proto, value })),
  provider_set: (name: string, city: string) =>
    api<Record<string, never>>('/cgi-bin/settings.cgi',
      formBody({ setting: 'provider_set', name, city })),
  provider_redetect: () =>
    api<ApplyResult>('/cgi-bin/settings.cgi',
      formBody({ setting: 'provider_redetect' })),
  wssize_ramp: (settings: WssizeRampSettings) =>
    api<ApplyResult & WssizeRampSettings>('/cgi-bin/settings.cgi',
      formBody({ setting: 'wssize_ramp', value: settings.enabled ? '1' : '0',
        mode: settings.mode, scale: String(settings.scale), probe: settings.probe ?? 'data' })),
}

export const fetchDomainsList = (list: string) =>
  api<DomainsListPayload>(`/cgi-bin/domains.cgi?${new URLSearchParams({ list })}`)

const domainsPost = (body: Record<string, string>) =>
  api<ApplyResult & DomainsImportResult>('/cgi-bin/domains.cgi', formBody(body))

export const domains = {
  add: (list: string, domain: string) => domainsPost({ list, action: 'add', domain }),
  remove: (list: string, domain: string) => domainsPost({ list, action: 'remove', domain }),
  rename: (list: string, domain: string, new_domain: string) =>
    domainsPost({ list, action: 'rename', domain, new_domain }),
  import: (list: string, domain: string) => domainsPost({ list, action: 'import', domain }),
  clear: (list: string) => domainsPost({ list, action: 'clear' }),
  check: (domain: string) => domainsPost({ list: 'custom_rkn', action: 'check', domain }),
  set_strategy: (domain: string, strategy: string) =>
    domainsPost({ list: 'custom_rkn', action: 'set_strategy', domain, strategy }),
  clear_strategy: (domain: string) => domainsPost({ list: 'custom_rkn', action: 'clear_strategy', domain }),
}

export const fetchBackups = () => api<BackupsPayload>('/cgi-bin/backups.cgi')

export const backups = {
  create: () => api<{ name: string }>('/cgi-bin/backups.cgi', formBody({ action: 'create' })),
  delete: (name: string) => api<Record<string, never>>('/cgi-bin/backups.cgi', formBody({ action: 'delete', name })),
  downloadUrl: (name: string) => `/cgi-bin/backups.cgi?action=download&name=${encodeURIComponent(name)}`,
  upload: (file: File) => api<{ name: string }>(
    `/cgi-bin/backups.cgi?action=upload&name=${encodeURIComponent(file.name)}`,
    { method: 'POST', headers: { 'Content-Type': 'application/x-tar' }, body: file }),
}

export type { ProfileInfo, PortInfo }
