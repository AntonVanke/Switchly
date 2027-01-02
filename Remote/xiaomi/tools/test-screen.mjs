import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'

const url = name => new URL('../src/' + name, import.meta.url)
const source = name => readFileSync(url(name), 'utf8')
const load = async name => (await import('data:text/javascript;base64,' + Buffer.from(source(name)).toString('base64'))).default
const screen = await load('common/screen.js')
const flow = await load('flow.js')
const script = source('pages/index/index.ux').split('<script>')[1].split('</script>')[0]
  .replace(/^import .*$/gm, '').replace('export default', 'return')
let app, sent, stored = '', buzz = 0
const phone = {
  send(data) { sent = data },
  read(success) { success(stored) },
  save(data, success) { stored = data; success() },
  buzz() { buzz++ }
}
const createController = render => {
  app = flow(render, phone)
  return { ...app, destroy: app.hide }
}
const page = new Function('createController', 'screen', script)(createController, screen)
Object.assign(page, page.private)

const pages = new Set()
function verify(expected) {
  const dial = page.dial
  assert.equal(page.snapshot.page, expected)
  pages.add(expected)
  assert.ok(dial.labels.length)
  for (const obj of [...dial.labels, ...dial.images, ...dial.panels, ...dial.actions]) {
    assert.ok(obj.w > 0 && obj.h > 0 && obj.x >= 0 && obj.y >= 0 && obj.x + obj.w <= 466 && obj.y + obj.h <= 466, JSON.stringify(obj))
  }
  for (const label of dial.labels) assert.doesNotMatch(label.value, /undefined|NaN|null/)
  for (const img of dial.images) assert.ok(existsSync(url(img.src.slice(1))), img.src)
  dial.actions.forEach((a, index) => {
    assert.ok(Math.hypot(a.x + a.w / 2 - 233, a.y + a.h / 2 - 233) < 233)
    for (const b of dial.actions.slice(index + 1)) {
      assert.ok(a.x + a.w <= b.x || b.x + b.w <= a.x || a.y + a.h <= b.y || b.y + b.h <= a.y,
        expected + ' overlap: ' + a.name + ' and ' + b.name)
    }
  })
}
function reply(data) {
  app.receive({ v: 1, id: sent.id, data })
}
function tap(name, index = 0, hold = false) {
  const i = page.dial.actions.findIndex(a => a.name === name && a.index === index)
  assert.notEqual(i, -1, page.snapshot.page + '/' + name + '/' + index)
  page.start()
  if (hold) page.hold(i)
  page.press(i)
}
function swipe(direction) {
  page.start()
  page.swipe({ direction })
}
function has(value) {
  return page.dial.labels.some(x => x.value === value)
}

const task = {
  host: 'Mac mini', thread: 'task1', seconds: 73,
  tasks: ['waiting', 'running', 'approval', 'idle', 'paused'].map((state, i) => ({
    id: 'task' + (i + 1), title: '任务 ' + (i + 1), state
  })),
  activity: ['正在汇总', '已读取账号数据', '已配置时间范围'],
  form: {
    ticket: 'answer-1', request: 'request-1',
    questions: [
      { title: '选择一个方案', options: ['甲', '乙', '丙', '丁', '分段阅读'.repeat(15)] },
      { title: '统计周期', options: ['7 天', '30 天'] },
      { title: '分组', options: ['团队', '个人'] }
    ]
  }
}
const accounts = [
  { name: 'Studio', current: true, enabled: true, values: [[100], [null]] },
  { name: 'Work', enabled: false, values: [[0], [13]] },
  { name: 'Design', enabled: true, values: [[90], [33]] },
  { name: 'Lab', id: 'lab', enabled: true, values: [[20], [50]] }
]
try {
  page.onInit()
  page.onShow()
  verify('connecting')
  reply(task)
  verify('home')
  tap('question')
  verify('question')
  tap('next')
  swipe('up')
  tap('read', 4)
  verify('question')
  tap('next', 4)
  tap('pick', 4)
  verify('question')
  tap('pick', 0)
  tap('pick', 1)
  verify('check')
  tap('edit', 1)
  tap('pick', 1)
  tap('next')
  tap('send')
  verify('sending')
  assert.deepEqual(sent.picks, [4, 1, 1])
  reply({ receipt: 'pending' })
  verify('unknown')
  tap('verify')
  assert.equal(sent.op, 'status')
  reply({ receipt: 'ok' })
  verify('receipt')
  assert.equal(stored, '')
  assert.equal(buzz, 1)
  tap('home')
  reply({ ...task, form: null, thread: 'task2' })
  verify('running')
  tap('activity')
  verify('activity')
  tap('phone')
  reply({})
  verify('phone')
  tap('back')
  tap('back')
  tap('tasks')
  verify('tasks')
  tap('next')
  tap('task', 3, true)
  assert.ok(page.detail)
  tap('task', 3)
  assert.equal(sent.thread, 'task4')
  reply({ ...task, form: null, thread: 'task4' })
  verify('finished')
  tap('tasks')
  tap('task', 2)
  reply({ ...task, form: null, thread: 'task3' })
  verify('approval')
  tap('tasks')
  tap('back')
  swipe('left')
  reply({ accounts })
  verify('quota')
  assert.equal(page.dial.outer, 100)
  assert.equal(page.dial.inner, 0)
  assert.ok(has('-'))
  tap('accounts', 1)
  verify('accounts')
  tap('user', 1)
  verify('handoff')
  assert.ok(has('Work') && !page.dial.actions.some(a => a.name === 'phone'))
  tap('back')
  tap('next')
  tap('user', 3)
  verify('handoff')
  assert.ok(has('Lab'))
  tap('phone')
  assert.equal(sent.account, 'lab')
  reply({})
  tap('back')
  tap('back')
  swipe('left')
  reply({ speed: { current: 78.4, average: 66, baseline: null, samples: [42, null, 0, 68.1] } })
  verify('speed')
  assert.ok(has('78.4'))
  tap('average')
  verify('average')
  assert.ok(has('66.0') && has('-'))
  tap('back')
  swipe('left')
  reply({ host: 'Mac', tasks: [], thread: '' })
  verify('home')
  tap('connect')
  app.close()
  verify('offline')
  console.log('Watch S3 UI OK · ' + pages.size + ' states · answer, receipt, handoff, quota, speed, pagination, hit areas')
} finally {
  page.onHide()
  page.onDestroy()
}
