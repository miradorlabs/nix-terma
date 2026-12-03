import cp from "node:child_process"
import { lstatSync, readFileSync, realpathSync, writeFileSync } from "node:fs"
import { register, syncBuiltinESMExports } from "node:module"
import { pathToFileURL } from "node:url"

const [kind, ext, out] = process.argv.slice(2)
const hosts = {
  pi: { "@earendil-works/pi-coding-agent": 'export const VERSION = "1.6.1"\nexport const CONFIG_DIR_NAME = ".pi"\n' },
  omp: {
    "@earendil-works/pi-coding-agent": 'export const VERSION = "19.1.1"\nexport const CONFIG_DIR_NAME = ".omp"\n',
    "@oh-my-pi/pi-utils": "export const $otelEnv = () => \"\"\nexport const claimOmpOtelEnvFileEntry = () => {}\n",
  },
}
const resolver = `
const hosts = ${JSON.stringify(hosts[kind])}
export async function resolve(specifier, context, next) {
  if (Object.hasOwn(hosts, specifier)) {
    return { url: "data:text/javascript," + encodeURIComponent(hosts[specifier]), shortCircuit: true }
  }
  return next(specifier, context)
}
`
register("data:text/javascript," + encodeURIComponent(resolver))

const spawned = []
const realSpawn = cp.spawn
cp.spawn = (cmd, args, opts) => {
  const call = { cmd, args, stdin: "", exit: null }
  spawned.push(call)
  const child = realSpawn(cmd, args, opts)
  if (child.stdin) {
    const write = child.stdin.write.bind(child.stdin)
    const end = child.stdin.end.bind(child.stdin)
    child.stdin.write = (d, ...rest) => ((call.stdin += typeof d === "string" ? d : String(d ?? "")), write(d, ...rest))
    child.stdin.end = (d, ...rest) => (typeof d === "string" || Buffer.isBuffer(d) ? (call.stdin += String(d)) : null, end(d, ...rest))
  }
  child.on("exit", (code) => (call.exit = code))
  return child
}
syncBuiltinESMExports()

const posts = []
globalThis.fetch = async (url, init) => {
  posts.push({ url: String(url), bytes: String(init?.body ?? "").length })
  return new Response("", { status: 200 })
}

const handlers = {}
const api = {
  on: (name, fn) => (handlers[name] ??= []).push(fn),
  registerCommand: () => {},
  registerTool: () => {},
  registerFlag: () => {},
  getFlag: () => undefined,
  sendMessage: () => {},
  appendEntry: () => {},
  setSessionName: () => {},
  getSessionName: () => undefined,
  events: { on: () => {}, emit: () => {} },
}

const link = lstatSync(ext).isSymbolicLink()
const real = realpathSync(ext)
const mod = await import(pathToFileURL(ext).href)
await mod.default(api)

const session = { id: "probe-session", entries: [], file: undefined }
const ctx = {
  cwd: process.cwd(),
  hasUI: false,
  sessionManager: {
    getSessionId: () => session.id,
    getSessionFile: () => session.file,
    getHeader: () => ({ type: "session", id: session.id, cwd: process.cwd() }),
    getEntries: () => [],
    getEntry: () => undefined,
    getLeafId: () => null,
    getLeafEntry: () => undefined,
    getBranch: () => [],
    getSessionName: () => undefined,
  },
  model: { provider: "fake", id: "m" },
  ui: { setStatus: () => {}, notify: () => {} },
}
for (const name of ["session_start", "before_agent_start", "agent_start", "session_shutdown"]) {
  for (const fn of handlers[name] ?? []) {
    try {
      await fn(name === "before_agent_start" ? { prompt: "probe prompt" } : {}, ctx)
    } catch (e) {
      spawned.push({ error: String(e) })
    }
  }
}
await new Promise((r) => setTimeout(r, 1500))
writeFileSync(out, JSON.stringify({ ext, link, real, handlers: Object.keys(handlers).sort(), spawned, posts }, null, 2))
