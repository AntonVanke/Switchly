import interconnect from '@system.interconnect'
import storage from '@system.storage'
import vibrator from '@system.vibrator'
import flow from './flow'

export default function createController(render) {
  const connect = interconnect.instance()
  const app = flow(render, {
    send(data, fail) {
      connect.send({data, fail})
    },
    read(success, fail) {
      storage.get({key: 'receipt', success, fail})
    },
    save(value, success, fail) {
      storage.set({key: 'receipt', value, success, fail})
    },
    buzz() { vibrator.vibrate({mode: 'short'}) }
  })
  connect.onmessage = event => app.receive(event.data)
  connect.onopen = () => app.open()
  connect.onclose = () => app.close()
  connect.onerror = event => app.close(event.code)
  return {
    show: app.show,
    hide: app.hide,
    action: app.action,
    back: app.back,
    destroy() {
      app.hide()
      connect.onmessage = connect.onopen = connect.onclose = connect.onerror = undefined
    }
  }
}
