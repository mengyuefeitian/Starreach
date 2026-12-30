// 扩展的设置页：目标语言、是否自动翻译、哪些语言的网页自动翻译。只有这里能写设置。
'use strict'

const LANGUAGES = [['zh-Hans', '简体中文'], ['zh-Hant', '繁体中文'], ['en', '英语'], ['ko', '韩语'], ['ja', '日语'],
  ['ru', '俄语'], ['fr', '法语'], ['de', '德语']]

const target = document.getElementById('target')
const auto = document.getElementById('auto')
const list = document.getElementById('sources')
const boxes = LANGUAGES.map(([code, name]) => {
  const option = document.createElement('option')
  option.value = code
  option.textContent = name
  target.append(option)
  const box = document.createElement('input')
  box.type = 'checkbox'
  box.value = code
  const row = document.createElement('label')
  row.append(name, box)
  list.append(row)
  return box
})

// 和目标语言相同的网页不用翻译
const refresh = () => boxes.forEach(box => {
  box.disabled = box.value === target.value
  box.parentElement.className = box.disabled ? 'off' : ''
})

const save = () => {
  refresh()
  return chrome.storage.local.set({ settings: {
    auto: auto.checked,
    target: target.value,
    sources: boxes.filter(box => box.checked).map(box => box.value)
  } })
}

const load = async () => {
  const { settings } = await chrome.storage.local.get('settings')
  auto.checked = settings?.auto === true
  target.value = LANGUAGES.some(([code]) => code === settings?.target) ? settings.target : 'zh-Hans'
  const sources = Array.isArray(settings?.sources) ? settings.sources : ['en']
  boxes.forEach(box => { box.checked = sources.includes(box.value) })
  refresh()
  for (const control of [target, auto, ...boxes]) control.addEventListener('change', save)
}

load()
