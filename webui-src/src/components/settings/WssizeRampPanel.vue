<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { applySetting } from '../../api/endpoints'
import { busyActive, busyButton, withBusy } from '../../stores/busy'
import { refreshAll } from '../../stores/status'
import { refreshWssizeRampSettings, wssizeRampSettings } from '../../stores/settings'
import type { WssizeRampSettings } from '../../api/types'
import { announceRestart, restartSuffix, showToast } from '../../stores/toast'

const settings = computed(() => wssizeRampSettings.value)
const localCollectionLabel = computed(() => ({
  enabled: 'включён',
  disabled: 'выключен',
  unsupported: 'недоступен на этой платформе или dnsmasq без nftset/ipset',
}[settings.value?.googlevideo_local_collection ?? 'unsupported']))
const enabled = ref(false)
const mode = ref<WssizeRampSettings['mode']>('full')
const scale = ref(1)
const probe = ref<WssizeRampSettings['probe']>('data')
watch(settings, (value) => {
  if (!value) return
  enabled.value = value.enabled
  mode.value = value.mode
  scale.value = value.scale
  probe.value = value.probe ?? 'data'
}, { immediate: true })

const unchanged = computed(() => !!settings.value && enabled.value === settings.value.enabled
  && mode.value === settings.value.mode
  && scale.value === settings.value.scale
  && probe.value === (settings.value.probe ?? 'data'))

async function submit() {
  if (!Number.isInteger(scale.value) || scale.value < 0 || scale.value > 14) return
  const value = { ...settings.value!, enabled: enabled.value, mode: mode.value, scale: scale.value, probe: probe.value }
  try {
    await withBusy('wssize-ramp', async () => {
      announceRestart()
      const result = await applySetting.wssize_ramp(value)
      showToast(`wssize_ramp настройки сохранены.${restartSuffix(result)}`)
      await refreshWssizeRampSettings()
      await refreshAll()
    })
  } catch (error) {
    showToast((error as Error).message, 'error')
    await refreshWssizeRampSettings()
  }
}
</script>

<template>
  <section class="panel">
    <div class="panel-header">
      <h2>Экспериментальный wssize_ramp</h2>
      <span class="chip" id="wssize-ramp-state-chip" :class="{ 'is-ok': settings?.enabled }">
        {{ settings?.enabled ? 'включен' : 'выключен' }}
      </span>
    </div>
    <p class="panel-desc">Центральный список содержит {{ settings?.googlevideo_ips ?? 0 }} Googlevideo IP. Локальный DNS-сбор: {{ localCollectionLabel }}. Он пополняет kernel set через dnsmasq на OpenWrt; для управления используйте CLI, пункт 9 расширенных настроек. После сохранения zapret2 перезапускается, если он запущен.</p>
    <form id="wssize-ramp-form" class="settings-form" @submit.prevent="submit">
      <label class="toggle-field">
        <input id="wssize-ramp-toggle" type="checkbox" v-model="enabled" :disabled="busyActive">
        <span>Включить wssize_ramp</span>
      </label>
      <label>
        <span>Режим</span>
        <select id="wssize-ramp-mode" v-model="mode" :disabled="busyActive">
          <option value="full">Full — пересчитывать окно на последующих ACK</option>
          <option value="lite">Lite — прекратить подмену после первых байтов ответа</option>
          <option value="wssize_not">Zero Window Probe (Experimental)</option>
        </select>
      </label>
      <label>
        <span>Probe type</span>
        <select id="wssize-ramp-probe" v-model="probe" :disabled="busyActive || mode !== 'wssize_not'">
          <option value="data">Data — новые данные 1–7 байт</option>
          <option value="any">Any — также пустой probe</option>
        </select>
      </label>
      <label>
        <span>Scale (0–14)</span>
        <input id="wssize-ramp-scale" v-model.number="scale" type="number" min="0" max="14" step="1" :disabled="busyActive || mode === 'wssize_not'">
      </label>
      <p class="panel-desc">Экспериментальный режим восстановления скорости Googlevideo без уменьшения Window Scale. Может не работать с отдельными серверами, увеличивать время установления соединения или приводить к таймаутам. При проблемах вернитесь к Full или Lite.</p>
      <div class="card-actions">
        <button type="submit" class="primary" :class="{ 'is-busy': busyButton === 'wssize-ramp' }"
          :disabled="busyActive || unchanged || !Number.isInteger(scale) || scale < 0 || scale > 14">Сохранить</button>
      </div>
    </form>
  </section>
</template>
