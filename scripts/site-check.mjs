// Checks the website in ../enma-site with a separate headless browser, and takes its pictures (og.png is the share image).
// Run: node scripts/site-check.mjs
import { fileURLToPath } from 'node:url'; import { mkdirSync } from 'node:fs'; import { spawn } from 'node:child_process'; import { writeFileSync } from 'node:fs'; import { globSync } from 'node:fs'
const root = fileURLToPath(new URL('..', import.meta.url)), out = process.argv[2] ?? root + 'build/site'; mkdirSync(out, { recursive: true })
const bin = globSync(process.env.HOME + '/Library/Caches/ms-playwright/chromium_headless_shell-*/*/*headless*shell*').find(f => !/\.\w+$/.test(f))
process.on('exit', () => { srv?.kill(); br?.kill() }); process.on('uncaughtException', e => { console.log(e.message); process.exit(1) })
var srv = spawn('python3', ['-m', 'http.server', '48917', '--bind', '127.0.0.1', '--directory', root + '../enma-site'], { stdio: 'ignore' })
var br = spawn(bin, ['--remote-debugging-port=48918', '--user-data-dir=' + out + '/prof', 'about:blank'], { stdio: 'ignore' })
const sleep = ms => new Promise(r => setTimeout(r, ms)); await sleep(1500)
const t = (await (await fetch('http://127.0.0.1:48918/json')).json()).find(x => x.type === 'page')
const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise(r => ws.onopen = r)
let id = 0; const wait = new Map, logs = []
ws.onmessage = m => { const d = JSON.parse(m.data); if (d.id) { wait.get(d.id)(d.result ?? d); wait.delete(d.id) } else if (/exceptionThrown|entryAdded/.test(d.method)) logs.push(JSON.stringify(d.params).slice(0, 300)) }
const c = (method, params = {}) => new Promise(r => { wait.set(++id, r); ws.send(JSON.stringify({ id, method, params })) })
const ev = async e => (await c('Runtime.evaluate', { expression: e, returnByValue: true })).result?.value
const shot = async (n, full) => { const r = await c('Page.captureScreenshot', { format: 'png', captureBeyondViewport: !!full, ...(full ? { clip: { x: 0, y: 0, width: await ev('innerWidth'), height: await ev('document.documentElement.scrollHeight'), scale: 1 } } : {}) }); writeFileSync(`${out}/${n}.png`, Buffer.from(r.data, 'base64')) }
const size = (w, h, m) => c('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: 1, mobile: !!m })
const key = (type, code, k, mod) => c('Input.dispatchKeyEvent', { type, code, key: k, modifiers: mod, windowsVirtualKeyCode: { AltLeft: 18, KeyV: 86, KeyD: 68, KeyX: 88, Escape: 27 }[code] })
const tap = async (code, k, m = 1) => { await key('keyDown', code, k, m); await key('keyUp', code, k, m) }
const alt = d => key(d ? 'keyDown' : 'keyUp', 'AltLeft', 'Alt', d ? 1 : 0)
await c('Page.enable'); await c('Runtime.enable'); await c('Log.enable')
await size(1280, 800); await c('Page.navigate', { url: 'http://127.0.0.1:48917/' }); await sleep(900); await shot('first')
const typed = () => ev('document.getElementById("typed").lastElementChild?.textContent')
const ok = (n, a, b) => console.log(a === b ? 'ok  ' : 'FAIL', n, a === b ? '' : JSON.stringify([a, b]))
ok('rests open', await ev('document.getElementById("list").hidden'), false)
await alt(1); await tap('KeyV', '√'); await alt(0); ok('quick press', await typed(), 'Ship it on Thursday, after the 3pm review')
await alt(1); for (let i = 0; i < 4; i++) await tap('KeyV', '√'); await shot('key'); await alt(0); ok('key left out', await typed(), 'curl -H "Authorization: Bearer [GitHub token removed]" api.github.com/user')
await alt(1); for (let i = 0; i < 3; i++) await tap('KeyV', '√'); await tap('KeyD', '∂'); await tap('KeyD', '∂'); await alt(0); ok('time as UTC', /UTC$/.test(await typed()), true)
await alt(1); await tap('KeyV', '√'); await tap('KeyX', '≈'); await tap('KeyX', '≈'); await alt(0); ok('X', await typed(), 'SHIP IT ON THURSDAY, AFTER THE 3PM REVIEW')
await alt(1); await tap('KeyV', '√'); await tap('Escape', 'Escape'); await alt(0); ok('escape', await typed(), 'SHIP IT ON THURSDAY, AFTER THE 3PM REVIEW')
await alt(1); await tap('KeyV', '√'); await tap('KeyV', '√', 9); await alt(0); ok('back', await typed(), 'quarterly report')
for (const b of ['v', 'v', 'go']) await ev(`document.getElementById("${b}").click()`); ok('buttons', (await typed()).startsWith('eyJ'), true)
await alt(1); for (let i = 0; i < 5; i++) await tap('KeyV', '√'); await tap('KeyD', '∂'); await tap('KeyD', '∂'); await alt(0); await shot('pasted'); ok('see it shows no password', /correct/.test(await typed()), false)
await c('Page.navigate', { url: 'http://127.0.0.1:48917/' }); await sleep(600); await shot('full', true); console.log('height', await ev('document.documentElement.scrollHeight'))
console.log('bytes', await ev('performance.getEntriesByType("resource").reduce((a,r)=>a+r.encodedBodySize,performance.getEntriesByType("navigation")[0].encodedBodySize)'))
await ev('[...document.querySelectorAll("#themes button")].at(-1).click()'); await sleep(300); await shot('latte')
await size(390, 844, true); await c('Page.navigate', { url: 'http://127.0.0.1:48917/' }); await sleep(700); await shot('phone', true); console.log('phone overflow', await ev('document.documentElement.scrollWidth'))
await size(1280, 800); await c('Page.navigate', { url: 'http://127.0.0.1:48917/privacy/' }); await sleep(500); await shot('privacy', true)
await ev('scrollTo(0,0)'); await size(1200, 630); await c('Page.navigate', { url: 'http://127.0.0.1:48917/' }); await sleep(500); await ev('document.querySelector("header").style.display="none";document.querySelector(".facts").style.display="none";document.querySelector(".first").style.paddingTop="44px"'); await sleep(200); await shot('og')
console.log('logs', logs); ws.close(); br.kill(); srv.kill(); process.exit()
