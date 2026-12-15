// 从 www.nodeseek.com 保存这两个文件后，在仓库根目录执行
// node scripts/generate-markdown-tab-fixtures.mjs <markdown-it.js> <markdownEditor.js>
// /static/js/markdown-it.min.e2601dafdcde0f3a0462d1c6a9801422.js
// /assets/markdownEditor-DE42L09T.js
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import vm from 'node:vm'

function pinnedSource(path, digest) {
  const bytes = readFileSync(path)
  if (createHash('sha256').update(bytes).digest('hex') !== digest) {
    throw new Error('网页脚本版本已变，请先核对容器插件和初始化参数')
  }
  return bytes.toString()
}

const markdown = pinnedSource(process.argv[2], '8c2afe773f283c2edb190316b220656508e10951d719e98bbb4c54b386ccc48f')
const editor = pinnedSource(process.argv[3], '2bfa597f5470cbcc0190bf407bfac7445026efd2c1525e41e1c656fff2387aaf')
function extract(start, end) {
  const from = editor.indexOf(start)
  const to = editor.indexOf(end, from)
  if (from < 0 || to < 0) throw new Error(start)
  return editor.slice(from, to)
}

// 只载入网页的容器规则、折叠、分栏和 ANSI 转义，不运行编辑器界面。
const render = vm.runInNewContext([
  markdown,
  extract('function ss(e,i,n){function r(E)', 'var Pg='),
  extract('function Qg(e){let i={validate', 'function jg(e)'),
  extract('function Gg(e){let i={validate', 'var Yg='),
  extract('function Hg(e){', 'async function zg('),
  `const md = markdownit({ breaks: true, linkify: true,
     highlight: (text, lang) => lang === 'ansi' ? Hg(md.utils.escapeHtml(text)) : ''
   }).use(Qg).use(Gg)
   source => md.render(source)`
].join('\n'), {}, { contextCodeGeneration: { strings: false, wasm: false }, timeout: 3000 })

const groups = new Map()
const seen = new Set()
function add(family, source) {
  if (seen.has(source)) throw new Error('重复样本 ' + source)
  seen.add(source)
  const html = render(source)
  const key = family + '\n' + html
  if (!groups.has(key)) groups.set(key, { family, html, inputs: [] })
  groups.get(key).inputs.push(source)
}

const bodies = ['正文', '段一\n\n段二', '**强调** 与 `code`', '中文 & 🐱\n第二行',
  '~~~text\n  a < b  \n~~~', '```ansi\n\x1b[32mOK\x1b[0m\n```']
const headers = [
  [':::: tabs', '::: tab-item ', ':::', '::::'],
  ['::::tabs', ':::tab-item ', ':::', ':::::'],
  [':::::  tabs', ':::: tab-item ', '::::', ':::::'],
  ['::::::tabs', ':::  tab-item ', '::::', ':::::::']
]
for (const [open, item, end, close] of headers) {
  const first = [open, item + 'A & B', '开头', end].join('\n')
  const last = item + '🌐 网络'
  for (const body of bodies) {
    for (const tail of ['', '\n' + end, '\n' + close + '\n后文', '\n' + end + '\n' + close + '\n后文']) {
      const source = [first, last, body].join('\n') + tail
      add('ending', source)
      for (const prefix of ['> ', '>']) {
        add('quote', '前文\n\n' + source.split('\n').map(line => prefix + line).join('\n') + '\n\n引用外')
      }
    }
    for (const marker of [':::note 提示', ':::warning[标题]', '::: spoiler', ':::tip[**说明** & 条件]']) {
      for (const where of ['首栏', '末栏']) {
        const literal = [marker, body, end].join('\n')
        const plain = ['普通', end].join('\n')
        add('literal', [open, item + '一', where === '首栏' ? literal : plain, item + '二',
          where === '末栏' ? literal : plain, close].join('\n'))
      }
    }
    for (const title of ['内层', 'B & C', '**原文**', '💻 IP']) {
      const nested = [open, item + 'A', '一', item + title, body, end].join('\n')
      add('missing-middle', nested + '\n' + close)
      add('missing-middle', [nested, item + 'C', '三', end, close, '后文'].join('\n'))
    }
  }
  for (const fence of ['```ansi', '~~~ansi', '```text', '~~~~']) {
    for (const code of ['', '  x  ', '一\n\n二', '\x1b[31m终端\x1b[0m', ':::note\nok']) {
      for (const tail of ['', '\n' + end + '\n' + close + '\n后文', '\n' + close + '\n后文']) {
        add('fence', [first, last, fence, code].join('\n') + tail)
      }
    }
  }
  for (const body of bodies) {
    const full = [open, item + 'A', body, end, close].join('\n')
    add('mixed', [full, '', first, last, '尾部'].join('\n'))
    add('mixed', [':::details 外层', full, ':::'].join('\n'))
    add('example', ['````text', full, '````'].join('\n'))
    add('example', ['~~~~~text', full, '~~~~~', '', full].join('\n'))
    add('fallback', [open, '栏外文字', item + 'A', body, end, close].join('\n'))
  }
}

// 起止冒号数量、空白与换行独立变化，保留短结束符只关闭内层的情况。
for (let width = 3; width <= 7; width++) {
  for (let inner = 3; inner <= Math.max(3, width - 1); inner++) {
    for (const gap of ['', ' ', '  ', '\t']) {
      for (const separator of ['', ' ', '\t']) {
        for (const newline of ['\n', '\r\n', '\r']) {
          const lines = [':'.repeat(width) + gap + 'tabs', ':'.repeat(inner) + separator + 'tab-item 标题', '内容']
          if (inner < width) lines.push(':'.repeat(inner))
          lines.push(':'.repeat(width + 1), '后文')
          add('delimiter', lines.join(newline))
        }
      }
    }
  }
}

// 模拟 1131591 的三栏报告。在每个字符处截断，覆盖 ANSI 转义中途和围栏尾部。
const report = Array.from('\x1b[1;36m🌐 网络质量\x1b[0m\n  RTT < 30 ms  \n\x1b[32mUnited States of America\x1b[0m\n```\n:::\n::::')
let prefix = ':::: tabs\n'
for (const title of ['基本信息', 'IP 质量', '网络质量']) {
  prefix += '::: tab-item ' + title + '\n```ansi\n'
  for (let end = 0; end <= report.length; end++) {
    add('report', prefix + report.slice(0, end).join(''))
  }
  prefix += 'OK\n```\n:::\n'
}

// 相同标题和内容位于不同层级时，分栏不能串组。
for (const [open, item, end, close] of headers) {
  for (const body of bodies) {
    const group = [open, item + '相同标题', body, end, close].join('\n')
    const quoted = group.split('\n').map(line => '> ' + line).join('\n')
    add('mixed', group + '\n\n' + quoted)
    add('mixed', quoted + '\n\n' + group)
    add('mixed', [':::details 折叠', open, item + '相同标题', body, end, '折叠外'].join('\n'))
  }
}

// 对等 HTML 只保存一次，所有输入仍逐个运行 JS 和 Swift。
const rows = [...groups.values()].map(group => JSON.stringify(group))
writeFileSync('nodeseekTests/Fixtures/markdown-tab-parity.json', '[\n' + rows.join(',\n') + '\n]\n')
console.log(seen.size, 'inputs,', rows.length, 'groups')
