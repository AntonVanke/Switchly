const white = '#f7f8fa'
const muted = '#a9afb5'
const lime = '#cafa68'
const mint = '#55eaca'
const amber = '#ffbf64'
const blue = '#84baff'
const tile = '#1d2024'
const ink = '#0d1208'
const colors = [lime, mint, blue]

function units(char) {
  if (' .,:;!?ijlI1|()'.indexOf(char) !== -1) return 0.42
  if (char.charCodeAt(0) < 128 && 'MW@%wm'.indexOf(char) === -1) return 0.68
  return 1.04
}

function lengthOf(value) {
  let length = 0
  for (let i = 0; i < value.length; i++) length += units(value[i])
  return length
}

function linesOf(value, limit) {
  const lines = []
  let line = ''
  let length = 0
  for (let i = 0; i < value.length; i++) {
    const char = value[i]
    const size = units(char)
    if (char === '\n' || length + size > limit) {
      lines.push(line)
      length = 0
      line = ''
      if (char === '\n') continue
    }
    line += char
    if (char.charCodeAt(0) >= 0xd800 && char.charCodeAt(0) <= 0xdbff && i + 1 < value.length) {
      line += value[++i]
    }
    length += size
  }
  lines.push(line)
  return lines
}

function fit(value, width, max, min) {
  return Math.max(min || 25, Math.min(max, Math.floor(width / Math.max(1, lengthOf(String(value))))))
}

function rate(value) {
  return typeof value === 'number' ? value.toFixed(1) : value || '-'
}

function percent(value) {
  return typeof value === 'number' ? Math.round(Math.max(0, Math.min(100, value))) : 0
}

const statuses = {
  connecting: ['hour', 'lime'],
  sending: ['hour', 'lime'],
  receipt: ['check', 'lime'],
  finished: ['done', 'mint'],
  phone: ['phone', 'mint'],
  approval: ['lock', 'amber'],
  unknown: ['unknown', 'amber'],
  offline: ['offline', 'amber']
}

function buttonIcon(cmd) {
  return { phone: 'phone', connect: 'refresh', verify: 'refresh', send: 'send' }[cmd] || 'arrow'
}

function tabDots(draw, index) {
  for (let i = 0; i < 3; i++) {
    const active = i === index
    const x = 233 + (i - 1) * 27 + (active ? 0 : i < index ? -3 : 3)
    draw.box(x, 426, active ? 24 : 10, 10, active ? lime : '#595e62')
  }
  draw.tap(233, 434, 130, 46, 'left')
}

function hero(s, draw) {
  const waiting = s.page === 'home'
  draw.image(waiting ? 'lime' : 'mint', 233, 130, 424, 260)
  if (waiting) {
    if (s.command === 'connect') draw.image('icon', 233, 128, 116, 116, 'pop')
    else draw.image('question', 233, 128, 156, 124, 'pop')
    draw.label(s.title, 218, 224, 311, fit(s.title, 311, 46), white, true)
    draw.image('more', 393, 224, 27, 27)
    draw.label(s.subtitle, 233, 279, 389, fit(s.subtitle, 389, 28), muted)
    draw.tap(233, 124, 262, 126, s.command)
    draw.tap(233, 252, 382, 116, 'tasks', 0, s.title)
    draw.cta(s.cta, s.command, 355, 296, buttonIcon(s.command))
  } else {
    draw.image('wave', 233, 126, 236, 104, 'pulse')
    draw.label(s.elapsed, 233, 226, 385, fit(s.elapsed, 385, 82), white, true)
    const size = fit(s.title, 300, 34)
    draw.label(s.title, 218, 292, 306, size, white, true)
    draw.image('more', 239 + Math.min(149, Math.round(lengthOf(s.title) * size / 2)), 292, 25, 25)
    draw.tap(233, 126, 288, 115, 'activity')
    draw.tap(233, 254, 364, 128, 'tasks', 0, s.title)
    draw.cta(s.cta, s.command, 363, 264, 'list', true)
  }
  tabDots(draw, 0)
}

function notice(s, draw) {
  const incomplete = s.page === 'finished' && s.title !== '任务已完成'
  const badge = incomplete ? statuses.unknown : statuses[s.page] || statuses.offline
  draw.image(badge[1], 233, 130, 424, 260)
  draw.image('status-' + badge[0], 233, 136, 118, 118, 'pop')
  draw.label(s.title, 233, 237, 403, fit(s.title, 403, 42), white, true)
  const long = lengthOf(s.subtitle) > 14.5
  draw.label(s.subtitle, 233, 294, 361, long ? 25 : fit(s.subtitle, 361, 28, 24), muted, false, 'center', long ? 2 : 1)
  if (long) draw.tap(233, 294, 366, 68, 'read', 0, s.subtitle)
  if (s.page === 'finished' || s.page === 'approval') {
    draw.tap(233, 240, 355, long ? 40 : 127, 'tasks')
  }
  draw.cta(s.cta, s.command, 379, 262, s.command === 'back' ? '' : buttonIcon(s.command))
}

function question(s, draw, offset) {
  draw.nav((s.index + 1) + ' / ' + s.count, true)
  const long = lengthOf(s.question) > 10
  const heading = long ? 26 : fit(s.question, 389, 38)
  draw.label(s.question, 233, 163, 389, heading, white, true, 'center', long ? 2 : 1)
  draw.tap(233, 164, 391, 66, 'read', 0, s.question)
  const paged = s.choices.length > 3
  const count = paged ? 2 : 3
  draw.pages = Math.max(1, Math.ceil(s.choices.length / count))
  const start = offset * count
  s.choices.slice(start, start + count).forEach((str, i) => {
    const index = start + i
    const y = 239 + 83 * i
    const width = [356, 328, 216][i]
    const selected = s.selected === index
    const area = width - (selected ? 86 : 48)
    const size = fit(str, area, 32, 24)
    const multiline = lengthOf(str) * size > area
    const expand = lengthOf(str) * size > area * 1.85 || str.indexOf('\n') !== -1
    draw.box(233, y, width, 76, selected ? '#263319' : tile)
    draw.label(str, selected ? 219 : 233, y, area, size, selected ? lime : white, true, 'center', multiline ? 2 : 1)
    if (selected) draw.image('check', 233 + width / 2 - 32, y, 27, 27)
    draw.tap(233, y, width, 80, expand ? 'read' : 'pick', index, str, 'pick')
  })
  if (paged) draw.counter('选项', offset)
}

function review(s, draw, offset) {
  draw.pages = Math.max(1, Math.ceil(s.answers.length / 2))
  const last = offset + 1 === draw.pages
  draw.nav(draw.pages > 1 ? '核对 ' + (offset + 1) + '/' + draw.pages : '核对回答')
  s.answers.slice(offset * 2, offset * 2 + 2).forEach((entry, i) => {
    const y = 184 + i * 89
    const long = lengthOf(entry.label) > 3.7 || lengthOf(entry.value) > 6.3
    draw.box(233, y, 360, 78, tile)
    if (long) {
      draw.label(entry.label, 217, y - 15, 267, 23, muted)
      draw.label(entry.value, 217, y + 14, 267, 26, white, true)
    } else {
      draw.label(entry.label, 127, y, 91, fit(entry.label, 91, 27, 23), muted, false, 'left')
      draw.label(entry.value, 264, y, 176, fit(entry.value, 176, 31), white, true, 'right')
    }
    draw.image('more', 377, y, 24, 24)
    const read = lengthOf(entry.value) > 9.4 || lengthOf(entry.label) > 11.2
    draw.tap(233, y, 360, 82, read ? 'read' : 'edit', offset * 2 + i, entry.label + '\n' + entry.value, 'edit')
  })
  draw.cta(last ? '提交回答' : '下一页', last ? 'send' : 'next', 374, 262, last ? 'send' : 'arrow')
}

function list(s, draw, offset) {
  const tasks = s.page === 'tasks'
  const entries = tasks ? s.tasks : s.accounts
  draw.nav(tasks ? '选择任务' : s.period === 0 ? '5 小时剩余' : '7 天剩余')
  draw.pages = Math.max(1, Math.ceil(entries.length / 3))
  if (!entries.length) draw.label(tasks ? '暂无任务' : '暂无账号', 233, 224, 350, 32, muted)
  entries.slice(offset * 3, offset * 3 + 3).forEach((item, i) => {
    const index = offset * 3 + i
    if (tasks) {
      const y = 169 + i * 79
      const w = [342, 374, 330][i]
      const c = item.state === '待回答' || item.state === '待答' ? lime :
        item.state === '执行中' || item.state === '思考中' ? mint :
          item.state === '已完成' ? muted : amber
      draw.box(233, y, w, 70, tile)
      draw.label(item.title, 176, y, w - 158, fit(item.title, w - 158, 28, 24), white, true, 'left')
      draw.label(item.state, 233 + w / 2 - 73, y, 106, 24, c, false, 'right')
      draw.tap(233, y, w, 74, 'task', index, item.title, 'task')
    } else {
      const y = 159 + i * 85
      const w = i === 2 ? 260 : 290
      const x = 233 - w / 2
      const value = item.value
      const area = w - (item.current ? 134 : 100)
      const label = typeof value === 'number' ? percent(value) + '%' : '-'
      draw.label(item.name, x + area / 2, y, area, fit(item.name, area, 32), white, true, 'left')
      if (item.current) draw.image('check', x + area + 16, y, 28, 28)
      draw.label(label, 233 + w / 2 - 45, y, 90, 30, white, true, 'right')
      draw.box(233, y + 34, w, 10, '#282b2f')
      const fill = Math.round(w * percent(value) / 100)
      if (fill) draw.box(x + fill / 2, y + 34, fill, 10, colors[i])
      draw.tap(233, y + 12, w + 30, 76, item.current ? 'back' : 'user', index, item.name)
    }
  })
  if (draw.pages > 1) draw.counter(tasks ? '任务' : '账号', offset)
}

function activity(s, draw) {
  draw.nav('最近活动')
  if (!s.activity.length) draw.label('暂无活动', 233, 226, 376, 30, muted)
  if (s.activity.length > 1) {
    const height = (s.activity.length - 1) * 65
    draw.box(78, 181 + height / 2, 3, height, '#353a3d')
  }
  s.activity.slice(0, 3).forEach((str, i) => {
    const y = 181 + i * 65
    const d = i ? 14 : 20
    draw.box(78, y, d, d, i ? '#60686e' : mint)
    draw.label(str, 249, y, 286, fit(str, 286, 32), i ? muted : white, !i, 'left')
    draw.tap(233, y, 343, 64, 'read', i, str)
  })
  draw.cta('手机查看', 'phone', 386, 242, 'mobile', true)
}

function quota(s, draw) {
  draw.outer = percent(s.quota[0].value)
  draw.inner = percent(s.quota[1].value)
  draw.label(s.account, 233, 132, 262, fit(s.account, 262, 32), white, true)
  draw.box(233, 232, 2, 101, '#33363a')
  s.quota.forEach((entry, i) => {
    const x = i === 0 ? 149 : 317
    const available = typeof entry.value === 'number'
    const size = entry.value === 100 ? 55 : 68
    draw.label(i ? '7 天剩余' : '5 小时剩余', x, 191, 151, 26, colors[i], true)
    draw.label(available ? percent(entry.value) : '-', x - (available ? 18 : 0), 247, 105, size, white, true)
    if (available) draw.label('%', x + 44, 257, 39, 34, colors[i], true)
    draw.label(entry.reset, x, 302, 143, fit(entry.reset, 143, 24, 20), muted)
    draw.tap(x, 242, 162, 157, 'accounts', i)
  })
  draw.cta('对比账号', 'accounts', 367, 238, 'swap', true)
  tabDots(draw, 1)
}

function speed(s, draw) {
  const value = rate(s.speed.current)
  draw.label('最近输出速度', 233, 99, 288, 32, white, true)
  draw.label(value, 166, 183, 218, fit(value, 218, 93), white, true, 'right')
  draw.label('Token/s', 341, 202, 120, 27, muted, false, 'left')
  const samples = s.speed.samples.slice(-24)
  let peak = 1
  samples.forEach(value => { if (value > peak) peak = value })
  for (let i = 0; i < 24; i++) {
    const v = samples[i + samples.length - 24]
    const valid = typeof v === 'number'
    const h = valid ? Math.max(10, Math.round(88 * v / peak)) : 10
    const c = ['#5bdae2', '#59dfdc', '#57e5d5', mint, '#76efac', '#90f195', '#a7f582', lime][Math.floor(i / 3)]
    draw.box(49 + i * 16, 330 - h / 2, 11, h, valid ? c : '#42464c')
  }
  draw.label('近 24 小时', 230, 375, 200, 27, muted)
  draw.image('more', 318, 375, 23, 23)
  draw.tap(233, 238, 385, 329, 'average')
  tabDots(draw, 2)
}

function average(s, draw) {
  draw.nav('速度对比')
  draw.label('Token/s', 233, 155, 222, 26, muted)
  const keys = ['current', 'average', 'baseline']
  const names = ['最近一次', '24 小时均速', '7 天基线']
  keys.forEach((key, i) => {
    const y = 211 + i * 66
    const value = rate(s.speed[key])
    draw.label(names[i], 163, y, 169, 29, white, false, 'left')
    draw.label(value, 319, y, 125, fit(value, 125, 38), i ? white : lime, true, 'right')
    if (i < 2) draw.box(233, y + 35, 295, 2, '#282a2c')
  })
}

function handoff(s, draw) {
  draw.nav('切换账号')
  draw.label(s.title, 233, 187, 381, fit(s.title, 381, 48), lime, true)
  draw.tap(233, 187, 382, 70, 'read', 0, s.title)
  const lines = linesOf(s.subtitle.replace('确认后 ', '确认后\n'), 11.6)
  lines.slice(0, 2).forEach((line, i) => {
    draw.label(line, 233, lines.length === 1 ? 272 : 251 + i * 41, 360, 29)
  })
  draw.cta(s.cta, s.command, 376, 268, s.command === 'phone' ? 'phone' : '')
}

function reader(detail, draw, offset) {
  const lines = linesOf(detail.text, 10.7)
  draw.pages = Math.max(1, Math.ceil(lines.length / 5))
  const next = offset + 1 < draw.pages
  draw.nav(draw.pages === 1 ? '查看全文' : (offset + 1) + ' / ' + draw.pages)
  const visible = lines.slice(offset * 5, offset * 5 + 5)
  const top = 228 - (visible.length - 1) * 19
  visible.forEach((line, i) => draw.label(line, 233, top + i * 38, 345, 29))
  const labels = { pick: '选择此项', edit: '修改回答', task: '查看任务' }
  const command = next ? 'next' : detail.then || 'back'
  draw.cta(next ? '下一页' : labels[command] || '返回', command, 377, 248, command === 'back' ? '' : 'arrow', false, detail.index)
}

function geometry(x, y, w, h) {
  return { x: Math.round(x - w / 2), y: Math.round(y - h / 2), w, h }
}

function Dial() {
  this.labels = []
  this.panels = []
  this.images = []
  this.actions = []
  this.pages = 1
  this.outer = 0
  this.inner = 0
}

Dial.prototype.label = function (value, x, y, width, size, color, bold, align, lines) {
  const line = Math.ceil(size * 1.21)
  const item = geometry(x, y, width, line * (lines || 1))
  item.line = line
  item.size = size
  item.color = color || white
  item.weight = bold ? 'bold' : 'normal'
  item.align = align || 'center'
  item.lines = lines || 1
  item.value = String(value)
  this.labels.push(item)
}

Dial.prototype.image = function (name, x, y, w, h, animation) {
  const img = geometry(x, y, w, h)
  img.src = '/common/' + name + '.png'
  img.animation = animation || ''
  this.images.push(img)
}

Dial.prototype.box = function (x, y, w, h, color) {
  const box = geometry(x, y, w, h)
  box.color = color
  box.radius = Math.floor(Math.min(w, h) / 2)
  this.panels.push(box)
}

Dial.prototype.tap = function (x, y, w, h, name, index, text, then) {
  if (!name) return
  const action = geometry(x, y, w, h)
  action.name = name
  action.index = index || 0
  action.text = text || ''
  action.then = then || ''
  this.actions.push(action)
}

Dial.prototype.nav = function (title, phone) {
  this.box(102, 94, 64, 64, tile)
  this.image('back', 102, 94, 32, 32)
  this.tap(102, 92, 88, 76, 'back')
  this.label(title, 233, 92, 190, fit(title, 190, phone ? 29 : 33), phone ? lime : white, true)
  if (phone) {
    this.box(364, 94, 64, 64, tile)
    this.image('mobile', 364, 94, 33, 33)
    this.tap(364, 92, 88, 76, 'phone')
  }
}

Dial.prototype.cta = function (title, command, y, width, icon, secondary, index) {
  if (!title) return
  const area = width - (icon ? 90 : 34)
  this.box(233, y, width, 82, secondary ? tile : lime)
  this.label(title, icon ? 211 : 233, y, area, fit(title, area, 33), secondary ? white : ink, true)
  if (icon) this.image(icon, 233 + width / 2 - 40, y, 34, 34)
  this.tap(233, y, width, 84, command, index)
}

Dial.prototype.counter = function (label, offset) {
  this.label(label + ' ' + (offset + 1) + '/' + this.pages, 224, 402, 168, 25, lime, true)
  this.image('more', 313, 402, 22, 22)
  this.tap(233, 410, 219, 60, 'next')
}

const screens = { home: hero, running: hero, question, check: review, tasks: list, accounts: list, activity,
  quota, speed, average, handoff }

export default function screen(state, offset, detail) {
  const draw = new Dial()
  if (detail) reader(detail, draw, offset)
  else (screens[state.page] || notice)(state, draw, offset)
  return {
    labels: draw.labels, panels: draw.panels, images: draw.images, actions: draw.actions, pages: draw.pages,
    rings: !detail && state.page === 'quota', outer: draw.outer, inner: draw.inner
  }
}
