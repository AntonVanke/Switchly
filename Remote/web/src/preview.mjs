import {readFileSync,writeFileSync} from 'node:fs'
import {createElement} from 'react'
import {renderToStaticMarkup} from 'react-dom/server'
import {icons,MessageCircleQuestionMark} from 'lucide-react'

const names='activity arrow-left-right arrow-right arrow-up battery-low box brain calendar-days chart-column chart-no-axes-column check check-check chevron-down chevron-left chevron-right circle circle-check clock cloud cloud-off code corner-down-right diff ellipsis external-link eye file file-check file-diff file-pen-line file-spreadsheet file-text focus folder folder-open git-branch globe group hard-drive image image-plus link list-checks loader message-circle message-circle-question message-square messages-square minus monitor moon network paperclip pause phone play plus radio refresh-cw repeat-2 rotate-ccw scan-line search send settings settings-2 sheet shield-check smartphone split square square-pen square-terminal sun tag terminal toggle-left toggle-right unplug user user-round users wifi-off x zap'
const glyphs={}
for(const name of names.split(' ')){
  const key=name.split('-').map(p=>p[0].toUpperCase()+p.slice(1)).join('')
  const Icon=name==='message-circle-question'?MessageCircleQuestionMark:icons[key]
  if(Icon)glyphs[name]=renderToStaticMarkup(createElement(Icon,{size:16,'data-lucide':name}))
}
const template=readFileSync('src/preview.html','utf8')
writeFileSync('dist/preview.html',template.replace('/* icons */{}',()=>JSON.stringify(glyphs)))
