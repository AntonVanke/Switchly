import hljs from 'highlight.js/lib/core'
import bash from 'highlight.js/lib/languages/bash'
import javascript from 'highlight.js/lib/languages/javascript'
import typescript from 'highlight.js/lib/languages/typescript'
import swift from 'highlight.js/lib/languages/swift'
import python from 'highlight.js/lib/languages/python'
import json from 'highlight.js/lib/languages/json'
import diff from 'highlight.js/lib/languages/diff'
import css from 'highlight.js/lib/languages/css'
import xml from 'highlight.js/lib/languages/xml'
import go from 'highlight.js/lib/languages/go'

for(const [name,language] of Object.entries({bash,javascript,typescript,swift,python,json,diff,css,xml,go})){
  hljs.registerLanguage(name,language)
}
hljs.registerAliases(['sh','zsh','shell'],{languageName:'bash'})

export function highlight(text:string,language:string){
  if(hljs.getLanguage(language))return hljs.highlight(text,{language,ignoreIllegals:true}).value
}
