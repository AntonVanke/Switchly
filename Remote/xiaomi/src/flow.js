const phases = {
  idle: '已完成', waiting: '待回答', approval: '待审批', running: '执行中', thinking: '思考中',
  reconnecting: '重连中', failed: '失败', paused: '已暂停'
}

function pad(n) { return n < 10 ? '0' + n : '' + n }
function elapsed(seconds) {
  if (seconds == null) return '-'
  const h = Math.floor(seconds / 3600)
  return (h ? pad(h) + ':' : '') + pad(Math.floor(seconds / 60) % 60) + ':' + pad(seconds % 60)
}
function quota(value, period) {
  const date = value && value[1] ? new Date(value[1] * 1000) : null
  return {
    value: value && value[0] != null ? value[0] : '-',
    reset: date ? (period ? (date.getMonth() + 1) + '/' + date.getDate() : pad(date.getHours()) + ':' + pad(date.getMinutes())) + ' 重置' : '-'
  }
}
function rate(n) { return n == null ? '-' : n.toFixed(1) }

export default function flow(render, io) {
  let visible = false, loaded = false, serial = 0, pending = null, saved = null, saving = false
  let timer, poll, clock, lastSync = 0, form = null, picks = [], edit = false
  let task = null, thread = '', list = [], users = [], target = null
  let started = 0, seconds = null, returnPage = ''
  let frame, chunks, count
  const state = {
    page: 'connecting', title: '', subtitle: '', cta: '', command: '', question: '', index: 0, count: 0,
    choices: [], selected: -1, answers: [], tasks: [], activity: [], elapsed: '-', host: '', account: '-',
    quota: [quota(),quota()], period: 0, accounts: [], speed: {current:'-',average:'-',baseline:'-',samples:[]}
  }
  function draw() { if (visible) render(state) }
  function page(name, title, subtitle, cta, command) {
    clearTimeout(poll)
    clearTimeout(clock)
    state.page = name
    state.title = title || ''
    state.subtitle = subtitle || ''
    state.cta = cta || ''
    state.command = command || ''
    draw()
  }
  function cancel() {
    clearTimeout(timer)
    clearTimeout(poll)
    clearTimeout(clock)
    pending = null
    chunks = null
  }
  function unknown(reason) {
    page('unknown','回答待核对',reason || '尚未收到 Mac 回执','核对状态','verify')
  }
  function offline(reason) {
    cancel()
    if (saved) return unknown(reason)
    page('offline','连接未就绪',reason || '请在手机开启手表连接','重新连接','connect')
  }
  function close(code) {
    if (!visible || saving) return
    const time = new Date(lastSync)
    offline(code === 1001 ? '请安装手机端 Switchly' : lastSync ? '上次同步 ' + pad(time.getHours()) + ':' + pad(time.getMinutes()) : '请打开手机端 Switchly')
  }
  function ask(data) {
    cancel()
    const id = Date.now().toString(36) + (++serial).toString(36)
    data.id = id
    data.v = 1
    pending = data
    timer = setTimeout(() => offline('未收到手机回复'), data.op === 'get' ? 24000 : 21000)
    io.send(data, (_,code) => { if (pending && pending.id === id) close(code) })
  }
  function load(view, silent) {
    if (!silent) page('connecting','正在同步',view === 'task' ? '获取最近任务' : view === 'quota' ? '获取剩余额度' : '获取输出速度')
    const data = {op:'get',view}
    if (view === 'task' && thread) data.thread = thread
    ask(data)
  }
  function schedule(view) {
    poll = setTimeout(() => load(view,true), view === 'speed' ? 10000 : view === 'task' ? 12000 : 30000)
  }
  function tick() {
    state.elapsed = elapsed(seconds == null ? null : seconds + Math.floor((Date.now() - started) / 1000))
    draw()
    if (visible && state.page === 'running') clock = setTimeout(tick,1000)
  }
  function home() {
    if (!task) {
      page('home','暂无任务','请在 Mac 上打开对话','刷新任务','connect')
    } else if (task.state === 'approval') {
      page('approval','请在 Mac 上审批',task.title,'其他任务','tasks')
    } else if (task.state === 'waiting') {
      const sub = state.host + (seconds == null ? '' : ' · 已用 ' + elapsed(seconds))
      if (saved) page('home',task.title,sub,'核对状态','verify')
      else if (form) page('home',task.title,sub,form.questions.length + ' 题待回答','question')
      else page('home',task.title,'请在手机上回答','手机查看','phone')
    } else if (task.state === 'running' || task.state === 'thinking' || task.state === 'reconnecting') {
      page('running',task.title,phases[task.state],'最近活动','activity')
      tick()
    } else {
      const name = task.state === 'failed' ? '任务失败' : task.state === 'paused' ? '任务暂停' : '任务已完成'
      page('finished',name,task.title + (seconds == null ? '' : ' · ' + elapsed(seconds)),'手机查看','phone')
    }
    schedule('task')
  }
  function showTask(data) {
    state.host = data.host
    state.activity = data.activity || []
    list = data.tasks
    state.tasks = list.map(t => ({title:t.title,state:phases[t.state] || '-'}))
    task = null
    for (let i = 0; i < list.length; i++) if (list[i].id === data.thread) task = list[i]
    seconds = data.seconds
    started = Date.now()
    state.elapsed = elapsed(seconds)
    if (!data.form || !form || form.ticket !== data.form.ticket) {
      picks = data.form ? data.form.questions.map(() => -1) : []
      state.index = 0
      edit = false
    }
    form = data.form
    state.count = picks.length
    home()
  }
  function showQuota(data) {
    users = data.accounts
    let current
    for (let i=0; i<users.length; i++) if (users[i].current) current = users[i]
    state.account = current ? current.name : '-'
    state.quota = [0,1].map(i => quota(current && current.values[i],i))
    page('quota')
    schedule('quota')
  }
  function showAccounts(period) {
    state.period = period === 1 ? 1 : 0
    state.accounts = users.map(a => ({name:a.name,value:quota(a.values[state.period],state.period).value,current:a.current}))
    page('accounts')
  }
  function showSpeed(data) {
    const speed = data.speed
    state.speed = {current:rate(speed.current),average:rate(speed.average),baseline:rate(speed.baseline),samples:speed.samples}
    page('speed')
    schedule('speed')
  }
  function question(i) {
    const q = form.questions[i]
    state.question = q.title
    state.index = i
    state.choices = q.options
    state.selected = picks[i]
    page('question')
  }
  function review() {
    edit = false
    state.answers = form.questions.map((q,i) => ({label:q.title,value:q.options[picks[i]]}))
    page('check','核对回答','','提交回答','send')
  }
  function send() {
    const ticket = {ticket:form.ticket,thread:task.id,request:form.request}
    saving = true
    page('sending','准备提交','正在保存核对编号')
    io.save(JSON.stringify(ticket),() => {
      saving = false
      saved = ticket
      if (!visible) return
      page('sending','正在提交','等待 Mac 确认')
      ask({op:'answer',thread:ticket.thread,request:ticket.request,ticket:ticket.ticket,picks})
    },() => {
      saving = false
      page('offline','回答未提交','请检查手表存储空间','返回核对','review')
    })
  }
  function verify() {
    page('sending','正在核对','查询原回答的回执')
    ask({op:'status',thread:saved.thread,request:saved.request,ticket:saved.ticket})
  }
  function clearRecord() {
    saving = true
    page('sending','正在清除','仅移除手表上的核对记录')
    io.save('',() => {
      saving = false
      saved = null
      form = null
      thread = ''
      if (visible) load('task')
    },() => {
      saving = false
      unknown('记录未清除，请重新核对')
    })
  }
  function result(data) {
    if (data.receipt !== 'ok' && data.receipt !== 'failed') return unknown(data.receipt === 'pending' ? 'Mac 正在处理' : '')
    thread = saved.thread
    saved = null
    saving = true
    io.save('',() => { saving = false },() => { saving = false })
    form = null
    if (data.receipt === 'ok') {
      page('receipt','Mac 已收到','已确认本次回答','查看任务','home')
      io.buzz()
    } else page('offline','回答未提交',data.error || '请重新查看原问题','查看任务','home')
  }
  function message(reply) {
    if (!pending || reply.id !== pending.id || reply.v !== 1) return
    const sent = pending
    cancel()
    lastSync = Date.now()
    if (reply.error) {
      if (sent.op === 'answer') return result({receipt:'failed',error:reply.error})
      if (sent.op === 'get' && sent.view === 'task') thread = ''
      return offline(reply.error)
    }
    const data = reply.data
    if (sent.op === 'status' && data.receipt === 'unknown') {
      return page('unknown','未查到回执','请先在手机核对原任务','清除记录','confirmClear')
    }
    if (sent.op === 'answer' || sent.op === 'status') return result(data)
    if (sent.op === 'phone') return page('phone','在手机上继续',target ? '请在手机确认切换账号' : task.title,'返回手表','back')
    if (sent.view === 'task') showTask(data)
    if (sent.view === 'quota') showQuota(data)
    if (sent.view === 'speed') showSpeed(data)
  }
  function receive(raw) {
    if (!visible || !pending) return
    let part
    try { part = typeof raw === 'string' ? JSON.parse(raw) : raw } catch (_) { return }
    if (!part.f) return message(part)
    if (part.n < 2 || part.n > 32 || part.i < 0 || part.i >= part.n) return
    if (!chunks || frame !== part.f) {
      frame = part.f
      chunks = []
      count = 0
    }
    if (chunks[part.i] === undefined) count++
    chunks[part.i] = part.d
    if (count !== part.n) return
    let reply
    try { reply = JSON.parse(chunks.join('')) } catch (_) { return }
    chunks = null
    message(reply)
  }
  function open() {
    if (!visible || !loaded || saving || pending) return
    if (saved) verify()
    else if (state.page === 'offline' || state.page === 'connecting') load('task')
  }
  function show() {
    if (visible) return
    visible = true
    if (loaded) {
      if (saving) return
      if (saved) return verify()
      if (state.page === 'check' || state.page === 'question' || state.page === 'receipt') return draw()
      return load(state.page === 'quota' || state.page === 'speed' ? state.page : 'task')
    }
    page('connecting','正在连接','请打开手机端 Switchly')
    io.read(value => {
      loaded = true
      saved = value ? JSON.parse(value) : null
      if (visible) open()
    },() => offline('无法读取待核对记录'))
  }
  function hide() { visible = false; cancel() }
  function back() {
    const p = state.page
    if (p === 'sending') return true
    if (p === 'question' && edit) review()
    else if (p === 'question' && state.index) question(state.index-1)
    else if (p === 'check') question(picks.length-1)
    else if (p === 'handoff') showAccounts(state.period)
    else if (p === 'accounts') { page('quota'); schedule('quota') }
    else if (p === 'average') { page('speed'); schedule('speed') }
    else if (p === 'phone' && returnPage === 'question') question(state.index)
    else if (p === 'phone' && returnPage === 'activity') page('activity')
    else if (p === 'phone' && returnPage === 'handoff') showAccounts(state.period)
    else if (p === 'receipt' || p === 'unknown') load('task')
    else if (p === 'tasks' || p === 'activity' || p === 'question' || p === 'phone') home()
    else if (p === 'quota' || p === 'speed') load('task')
    else return false
    return true
  }
  function action(name,i) {
    const p = state.page
    if (p === 'sending') return
    if (name === 'back') return back()
    if (name === 'left' || name === 'right') {
      if (['home','running','finished','approval','quota','speed'].indexOf(p)<0) return name === 'right' && back()
      const idx = p === 'speed' ? 2 : p === 'quota' ? 1 : 0
      return load(['task','quota','speed'][(idx+(name === 'left'?1:2))%3])
    }
    if (pending && pending.op === 'get') cancel()
    if (name === 'connect' && !loaded) { visible=false; return show() }
    if (name === 'connect' || name === 'home') return load('task')
    if (name === 'tasks') return page('tasks')
    if (name === 'task') { thread = list[i].id; return load('task') }
    if (name === 'question') return question(state.index)
    if (name === 'pick') {
      picks[state.index] = i
      if (edit || state.index === picks.length-1) review()
      else question(state.index+1)
    }
    if (name === 'edit') { edit = true; question(i) }
    if (name === 'review') review()
    if (name === 'send' && p === 'check' && !saved) send()
    if (name === 'verify' && saved) verify()
    if (name === 'confirmClear' && saved) page('unknown','已在手机核对？','仅清除手表记录，不会重发','确认清除','clear')
    if (name === 'clear' && saved) clearRecord()
    if (name === 'activity') page('activity')
    if (name === 'accounts') showAccounts(i)
    if (name === 'user') {
      target = users[i]
      if (target.current) return back()
      if (!target.enabled) return page('handoff',target.name,'请在 Mac 重新授权','返回','back')
      page('handoff',target.name,'确认后 Mac 会重开 ChatGPT','前往手机','phone')
    }
    if (name === 'average') page('average')
    if (name === 'phone') {
      returnPage = p
      if (p !== 'handoff') target = null
      page('connecting','正在转到手机','请打开手机端 Switchly')
      ask(target ? {op:'phone',account:target.id} : {op:'phone',thread:task.id})
    }
  }
  return {show,hide,open,close,receive,action,back}
}
